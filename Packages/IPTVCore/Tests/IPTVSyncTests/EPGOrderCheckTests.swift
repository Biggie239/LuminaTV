import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 2, Plan §7.2 und §9.2 (Fehlerklasse B): Der Abruf einer externen Quelle übernimmt sein
/// Ergebnis nur, solange sein Auftrag gilt — geprüft mit der **echten** Prüfung (`EPGOrderCheck`)
/// über einen frischen Kontext.
///
/// **Zurückgehaltener Abgleich:** Es läuft nie ein Abgleich-Durchlauf. Änderungen kommen als Zeilen
/// über einen zweiten Kontext (wie aus iCloud) oder über den Schreibweg selbst; der Schreibvorgang
/// muss allein an der Prüfung scheitern.
@Suite struct EPGOrderCheckTests {
    private let xml = EPGExternalFixtures.self

    @Test func theRealCheckLetsAnUndisturbedRefreshThrough() async throws {
        let fx = try await ExternalEPGFixture()
        let outcome = try await checked(fx) { _, _ in try xml.downloaded(xml.xmltv(count: 2)) }
            .refreshEPGSource(entryID: fx.entryID)
        #expect(outcome == .updated(count: 2, truncated: false))
        #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration != nil)
    }

    @Test func theProductionRefresherUsesTheRealCheck() async throws {
        let fx = try await ExternalEPGFixture()
        let refresher = EPGSourceRefresher.make(
            cache: fx.cache, loadAddress: { _ in fx.address },
            download: { _, _ in
                try await fx.device.repository.setEnabled(entryID: fx.entryID, enabled: false)
                return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 1))
            }
        )
        #expect(try await refresher.refreshEPGSource(entryID: fx.entryID) == .superseded)
        #expect(refresher.orderGuard is EPGOrderCheck)
    }

    // MARK: - B1: lokale Adressänderung

    @Test func b1ALocalAddressChangeDuringTheDownloadDiscardsTheSwap() async throws {
        let fx = try await ExternalEPGFixture()
        let outcome = try await checked(fx) { _, _ in
            // Ohne die Reihenfolge aus R3-3: allein die neue Fassung macht den Auftrag ungültig.
            try await fx.device.repository.setAddress(entryID: fx.entryID, address: "https://neu.example.test/epg.xml")
            return try xml.downloaded(xml.xmltv(count: 3))
        }.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .superseded)
        try await expectNothingSwapped(fx)
    }

    // MARK: - B2: Änderung oder Löschung aus iCloud

    @Test func b2AnAddressChangeArrivingFromICloudDiscardsTheSwap() async throws {
        let fx = try await ExternalEPGFixture()
        let row = EPGChangeRow(
            kind: .address, entryID: fx.entryID, counter: 1, createdAt: epgT0.addingTimeInterval(60),
            addressVersionID: UUID()
        )
        let outcome = try await checked(fx) { _, _ in
            try arriveFromICloud([row], in: fx.container)
            return try xml.downloaded(xml.xmltv(count: 3))
        }.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .superseded)
        try await expectNothingSwapped(fx)
    }

    @Test func b2ADeletionArrivingFromICloudDiscardsTheSwap() async throws {
        let fx = try await ExternalEPGFixture()
        let row = EPGChangeRow(kind: .delete, entryID: fx.entryID, counter: 1, createdAt: epgT0.addingTimeInterval(60))
        let outcome = try await checked(fx) { _, _ in
            try arriveFromICloud([row], in: fx.container)
            return try xml.downloaded(xml.xmltv(count: 3))
        }.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .superseded)
        #expect(try fx.rowCount(sourceID: fx.entryID) == 0)
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == nil)
    }

    // MARK: - B3: Reset

    @Test func b3AResetDuringTheDownloadWritesNeitherMarkerNorWord() async throws {
        let fx = try await ExternalEPGFixture()
        let gate = ActivityQuiesce()
        let refresher = checked(fx) { _, _ in
            gate.engage()
            return try xml.downloaded(xml.xmltv(count: 3))
        }

        await #expect(throws: ActivityQuiesced.self) {
            _ = try await ActivityQuiesce.$current.withValue(gate) {
                try await refresher.refreshEPGSource(entryID: fx.entryID)
            }
        }
        try await expectNothingSwapped(fx)
    }

    @Test func b3AFinishedResetBeforeTheSwapLeavesNoTrace() async throws {
        let fx = try await ExternalEPGFixture()
        let outcome = try await checked(fx) { _, _ in
            // Der Reset hat beide Bestände geräumt: keine Änderungszeilen, keine Meta-Zeilen.
            let context = ModelContext(fx.container)
            try context.delete(model: EPGSourceChange.self)
            try context.delete(model: CachedSourceMeta.self)
            try context.save()
            return try xml.downloaded(xml.xmltv(count: 3))
        }.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .superseded)
        #expect(try fx.rowCount(sourceID: fx.entryID) == 0)
        #expect(try fx.meta(sourceID: fx.entryID) == nil)
    }

    // MARK: - B5, B6: neuerer Versuch

    @Test func b5TheFailureWordOfAnOlderRunIsDroppedAfterANewerAttempt() async throws {
        let fx = try await ExternalEPGFixture()
        let outcome = try await checked(fx) { _, _ in
            _ = try await fx.cache.beginProgrammeAttempt(
                storeID: fx.entryID, purpose: .import, at: epgT0, orderGuard: fx.cache.orderCheck
            )
            throw TransportFailure()
        }.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .superseded)
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == nil)
    }

    @Test func b6TheMarkerOfAnOlderRunIsDroppedAfterANewerAttempt() async throws {
        let fx = try await ExternalEPGFixture()
        let outcome = try await checked(fx) { _, _ in
            _ = try await fx.cache.beginProgrammeAttempt(
                storeID: fx.entryID, purpose: .import, at: epgT0, orderGuard: fx.cache.orderCheck
            )
            return try xml.downloaded(xml.xmltv(count: 3))
        }.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .superseded)
        try await expectNothingSwapped(fx)

        // Der neuere Lauf selbst gelingt.
        let newer = try await checked(fx) { _, _ in try xml.downloaded(xml.xmltv(count: 1)) }
            .refreshEPGSource(entryID: fx.entryID)
        #expect(newer == .updated(count: 1, truncated: false))
    }

    // MARK: - B17, B18: Wirksamkeit aus iCloud

    @Test func b17ASourceSwitchedOffFromICloudBeforeTheMarkerGetsNoMarker() async throws {
        let fx = try await ExternalEPGFixture()
        let row = EPGChangeRow(kind: .enabled, entryID: fx.entryID, counter: 1, createdAt: epgT0.addingTimeInterval(60), flag: false)
        let outcome = try await checked(fx) { _, _ in
            try arriveFromICloud([row], in: fx.container)
            return try xml.downloaded(xml.xmltv(count: 3))
        }.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .superseded)
        try await expectNothingSwapped(fx)
    }

    @Test func b17ASourceThatSlidesOutOfTheFirstFiveGetsNoMarker() async throws {
        let fx = try await ExternalEPGFixture()
        // Fünf eingeschaltete Quellen eines anderen Geräts, alle vor unserer (sortIndex 0).
        let rows = (1...5).map { index in
            EPGChangeRow(
                kind: .create, entryID: UUID(), counter: 0, createdAt: epgT0.addingTimeInterval(Double(index)),
                displayName: "Fern \(index)", addressVersionID: UUID(), flag: true, sortIndex: -index
            )
        }
        let outcome = try await checked(fx) { _, _ in
            try arriveFromICloud(rows, in: fx.container)
            return try xml.downloaded(xml.xmltv(count: 3))
        }.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .superseded)
        try await expectNothingSwapped(fx)
        #expect(try await fx.device.repository.settings().entry(fx.entryID)?.isEffective == false)
    }

    @Test func b18ALateFailureAfterARemoteSwitchOffWritesNoWord() async throws {
        let fx = try await ExternalEPGFixture()
        let row = EPGChangeRow(kind: .enabled, entryID: fx.entryID, counter: 1, createdAt: epgT0.addingTimeInterval(60), flag: false)
        let outcome = try await checked(fx) { _, _ in
            try arriveFromICloud([row], in: fx.container)
            throw TransportFailure()
        }.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .superseded)
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == nil)
    }

    // MARK: - Anmelden

    @Test func aSourceThatIsNotEffectiveIsNotAdmittedAtAll() async throws {
        let fx = try await ExternalEPGFixture()
        try await fx.device.repository.setEnabled(entryID: fx.entryID, enabled: false)
        let downloads = EPGCallCounter()
        let outcome = try await checked(fx) { _, _ in
            downloads.bump()
            return try xml.downloaded(xml.xmltv(count: 1))
        }.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .superseded)
        #expect(downloads.value == 0)
        #expect(try fx.meta(sourceID: fx.entryID) == nil, "nicht zugelassen: nichts geschrieben")
    }

    @Test func theOrderCarriesTheAddressVersionThatAppliedAtRegistration() async throws {
        let fx = try await ExternalEPGFixture()
        let expected = try await fx.device.repository.settings().entry(fx.entryID)?.addressVersionID
        let order = try #require(try await fx.cache.beginProgrammeAttempt(
            storeID: fx.entryID, purpose: .import, at: epgT0, orderGuard: fx.cache.orderCheck
        ))
        #expect(order.addressVersionID == expected)
        #expect(order.purpose == .import)
        #expect(try order.isStillValid(in: ModelContext(fx.container)))
    }
}

