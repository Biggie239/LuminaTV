import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// Ein eingespeister Lesefehler (kein „nicht gefunden").
struct InjectedReadFailure: Error {}

/// Hält ein Tor, bis `release()` gerufen wird.
actor EPGGateHolder {
    private var entered = false
    private var released = false

    func hold(sourceID: UUID, on gate: SourceWriteGate) async throws {
        try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: gate) {
            entered = true
            while !released { try await Task.sleep(for: .milliseconds(5)) }
        }
    }

    func waitUntilEntered() async {
        while !entered { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func release() { released = true }
}

/// Wartet, bis `count` Läufe am Tor anstehen.
func waitUntilWaiting(_ count: Int, sourceID: UUID, on gate: SourceWriteGate) async {
    while await gate.state(sourceID: sourceID).waiting < count {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// B-905 PR 4, **Klasse 1: „Was einen Schreibvorgang begründet, wird unter dem Tor an der
/// Schreibstelle gelesen."**
///
/// Wege:
/// 1. Übernahme: Playlist, Referenz, Nutzlast — `adoptLegacy` unter `syncedUserData`.
/// 2. Apple-TV-Nachzug: Fälligkeit unter dem Cache-Tor unmittelbar vor dem Kennungswechsel.
/// 3. Anmelden bei geschlossenem Schalter: keine Lesung der Änderungszeilen für eine Playlist.
/// 4. Vorentscheidung `programmeImportWrite`: vor dem Tor, an der Schreibstelle nachgeprüft
///    (`expectedWrite` in `isAdmissible`, `EPGImportTableTests.anAdoptionDuringTheDownloadStopsTheLegacyImport`).
/// 5. `pendingClear`/`clearOwnStoreIfDue`: Regel vor dem Tor, beim Anmelden und vor dem Marker
///    nachgeprüft (`EPGOrderImportTests.r34AnOvertakenClearingOrderFailsOnceTheSwitchIsBackOn`).
/// 6. Stellvertreter-Fakten: vor dem Marker frisch gebildet
///    (`EPGImportTableTests.anAddressArrivingDuringTheDownloadStopsTheSwap`).
@Suite struct EPGWriteUnderGateTests {
    // MARK: Weg 1: Übernahme

    @Test func theAdoptionTakesTheAddressThatHoldsWhenItPassesTheGate() async throws {
        let fx = try AdoptionFixture()
        let holder = EPGGateHolder()
        let id = fx.playlist.id
        let holding = Task { try await holder.hold(sourceID: id, on: .syncedUserData) }
        await holder.waitUntilEntered()
        let adoption = fx.adoption
        let playlist = fx.playlist
        let adopting = Task { try await adoption.adopt(playlist: playlist, action: .rename("Übernommen")) }
        await waitUntilWaiting(1, sourceID: id, on: .syncedUserData)

        // Während der Auftrag wartet, ändert 1.4 die Adresse; der Marker bleibt.
        let newer = "https://neuer.example.test/guide.xml"
        try fx.overwritePayload(address: newer)
        await holder.release()
        try await holding.value
        _ = try await adopting.value

        #expect(try await fx.device.repository.address(entryID: fx.entryID) == newer)
    }

    @Test func theAdoptionReadsTheReferenceThatHoldsWhenItPassesTheGate() async throws {
        let fx = try AdoptionFixture()
        let holder = EPGGateHolder()
        let id = fx.playlist.id
        let holding = Task { try await holder.hold(sourceID: id, on: .syncedUserData) }
        await holder.waitUntilEntered()
        let adoption = fx.adoption
        let playlist = fx.playlist
        let adopting = Task { try await adoption.adopt(playlist: playlist, action: .rename("Übernommen")) }
        await waitUntilWaiting(1, sourceID: id, on: .syncedUserData)

        // Die Playlist bekommt eine neue Referenz mit einer anderen Nutzlast (Marker bleibt).
        let reference = UUID()
        let other = "https://andere.example.test/guide.xml"
        try fx.credentials.save(
            credentialRef: reference,
            secret: try #require(M3UCredentialPayload.secretData(playlistURL: AdoptionFixture.playlistURL, epgOverrideURL: other))
        )
        let context = ModelContext(fx.container)
        for source in try context.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })) {
            source.credentialRef = reference
        }
        try context.save()
        await holder.release()
        try await holding.value
        _ = try await adopting.value

        #expect(try await fx.device.repository.address(entryID: fx.entryID) == other)
    }

    // MARK: Weg 2: Apple-TV-Nachzug

    @Test func aSecondCatchUpLeavesTheOrderOfAFetchRegisteredBetweenThemStanding() async throws {
        let id = UUID()
        let phone = try AdoptionFixture(playlistID: id)
        let tv = try AdoptionFixture(playlistID: id, isAppleTV: true)
        try await phone.adoption.adopt(playlist: phone.playlist, action: .rename("Vom iPhone"))
        try await tv.device.receiveRows(from: phone.device)
        let entry = tv.entryID
        let change = EPGAddressChange(sources: tv.device.repository, cache: tv.cache)
        let cache = tv.cache
        let holder = EPGGateHolder()
        let holding = Task { try await holder.hold(sourceID: entry, on: .shared) }
        await holder.waitUntilEntered()

        // Zwei Nachzüge und ein Abruf stehen am Tor: Nachzug 1, Abruf, Nachzug 2.
        let first = Task { try await change.catchUpLocalAddress(entryID: entry, address: AdoptionFixture.legacyAddress) }
        await waitUntilWaiting(1, sourceID: entry, on: .shared)
        let fetch = Task {
            try await cache.beginProgrammeAttempt(storeID: entry, purpose: .import, at: epgT0, orderGuard: cache.orderCheck)
        }
        await waitUntilWaiting(2, sourceID: entry, on: .shared)
        let second = Task { try await change.catchUpLocalAddress(entryID: entry, address: AdoptionFixture.legacyAddress) }
        await waitUntilWaiting(3, sourceID: entry, on: .shared)
        await holder.release()
        try await holding.value

        #expect(try await first.value)
        let order = try #require(try await fetch.value)
        #expect(try await second.value == false, "unter dem Tor nicht mehr fällig")
        #expect(try order.isStillValid(in: ModelContext(tv.container)), "die Kennung des Abrufs steht")
    }

    // MARK: Weg 3: geschlossener Schalter liest keine Änderungszeile

    @Test func aClosedGateImportsTheLegacyWayEvenIfTheChangeRowsCannotBeRead() async throws {
        let table = EPGImportTableTests()
        let fx = try await table.prepare(.explicitOffAdopted, withList: true)
        fx.cache.setSourcesGateForTesting(false)
        fx.cache.setChangeRowReadFailureForTesting(InjectedReadFailure())
        let requests = EPGImportTableTests.Requests()
        let importer = SourceImporter(transport: table.transport(requests), store: fx.credentials, cache: fx.cache)

        let summary = try await importer.import(fx.playlist)

        #expect(summary.partialFailures.isEmpty)
        #expect(try await table.state(fx).titles == ["Eigen"], "Altweg: das Altfeld, obwohl „ausdrücklich aus“ vorliegt")
    }

    /// Gegenprobe: Bei offenem Schalter greift dieselbe Naht — der Import liest die Zeilen und scheitert.
    @Test func theSameReadFailureStopsTheImportWhileTheGateIsOpen() async throws {
        let table = EPGImportTableTests()
        let fx = try await table.prepare(.defaultNotAdopted, withList: true)
        let before = try await table.state(fx)
        fx.cache.setChangeRowReadFailureForTesting(InjectedReadFailure())
        let importer = SourceImporter(
            transport: table.transport(EPGImportTableTests.Requests()), store: fx.credentials, cache: fx.cache
        )

        let summary = try await importer.import(fx.playlist)

        #expect(summary.partialFailures == [.epg])
        #expect(try await table.state(fx) == before)
    }
}

