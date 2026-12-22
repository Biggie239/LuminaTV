import Foundation
import SwiftData
import Testing
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// Hält einen Schritt des Schreibtrichters an, bis `release()` gerufen wird.
actor FunnelStepPause {
    private var paused = false
    private var released = false

    func pause() async {
        paused = true
        while !released { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func waitUntilPaused() async {
        while !paused { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func release() { released = true }
}

/// B-905 PR 4, **Klasse: „Übernahme und Nachzug lesen Playlist-Zeile, Referenz und
/// Nutzlast unter DERSELBEN Sperre wie der Playlist-Schreibtrichter, und die Fälligkeit wird dort direkt vor
/// dem Schreiben geprüft."**
///
/// Schreiber der Altnutzlast und ihre Sperre — alle laufen über `SourceMutationFunnel` und halten
/// `SourceWriteGate.sourceLifecycle` der Playlist für den ganzen Auftrag:
/// - Trichter-Update (`update`): iOS-Formular `SourceEditView`, `TVSourceEPGScreen.save`,
///   `TVSourceDetailScreen+Zugang` („Zugangsdaten neu eingeben"), `TVAddSourceFormScreen` (Bearbeiten),
///   `TVDraftReceiveScreen` und `CredentialPairingStore` (Kopplung).
/// - Anlegen (`create`), Ersetzen (`replace`, hält das Tor der alten Quelle bis nach der Neuanlage),
///   Löschen (`delete`, entfernt das Secret).
/// Übernahme und Nachzug nehmen dieselbe Sperre als äußerste (`EPGLegacyAdoption`).
@Suite struct EPGPlaylistLockTests {
    // MARK: Übernahme gegen ein zurückgerolltes Update

    @Test func theAdoptionNeverTakesTheProvisionalAddressOfAnUpdateThatIsRolledBack() async throws {
        let fx = try AdoptionFixture()
        let repository = SourceRepository(modelContainer: fx.container)
        await repository.setInjectedFailure(.applyEdit)
        let pause = FunnelStepPause()
        let funnel = SourceMutationFunnel(
            container: fx.container, store: fx.credentials, proceed: { true }, repository: repository,
            cacheClear: { _, _ in true },
            afterStep: { step in if step == .secretWritten { await pause.pause() } }
        )
        let provisional = try #require(M3UCredentialPayload.secretData(
            playlistURL: AdoptionFixture.playlistURL, epgOverrideURL: "https://vorlaeufig.example.test/guide.xml"
        ))
        let id = fx.playlist.id
        let updating = Task { await funnel.update(SourceEditRequest(id: id, displayName: nil, secret: provisional)) }
        await pause.waitUntilPaused()

        // Das Secret ist geschrieben, die Zeile noch nicht: Jetzt will die Übernahme lesen.
        let adoption = fx.adoption
        let playlist = fx.playlist
        let adopting = Task { try await adoption.adopt(playlist: playlist, action: .rename("Übernommen")) }
        await waitUntilWaiting(1, sourceID: id, on: .sourceLifecycle)
        await pause.release()

        #expect(await updating.value == .failed, "Zeilen-Save scheitert, die Nutzlast wird zurückgerollt")
        _ = try await adopting.value
        #expect(try await fx.device.repository.address(entryID: fx.entryID) == AdoptionFixture.legacyAddress)
        let restored = try ProviderAccess.m3uPayload(secret: try fx.payloadBytes())
        #expect(restored.epgOverrideURL == AdoptionFixture.legacyAddress, "die wiederhergestellte Nutzlast")
    }

    // MARK: Nachzug gegen eine Änderung der Altadresse

    enum PayloadChange: String, CaseIterable, Sendable { case replaced, removed }

    @Test(arguments: PayloadChange.allCases)
    func aWaitingCatchUpReadsTheLegacyAddressThatHoldsWhenItPassesTheLock(_ change: PayloadChange) async throws {
        let id = UUID()
        let phone = try AdoptionFixture(playlistID: id)
        let tv = try AdoptionFixture(playlistID: id, isAppleTV: true)
        try await phone.adoption.adopt(playlist: phone.playlist, action: .rename("Vom iPhone"))
        try await tv.device.receiveRows(from: phone.device)
        let attemptBefore = try tv.meta(tv.entryID)?.lastProgrammeAttemptID
        let holder = EPGGateHolder()
        let holding = Task { try await holder.hold(sourceID: id, on: .sourceLifecycle) }
        await holder.waitUntilEntered()
        let adoption = tv.adoption
        let playlist = tv.playlist
        let catchingUp = Task { try await adoption.catchUpLocalAddresses(playlists: [playlist]) }
        await waitUntilWaiting(1, sourceID: id, on: .sourceLifecycle)

        // Der Apple-TV-Editor (über den Trichter, unter derselben Sperre) ändert die Altadresse.
        let newer = "https://neu.example.test/tv.xml"
        switch change {
        case .replaced: try tv.overwritePayload(address: newer)
        case .removed: try tv.overwritePayload(address: nil)
        }
        await holder.release()
        try await holding.value
        let written = try await catchingUp.value

        switch change {
        case .replaced:
            #expect(written == 1)
            #expect(try await tv.device.repository.address(entryID: tv.entryID) == newer)
        case .removed:
            #expect(written == 0)
            #expect(try await tv.device.repository.address(entryID: tv.entryID) == nil)
            #expect(try tv.meta(tv.entryID)?.lastProgrammeAttemptID == attemptBefore, "nichts fällig: Kennung bleibt")
        }
    }

    // MARK: Doppelte Playlist-Zeilen

    /// Zwei Zeilen derselben ID mit verschiedenen Referenzen: Maßgeblich ist wie im Trichter die erste Zeile
    /// mit Referenz nach `createdAt` — in beiden Einfügereihenfolgen.
    @Test(arguments: [true, false])
    func duplicateRowsUseTheAuthoritativeRowForMarkerAndPayload(_ olderFirst: Bool) async throws {
        let fx = try AdoptionFixture()
        let older = "https://aelter.example.test/guide.xml"
        let newer = "https://juenger.example.test/guide.xml"
        try replaceRows(of: fx, olderFirst: olderFirst, rows: [
            DuplicateRow(createdAt: epgT0, address: older, marker: true),
            DuplicateRow(createdAt: epgT0.addingTimeInterval(60), address: newer, marker: true)
        ])

        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Übernommen"))

        #expect(try await fx.device.repository.address(entryID: fx.entryID) == older)
    }

    /// Markerregel: Es zählt nur der Marker der maßgeblichen Zeile. Trägt nur ein Duplikat den Marker, gibt es
    /// kein Altfeld (dessen Nutzlast würde nie gelesen) — in beiden Einfügereihenfolgen.
    @Test(arguments: [true, false])
    func aMarkerOnANonAuthoritativeDuplicateDoesNotCount(_ olderFirst: Bool) async throws {
        let fx = try AdoptionFixture()
        try replaceRows(of: fx, olderFirst: olderFirst, rows: [
            DuplicateRow(createdAt: epgT0, address: "https://a.example.test/guide.xml", marker: false),
            DuplicateRow(createdAt: epgT0.addingTimeInterval(60), address: "https://b.example.test/guide.xml", marker: true)
        ])

        await #expect(throws: EPGAdoptionError.noLegacyField) {
            try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("X"))
        }
        #expect(try await fx.rows().isEmpty)
    }

    /// Eine Zeile ohne Referenz ist nie maßgeblich, solange eine mit Referenz existiert.
    @Test(arguments: [true, false])
    func aRowWithoutReferenceNeverHidesTheLegacyField(_ olderFirst: Bool) async throws {
        let fx = try AdoptionFixture()
        let address = "https://mitref.example.test/guide.xml"
        try replaceRows(of: fx, olderFirst: olderFirst, rows: [
            DuplicateRow(createdAt: epgT0, address: nil, marker: false),
            DuplicateRow(createdAt: epgT0.addingTimeInterval(60), address: address, marker: true)
        ])

        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Übernommen"))

        #expect(try await fx.device.repository.address(entryID: fx.entryID) == address)
    }

    /// **Anzeige und Übernahme sind sich einig**: Bei Duplikaten mit abweichenden
    /// Markern zählt in beiden Wegen nur die maßgebliche Zeile. Sichtbar (Regel 3: eine andere Playlist liest
    /// den `custom`-Bestand) heißt übernehmbar; nicht sichtbar heißt nicht übernehmbar — in beiden
    /// Einfügereihenfolgen.
    @Test(arguments: [(true, true), (true, false), (false, true), (false, false)])
    func displayAndAdoptionAgreeOnDivergentDuplicateMarkers(_ olderFirst: Bool, _ authoritativeMarked: Bool) async throws {
        let fx = try AdoptionFixture()
        try await fx.seedOwnStore([("das.de", "Eigen")], origin: .custom)
        try replaceRows(of: fx, olderFirst: olderFirst, rows: [
            DuplicateRow(createdAt: epgT0, address: "https://massgeblich.example.test/guide.xml", marker: authoritativeMarked),
            DuplicateRow(createdAt: epgT0.addingTimeInterval(60), address: "https://duplikat.example.test/guide.xml", marker: !authoritativeMarked)
        ])
        let other = UUID()
        try seedSource(sourceID: other, in: fx.container)
        let store = ProgrammeStore.make(modelContainer: fx.container)
        await store.setReadScopeGateForTesting(true)
        let lookup = try #require(LiveProgrammeLayout.channelLookup(tvgID: "das.de", name: "", shiftSeconds: 0))

        let visible = try await store.nowNext(lookup: lookup, sourceID: other, at: AdoptionFixture.now).now?.title == "Eigen"
        let adopted: Bool
        do {
            try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Übernommen"))
            adopted = true
        } catch EPGAdoptionError.noLegacyField {
            adopted = false
        }

        #expect(visible == authoritativeMarked, "Anzeige folgt der maßgeblichen Zeile")
        #expect(adopted == visible, "sichtbar heißt übernehmbar, nicht sichtbar heißt nicht übernehmbar")
        if adopted {
            #expect(try await fx.device.repository.address(entryID: fx.entryID) == "https://massgeblich.example.test/guide.xml")
        }
    }

    private struct DuplicateRow {
        let createdAt: Date
        /// `nil`: Zeile ohne Referenz.
        let address: String?
        let marker: Bool
    }

    /// Ersetzt die Zeile der Playlist durch Duplikate derselben ID (Einfügereihenfolge wählbar).
    private func replaceRows(of fx: AdoptionFixture, olderFirst: Bool, rows: [DuplicateRow]) throws {
        try fx.removePlaylist()
        let context = ModelContext(fx.container)
        for row in olderFirst ? rows : rows.reversed() {
            var reference: UUID?
            if let address = row.address {
                let ref = UUID()
                let secret = try #require(M3UCredentialPayload.secretData(
                    playlistURL: AdoptionFixture.playlistURL, epgOverrideURL: address
                ))
                try fx.credentials.save(credentialRef: ref, secret: secret)
                reference = ref
            }
            let source = Source(kind: .m3uURL, displayName: "Meine Playlist", credentialRef: reference)
            source.id = fx.playlist.id
            source.createdAt = row.createdAt
            source.epgOverrideSetAt = row.marker ? epgT0 : nil
            context.insert(source)
            try context.save()
        }
    }
}