/// B-905 PR 2, R3-3 und B16: Ein Adresswechsel setzt **zuerst** eine frische Auftragskennung und
/// schreibt **danach** die Adresse, beides unter dem Tor der Quelle. Genau zwischen den beiden
/// Schritten kehrt ein alter Lauf zurück; er wartet am Tor und scheitert danach an der Kennung.
@Suite struct EPGAddressChangeOrderTests {
    private let xml = EPGExternalFixtures.self

    // MARK: - B16: Adresswechsel in der Reihenfolge von R3-3

    @Test func b16AnOldSuccessReturningBetweenTheTwoStepsFailsOnAppleTV() async throws {
        let tv = try await AppleTVEPGFixture()
        let started = EPGSignal()
        let resume = EPGSignal()
        let run = Task {
            try await tv.refresher { _, _ in
                started.fire()
                await resume.wait()
                return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 3))
            }.refreshEPGSource(entryID: tv.entryID)
        }
        await started.wait()
        let versionBefore = try await tv.device.repository.settings().entry(tv.entryID)?.addressVersionID

        var change = EPGAddressChange(sources: tv.device.repository, cache: tv.cache)
        change.betweenSteps = {
            resume.fire()
            await waitUntilQueuedAtTheGate(tv.entryID)
        }
        try await change.saveLocalAddress(entryID: tv.entryID, address: "https://neu.example.test/tv.xml")

        #expect(try await run.value == .superseded)
        #expect(try tv.meta()?.activeProgrammeGeneration == nil)
        #expect(try await tv.device.repository.address(entryID: tv.entryID) == "https://neu.example.test/tv.xml")
        #expect(try await tv.device.repository.settings().entry(tv.entryID)?.addressVersionID == versionBefore,
                "Apple TV: dieselbe Fassung, nur die Kennung unterscheidet")
    }

    @Test func b16AnOldFailureReturningBetweenTheTwoStepsWritesNoWordOnAppleTV() async throws {
        let tv = try await AppleTVEPGFixture()
        let started = EPGSignal()
        let resume = EPGSignal()
        let run = Task {
            try await tv.refresher { _, _ in
                started.fire()
                await resume.wait()
                throw TransportFailure()
            }.refreshEPGSource(entryID: tv.entryID)
        }
        await started.wait()

        var change = EPGAddressChange(sources: tv.device.repository, cache: tv.cache)
        change.betweenSteps = {
            resume.fire()
            await waitUntilQueuedAtTheGate(tv.entryID)
        }
        try await change.saveLocalAddress(entryID: tv.entryID, address: "https://neu.example.test/tv.xml")

        #expect(try await run.value == .superseded)
        #expect(try await tv.cache.programmeAttemptStatus(sourceID: tv.entryID).failureWord == nil)
    }

    @Test func b16TheSameOrderHoldsOnIPhoneAndIPad() async throws {
        let fx = try await ExternalEPGFixture()
        let started = EPGSignal()
        let resume = EPGSignal()
        let refresher = checked(fx) { _, _ in
            started.fire()
            await resume.wait()
            return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 3))
        }
        let run = Task { try await refresher.refreshEPGSource(entryID: fx.entryID) }
        await started.wait()

        var change = EPGAddressChange(sources: fx.device.repository, cache: fx.cache)
        change.betweenSteps = {
            resume.fire()
            await waitUntilQueuedAtTheGate(fx.entryID)
        }
        try await change.setAddress(entryID: fx.entryID, address: "https://neu.example.test/epg.xml")

        #expect(try await run.value == .superseded)
        try await expectNothingSwapped(fx)
    }

    /// Scheitert das Schreiben der Adresse nach Schritt 1, bleibt nur ein ungültiger Auftrag
    /// zurück — der nächste Abruf meldet sich neu an und gelingt.
    @Test func aFailedAddressWriteLeavesOnlyAnInvalidOrderBehind() async throws {
        let fx = try await ExternalEPGFixture()
        let started = EPGSignal()
        let resume = EPGSignal()
        let refresher = checked(fx) { _, _ in
            started.fire()
            await resume.wait()
            return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 3))
        }
        let run = Task { try await refresher.refreshEPGSource(entryID: fx.entryID) }
        await started.wait()

        // iPhone darf nicht gerätelokal überschreiben: Schritt 2 scheitert.
        let change = EPGAddressChange(sources: fx.device.repository, cache: fx.cache)
        await #expect(throws: EPGAddressStoreError.localOverwriteNotAllowed) {
            try await change.saveLocalAddress(entryID: fx.entryID, address: "https://neu.example.test/epg.xml")
        }
        resume.fire()

        #expect(try await run.value == .superseded)
        let retry = try await checked(fx) { _, _ in try xml.downloaded(xml.xmltv(count: 1)) }
            .refreshEPGSource(entryID: fx.entryID)
        #expect(retry == .updated(count: 1, truncated: false))
    }
}

