import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 2: „Ein Auftrag erfasst Adresse, Adressfassung und Kennung aus
/// einem konsistenten Stand; kein Adresswechsel liegt zwischen Anmeldung und Adresslesen."
///
/// Ein **neuer** Abruf, der genau zwischen Entwerten und Adressschreiben startet, wartet am Tor der
/// Quelle und liest danach die neue Adresse. Dazu der Reset an dieser Grenze (Plan §8 Nr. 13) und
/// `recoverPendingWrites`.
@Suite struct EPGAddressChangeGateTests {
    private let newTVAddress = "https://neu.example.test/tv.xml"
    private let newPhoneAddress = "https://neu.example.test/epg.xml"

    /// Ein Abruf mit der echten Prüfung, der die Adresse, die er herunterlädt, aufschreibt.
    private func recordingRefresher(
        _ tv: AppleTVEPGFixture, urls: EPGFileBox, fails: Bool = false
    ) -> EPGSourceRefresher {
        tv.refresher { url, _ in
            urls.add(url)
            if fails { throw TransportFailure() }
            return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 2))
        }
    }

    @Test func aNewRunStartedBetweenTheStepsCarriesTheNewAddressAndSucceeds() async throws {
        let tv = try await AppleTVEPGFixture()
        let urls = EPGFileBox()
        let refresher = recordingRefresher(tv, urls: urls)
        let box = EPGTaskBox()

        var change = EPGAddressChange(sources: tv.device.repository, cache: tv.cache)
        change.betweenSteps = {
            box.start { try await refresher.refreshEPGSource(entryID: tv.entryID) }
            await waitUntilQueuedAtTheGate(tv.entryID)
        }
        try await change.saveLocalAddress(entryID: tv.entryID, address: newTVAddress)

        #expect(try await box.value() == .updated(count: 2, truncated: false))
        #expect(urls.urls.map(\.absoluteString) == [newTVAddress], "der neue Lauf liest die Adresse erst nach Schritt 2")
        #expect(try tv.meta()?.activeProgrammeGeneration != nil)
    }

    @Test func aNewRunStartedBetweenTheStepsThatFailsWritesItsWordForTheNewAddress() async throws {
        let tv = try await AppleTVEPGFixture()
        let urls = EPGFileBox()
        let refresher = recordingRefresher(tv, urls: urls, fails: true)
        let box = EPGTaskBox()

        var change = EPGAddressChange(sources: tv.device.repository, cache: tv.cache)
        change.betweenSteps = {
            box.start { try await refresher.refreshEPGSource(entryID: tv.entryID) }
            await waitUntilQueuedAtTheGate(tv.entryID)
        }
        try await change.saveLocalAddress(entryID: tv.entryID, address: newTVAddress)

        #expect(try await box.value() == .failed(.download))
        #expect(urls.urls.map(\.absoluteString) == [newTVAddress])
        #expect(try await tv.cache.programmeAttemptStatus(sourceID: tv.entryID).failureWord == .download)
    }

    @Test func aNewRunStartedBetweenTheStepsOnIPhoneReadsTheNewVersion() async throws {
        let fx = try await ExternalEPGFixture()
        let urls = EPGFileBox()
        let repository = fx.device.repository
        let refresher = EPGSourceRefresher(
            cache: fx.cache, loadAddress: { try await repository.address(entryID: $0) },
            download: { url, _ in
                urls.add(url)
                return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 1))
            },
            orderGuard: fx.cache.orderCheck, clock: { EPGExternalFixtures.now }
        )
        let box = EPGTaskBox()

        var change = EPGAddressChange(sources: repository, cache: fx.cache)
        change.betweenSteps = {
            box.start { try await refresher.refreshEPGSource(entryID: fx.entryID) }
            await waitUntilQueuedAtTheGate(fx.entryID)
        }
        try await change.setAddress(entryID: fx.entryID, address: newPhoneAddress)

        #expect(try await box.value() == .updated(count: 1, truncated: false))
        #expect(urls.urls.map(\.absoluteString) == [newPhoneAddress])
    }

    // MARK: - Reset an der Grenze (Plan §8 Nr. 13)

    @Test func aResetBetweenInvalidationAndTheKeychainWriteLeavesTheOldAddressAndAnInvalidOrder() async throws {
        let tv = try await AppleTVEPGFixture()
        let started = EPGSignal()
        let resume = EPGSignal()
        let run = Task {
            try await tv.refresher { _, _ in
                started.fire()
                await resume.wait()
                return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 2))
            }.refreshEPGSource(entryID: tv.entryID)
        }
        await started.wait()
        let gate = ActivityQuiesce()
        var change = EPGAddressChange(sources: tv.device.repository, cache: tv.cache)
        change.betweenSteps = {
            gate.engage()
            resume.fire()
            await waitUntilQueuedAtTheGate(tv.entryID)
        }

        await #expect(throws: ActivityQuiesced.self) {
            try await ActivityQuiesce.$current.withValue(gate) {
                try await change.saveLocalAddress(entryID: tv.entryID, address: newTVAddress)
            }
        }

        #expect(try await run.value == .superseded, "der alte Auftrag ist schon entwertet")
        #expect(try await tv.device.repository.address(entryID: tv.entryID) == tv.address, "nichts in den Schlüsselbund geschrieben")
        #expect(try tv.meta()?.activeProgrammeGeneration == nil)
    }

    @Test func aResetBetweenInvalidationAndTheNewVersionWritesNoVersionOnIPhone() async throws {
        let fx = try await ExternalEPGFixture()
        let versionsBefore = try fx.device.versions(of: fx.entryID)
        let gate = ActivityQuiesce()
        var change = EPGAddressChange(sources: fx.device.repository, cache: fx.cache)
        change.betweenSteps = { gate.engage() }

        await #expect(throws: ActivityQuiesced.self) {
            try await ActivityQuiesce.$current.withValue(gate) {
                try await change.setAddress(entryID: fx.entryID, address: newPhoneAddress)
            }
        }

        #expect(try fx.device.versions(of: fx.entryID) == versionsBefore)
        #expect(try await fx.device.repository.address(entryID: fx.entryID) == fx.address)
    }

    // MARK: - recoverPendingWrites

    /// Der Rückbau löscht nur Fassungen ohne Zeile — nie die geltende Fassung eines laufenden
    /// Auftrags. Er läuft mitten im Abruf; der Auftrag bleibt gültig und trägt seine Adresse.
    @Test func recoveringPendingWritesNeverTouchesTheAddressOfARunningOrder() async throws {
        let fx = try await ExternalEPGFixture()
        let orphan = UUID()
        try fx.device.store.markPending(entryID: fx.entryID, version: orphan)
        try fx.device.store.save(entryID: fx.entryID, address: "https://verwaist.example.test/x.xml", version: orphan)

        let outcome = try await fx.refresher(guard: fx.cache.orderCheck) { _, _ in
            #expect(try await fx.device.repository.recoverPendingWrites() == 1)
            return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 1))
        }.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .updated(count: 1, truncated: false))
        #expect(try await fx.device.repository.address(entryID: fx.entryID) == fx.address)
        #expect(try !fx.device.versions(of: fx.entryID).contains(orphan))
    }
}

/// Hält eine Task, die erst in einem `@Sendable`-Rückruf entsteht.
final class EPGTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<EPGRefreshOutcome, any Error>?

    func start(_ operation: @escaping @Sendable () async throws -> EPGRefreshOutcome) {
        lock.withLock { task = Task { try await operation() } }
    }

    func value() async throws -> EPGRefreshOutcome {
        let current = lock.withLock { task }
        guard let current else { throw TransportFailure() }
        return try await current.value
    }
}