/// B-905 PR 4, **Klasse 2: „Ein Lese- oder Besitzfehler führt nie auf einen zerstörerischen
/// Weg."**
///
/// Wege zu Löschung oder Räumen in den B-905-Pfaden:
/// 1. Zweite Besitzprüfung im Programm-Umschwenk (`withProgrammeGenerationSwap`) — für jeden Auftrag
///    (Import, Leerpfad, externer Abruf, Räumen) bricht ein Lesefehler nur ab; `removeAllLocked` nur nach
///    bestätigter Löschung (`ImportError.sourceRemoved`, Eingang der Waisenbereinigung).
/// 2. Erste Besitzprüfung in `replaceProgrammesGated`/Streaming und beim Anmelden: werfen ohne Löschen.
/// 3. Waisenbereinigung (`removeCachesForDeletedSources`): räumt nur nach bestätigtem `false`, ein
///    Lesefehler wirft.
/// 4. `adoptLegacy` mit `delete`: `deleteAll` der eigenen EPG-Konten — Ziel ist die Löschung selbst.
/// 5. Altnutzlast lesen (Übernahme und Nachzug): `peek`, nie `load` — kein Schreiben in den
///    Zugangsspeicher; „unlesbar" wirft bzw. überspringt, nur „fehlt" heißt fehlt.
/// 6. B-946: Programm-Umschwenk ohne Auftrag (`replaceProgrammes(sourceID:)`, Array und Streaming)
///    sowie Katalog-Umschwenk (`withCatalogGenerationSwap`, gescopt und ungescopt) folgen derselben
///    Regel: nur bestätigte Löschung (`ImportError.sourceRemoved`) räumt, ein Lesefehler bricht nur ab.
@Suite struct EPGNoDestructivePathTests {
    enum OrderPath: String, CaseIterable, Sendable { case clear, emptyPath, fullImport, externalFetch }
    enum UnorderedSwapPath: String, CaseIterable, Sendable {
        case programmeArray, programmeStreaming, catalogUnscoped, catalogScoped
    }