/// Ein Apple TV mit einer externen Quelle: gerätelokaler Schlüsselbund, darf unter der geltenden
/// Fassung überschreiben.
struct AppleTVEPGFixture {
    let device: EPGDevice
    let cache: ChannelCacheRepository
    let entryID: UUID
    let address = "https://alt.example.test/tv.xml"

    init() async throws {
        device = try EPGDevice(isAppleTV: true)
        cache = ChannelCacheRepository.make(modelContainer: device.container)
        entryID = try await device.repository.create(name: "TV", address: address)
    }

    func meta() throws -> CachedSourceMeta? {
        let id = entryID
        return try ModelContext(device.container).fetch(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == id })
        ).first
    }

    /// Mit der echten Prüfung; die Adresse liest der Abruf aus dem Gerät.
    func refresher(download: @escaping @Sendable (URL, Int) async throws -> URL) -> EPGSourceRefresher {
        let repository = device.repository
        return EPGSourceRefresher(
            cache: cache, loadAddress: { try await repository.address(entryID: $0) }, download: download,
            orderGuard: cache.orderCheck, clock: { EPGExternalFixtures.now }
        )
    }
}

/// Fügt Zeilen über einen eigenen Kontext ein, so wie CloudKit sie von einem anderen Gerät liefert —
/// kein Repository, kein Abgleich.
private func arriveFromICloud(_ rows: [EPGChangeRow], in container: ModelContainer) throws {
    let context = ModelContext(container)
    for row in rows { context.insert(row.makeModel()) }
    try context.save()
}

/// Ein Abruf mit der echten Prüfung.
private func checked(
    _ fx: ExternalEPGFixture, download: @escaping @Sendable (URL, Int) async throws -> URL
) -> EPGSourceRefresher {
    fx.refresher(guard: fx.cache.orderCheck, download: download)
}

private func expectNothingSwapped(
    _ fx: ExternalEPGFixture, sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration == nil, sourceLocation: sourceLocation)
    #expect(try fx.rowCount(sourceID: fx.entryID) == 0, "Staging verworfen", sourceLocation: sourceLocation)
    #expect(try await fx.status(sourceID: fx.entryID).failureWord == nil, sourceLocation: sourceLocation)
}

/// Wartet, bis ein Lauf am Tor der Quelle ansteht — so ist belegt, dass er genau zwischen den beiden
/// Schritten des Adresswechsels zurückkehrt bzw. sich anmelden will.
func waitUntilQueuedAtTheGate(_ sourceID: UUID) async {
    while await SourceWriteGate.shared.state(sourceID: sourceID).waiting < 1 {
        await Task.yield()
    }
}