    /// Alles, was `removeAllLocked` anfassen würde.
    private struct Catalog: Equatable {
        let channels: Int
        let groups: Int
        let series: Int
        let ownProgrammes: Int
        let legacyPool: Int
        let marker: UUID?
        let externalProgrammes: Int
        let externalMarker: UUID?
    }

    private func catalog(_ fx: AdoptionFixture) throws -> Catalog {
        let id = fx.playlist.id
        let entry = fx.entryID
        let context = ModelContext(fx.container)
        return Catalog(
            channels: try context.fetchCount(FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.sourceID == id })),
            groups: try context.fetchCount(FetchDescriptor<CachedChannelGroup>(predicate: #Predicate { $0.sourceID == id })),
            series: try context.fetchCount(FetchDescriptor<CachedSeries>(predicate: #Predicate { $0.sourceID == id })),
            ownProgrammes: try fx.rowCount(sourceID: id),
            legacyPool: try fx.rowCount(sourceID: nil),
            marker: try fx.meta(id)?.activeProgrammeGeneration,
            externalProgrammes: try fx.rowCount(sourceID: entry),
            externalMarker: try fx.meta(entry)?.activeProgrammeGeneration
        )
    }

    private func prepared() async throws -> AdoptionFixture {
        let fx = try await AdoptionFixture.withStore()
        let context = ModelContext(fx.container)
        context.insert(CachedChannelGroup(sourceID: fx.playlist.id, groupTitle: "DE", channelCount: 1))
        context.insert(CachedSeries(sourceID: fx.playlist.id, seriesKey: "s", displayTitle: "Serie"))
        try context.save()
        return fx
    }

    @Test(arguments: OrderPath.allCases)
    func aReadFailureAfterRegistrationAbortsWithoutDeletingAnything(_ path: OrderPath) async throws {
        let fx = try await prepared()
        switch path {
        case .clear:
            try await fx.adoption.adopt(playlist: fx.playlist, action: .setProviderEnabled(false))
        case .externalFetch:
            try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("E"))
            #expect(try await fx.refreshSource() == .updated(count: 2, truncated: false))
        case .emptyPath, .fullImport:
            break
        }
        let before = try catalog(fx)
        await fx.cache.setOwnerCheckInSwapForTest { throw InjectedReadFailure() }

        switch path {
        case .clear:
            await #expect(throws: InjectedReadFailure.self) {
                _ = try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id)
            }
        case .emptyPath:
            let order = try #require(try await fx.cache.beginProgrammeAttempt(
                storeID: fx.playlist.id, purpose: .import, at: epgT0, orderGuard: fx.cache.orderCheck
            ))
            await #expect(throws: InjectedReadFailure.self) {
                try await fx.cache.replaceProgrammes(order: order, [], epgOrigin: .set(nil), orderGuard: fx.cache.orderCheck)
            }
        case .fullImport:
            let table = EPGImportTableTests()
            let importer = SourceImporter(
                transport: table.transport(EPGImportTableTests.Requests()), store: fx.credentials, cache: fx.cache
            )
            let summary = try await importer.import(fx.playlist)
            #expect(summary.partialFailures == [.epg])
        case .externalFetch:
            _ = try? await fx.refreshSource()
        }

        let after = try catalog(fx)
        if path == .fullImport {
            // Der volle Import schreibt seinen Katalog vor der EPG-Stufe gewollt neu — er darf nur nicht leer sein.
            #expect(after.channels > 0)
        } else {
            #expect(after.channels == before.channels)
            #expect(after.groups == before.groups)
            #expect(after.series == before.series)
        }
        #expect(after.ownProgrammes == before.ownProgrammes)
        #expect(after.legacyPool == before.legacyPool)
        #expect(after.marker == before.marker)
        #expect(after.externalMarker == before.externalMarker)
        #expect(after.externalProgrammes == before.externalProgrammes)
    }

    /// Unverändert seit B-616: Eine **bestätigte** Löschung des Besitzers räumt über den Eingang der
    /// Waisenbereinigung.
    @Test func aConfirmedDeletionStillClearsThroughTheOrphanEntrance() async throws {
        let fx = try await prepared()
        try await fx.adoption.adopt(playlist: fx.playlist, action: .setProviderEnabled(false))
        await fx.cache.setOwnerCheckInSwapForTest { throw ImportError.sourceRemoved }

        await #expect(throws: ImportError.self) {
            _ = try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id)
        }

        #expect(try catalog(fx).channels == 0)
        #expect(try catalog(fx).legacyPool == 1, "der Altpool gehört keiner Playlist")
    }

    private func runUnorderedSwap(_ path: UnorderedSwapPath, on fx: AdoptionFixture) async throws {
        switch path {
        case .programmeArray:
            try await fx.cache.replaceProgrammes(sourceID: fx.playlist.id, [])
        case .programmeStreaming:
            _ = try await fx.cache.replaceProgrammes(sourceID: fx.playlist.id, streamingFromFeeds: [])
        case .catalogUnscoped:
            try await fx.cache.replaceChannels(sourceID: fx.playlist.id, [])
        case .catalogScoped:
            try await fx.cache.replaceChannels(sourceID: fx.playlist.id, kind: .live, [])
        }
    }

    private func injectUnorderedOwnerFailure(
        _ path: UnorderedSwapPath, on fx: AdoptionFixture, error: any Error & Sendable
    ) async {
        switch path {
        case .programmeArray, .programmeStreaming:
            await fx.cache.setOwnerCheckInSwapForTest { throw error }
        case .catalogUnscoped, .catalogScoped:
            await fx.cache.setCatalogOwnerCheckInSwapForTest { throw error }
        }
    }

    /// B-946: Programm-Umschwenk ohne Auftrag und Katalog-Umschwenk löschen bei einem Lesefehler
    /// der zweiten Besitzprüfung keinen Bestand.
    @Test(arguments: UnorderedSwapPath.allCases)
    func unorderedSwapReadFailureAbortsWithoutDeletingAnything(_ path: UnorderedSwapPath) async throws {
        let fx = try await prepared()
        let before = try catalog(fx)
        await injectUnorderedOwnerFailure(path, on: fx, error: InjectedReadFailure())

        await #expect(throws: InjectedReadFailure.self) {
            try await runUnorderedSwap(path, on: fx)
        }

        let after = try catalog(fx)
        #expect(after == before)
    }

    /// B-946 Gegenprobe: Eine bestätigte Löschung (`ImportError.sourceRemoved`) räumt auch im
    /// Programm-Umschwenk ohne Auftrag und im Katalog-Umschwenk weiterhin über `removeAllLocked`.
    @Test(arguments: UnorderedSwapPath.allCases)
    func unorderedSwapConfirmedDeletionStillClearsThroughTheOrphanEntrance(_ path: UnorderedSwapPath) async throws {
        let fx = try await prepared()
        await injectUnorderedOwnerFailure(path, on: fx, error: ImportError.sourceRemoved)

        do {
            try await runUnorderedSwap(path, on: fx)
            Issue.record("erwartet wurde ImportError.sourceRemoved")
        } catch ImportError.sourceRemoved {
            // erwartet
        }

        let after = try catalog(fx)
        #expect(after.channels == 0)
        #expect(after.groups == 0)
        #expect(after.series == 0)
        #expect(after.ownProgrammes == 0)
        #expect(after.marker == nil)
        #expect(after.legacyPool == 1, "der Altpool gehört keiner Playlist")
    }

    // MARK: Altnutzlast ohne Nebenwirkung

    /// Ein Zugangsspeicher, dessen Schreibvorgänge mitgezählt werden.
    final class CountingStore: CredentialStoring, @unchecked Sendable {
        let inner = InMemoryCredentialStore()
        private let lock = NSLock()
        private var writes = 0
        var writeCount: Int { lock.withLock { writes } }
        func save(credentialRef: UUID, secret: Data) throws {
            lock.withLock { writes += 1 }
            try inner.save(credentialRef: credentialRef, secret: secret)
        }
        func load(credentialRef: UUID) throws -> Data { try inner.load(credentialRef: credentialRef) }
        func delete(credentialRef: UUID) { lock.withLock { writes += 1 }; inner.delete(credentialRef: credentialRef) }
    }

    /// Apple TV: Die Nutzlast liegt nur im sekundären Speicher. Übernahme (auch abgelehnt) und Nachzug lesen
    /// sie, schreiben aber nie in den Zugangsspeicher — geschrieben wird ausschließlich das EPG-Konto.
    @Test func readingTheLegacyPayloadNeverWritesTheCredentialStore() async throws {
        let id = UUID()
        let phone = try AdoptionFixture(playlistID: id)
        let tv = try AdoptionFixture(playlistID: id, isAppleTV: true)
        let primary = CountingStore()
        let secondary = CountingStore()
        let reference = try #require(tv.playlist.credentialRef)
        try secondary.inner.save(credentialRef: reference, secret: try tv.credentials.load(credentialRef: reference))
        let fallback = FallbackCredentialStore(primary: primary, secondary: secondary)
        let adoption = EPGLegacyAdoption(sources: tv.device.repository, cache: tv.cache, credentials: fallback, isAppleTV: true)

        // Abgelehnte Übernahme auf dem Apple TV.
        await #expect(throws: EPGAdoptionError.blockedOnAppleTV) {
            try await adoption.adopt(playlist: tv.playlist, action: .rename("X"))
        }
        // Nachzug nach einer Übernahme vom iPhone.
        try await phone.adoption.adopt(playlist: phone.playlist, action: .rename("Vom iPhone"))
        try await tv.device.receiveRows(from: phone.device)
        #expect(try await adoption.catchUpLocalAddresses(playlists: [tv.playlist]) == 1)

        #expect(primary.writeCount == 0, "nichts in den primären Speicher gezogen")
        #expect(secondary.writeCount == 0)
        #expect(primary.inner.count == 0)
        let accounts = try tv.device.backend.accounts()
        #expect(accounts.count == 1)
        #expect(accounts.allSatisfy { $0.hasPrefix("epg.\(tv.entryID.uuidString)") }, "nur das EPG-Konto der Quelle")
    }

    /// Bestätigt fehlend ist „Adresse fehlt"; unlesbar ist ein Fehler.
    @Test func aConfirmedlyMissingPayloadIsMissingAndAnUnreadableOneIsAnError() throws {
        let store = InMemoryCredentialStore()
        #expect(try EPGLegacyAdoption.legacyAddress(credentialRef: UUID(), credentials: store) == nil)
        #expect(try EPGLegacyAdoption.legacyAddress(credentialRef: nil, credentials: store) == nil)
        #expect(throws: EPGAdoptionError.credentialUnavailable) {
            try EPGLegacyAdoption.legacyAddress(credentialRef: UUID(), credentials: UnreadableStore())
        }
    }

    private final class UnreadableStore: CredentialStoring, @unchecked Sendable {
        func save(credentialRef: UUID, secret: Data) throws {}
        func load(credentialRef: UUID) throws -> Data { throw KeychainCredentialStoreError.unavailable(-25308) }
        func delete(credentialRef: UUID) {}
    }
}
