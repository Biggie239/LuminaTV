import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 5a, Fix-Plan: Das Hauptbuch der Kopf-Adressen. Tickets ordnen Vollimporte (I2), die
/// Generation bindet Aufträge an den Kopf-Stand (I4), jeder Fehler sperrt (I6), die Wahl der stillen
/// Erneuerung folgt dem Vorrang eigene Adresse → Kopf → Ableitung (I5).
@Suite struct EPGHeaderLedgerTests {
    typealias Fixture = HeaderTestSupport.Fixture
    static let headerA = "https://epg.example.test/a.xml"
    static let headerB = "https://epg.example.test/b.xml"

    // MARK: - I2: Reihenfolge der Vollimporte

    @Test func aLateFullImportOfTheSameAddressNeverReplacesANewerHeader() async throws {
        let fx = try Fixture()
        let older = EPGHeaderLedger.issueTicket()
        let newer = EPGHeaderLedger.issueTicket()
        guard case .run = try await fx.start(header: Self.headerB, ticket: newer) else {
            Issue.record("kein Auftrag")
            return
        }
        let record = try fx.record()
        let attempt = try fx.attemptID()
        // Derselbe Abdruck, anderer Kopf — der ältere Import kommt erst jetzt am Start an.
        guard case .superseded = try await fx.start(header: Self.headerA, ticket: older) else {
            Issue.record("nicht überholt")
            return
        }
        #expect(try fx.record() == record)
        #expect(try fx.remembered() == Self.headerB)
        #expect(try fx.attemptID() == attempt)
    }

    @Test func aLateFullImportWithoutAHeaderNeverDeletesANewerHeader() async throws {
        let fx = try Fixture()
        let older = EPGHeaderLedger.issueTicket()
        let newer = EPGHeaderLedger.issueTicket()
        guard case .run = try await fx.start(header: Self.headerB, ticket: newer) else {
            Issue.record("kein Auftrag")
            return
        }
        let attempt = try fx.attemptID()
        guard case .superseded = try await fx.start(header: nil, ticket: older) else {
            Issue.record("nicht überholt")
            return
        }
        #expect(try fx.remembered() == Self.headerB)
        #expect(try fx.attemptID() == attempt)
    }

    @Test func anOlderImportIsAcceptedWhenTheNewerOneNeverReachedTheStart() async throws {
        let fx = try Fixture()
        let older = EPGHeaderLedger.issueTicket()
        _ = EPGHeaderLedger.issueTicket() // der neuere Import scheitert vor dem Start und kommt nie an
        guard case .run = try await fx.start(header: Self.headerA, ticket: older) else {
            Issue.record("nicht angenommen")
            return
        }
        #expect(try fx.remembered() == Self.headerA)
    }

    // MARK: - I4/I6: Fehler entwerten laufende Aufträge

    @Test(arguments: Failure.allCases)
    func aFailedStartInvalidatesARunningSilentOrder(_ failure: Failure) async throws {
        let fx = try Fixture()
        _ = try await titledImporter(fx, header: Self.headerA).import(fx.source)
        let before = try await titles(fx)
        let order = try await admitSilentOrder(fx)
        #expect(try order.isStillValid(in: ModelContext(fx.container)))

        let failing = fx.makeCache()
        await armFailure(failure, on: failing)
        await #expect(throws: HeaderTestFailure.self) { _ = try await fx.start(header: Self.headerB, cache: failing) }
        failing.setChangeRowReadFailureForTesting(nil)

        #expect(try !order.isStillValid(in: ModelContext(fx.container)))
        #expect(try await lateWrite(fx, order: order, asFeed: true))
        #expect(try await titles(fx) == before)
        #expect(try !fx.cache.orderCheck.admitFailureWord(order))
    }

    @Test func aStartWithoutAnOrderStillInvalidatesTheOldHeaderOrder() async throws {
        let fx = try Fixture()
        _ = try await titledImporter(fx, header: Self.headerA).import(fx.source)
        let order = try await admitSilentOrder(fx)
        // Eigene Adresse erwartet, hier nicht vorhanden: Ausgang ohne Auftrag, aber der Kopf wechselt.
        guard case .customAddressMissing = try await fx.start(header: Self.headerB, overrideExpected: true) else {
            Issue.record("kein customAddressMissing")
            return
        }
        #expect(try fx.remembered() == Self.headerB)
        #expect(try !order.isStillValid(in: ModelContext(fx.container)))
    }

    @Test func aRefusedRegistrationAfterAChangedHeaderStillInvalidatesAndBlocksNothing() async throws {
        let fx = try Fixture()
        _ = try await titledImporter(fx, header: Self.headerA).import(fx.source)
        let order = try await admitSilentOrder(fx)
        guard case .superseded = try await fx.start(header: Self.headerB, cache: await refusing(fx)) else {
            Issue.record("nicht überholt")
            return
        }
        #expect(try fx.remembered() == Self.headerB)
        #expect(!EPGHeaderLedger.snapshot(fx.source.id).blocked)
        #expect(try !order.isStillValid(in: ModelContext(fx.container)))
    }

    @Test func anUnchangedHeaderKeepsARunningSilentOrderValidWhenRegistrationIsRefused() async throws {
        let fx = try Fixture()
        _ = try await titledImporter(fx, header: Self.headerA).import(fx.source)
        let order = try await admitSilentOrder(fx)
        guard case .superseded = try await fx.start(header: Self.headerA, cache: await refusing(fx)) else {
            Issue.record("nicht überholt")
            return
        }
        #expect(try fx.remembered() == Self.headerA)
        #expect(try order.isStillValid(in: ModelContext(fx.container)))
    }

    @Test(arguments: [true, false])
    func aFailedLaterStartInvalidatesAnEarlierFullImportOrder(asFeed: Bool) async throws {
        let fx = try Fixture()
        _ = try await titledImporter(fx, header: Self.headerA).import(fx.source)
        let before = try await titles(fx)
        guard case .run(let order, _) = try await fx.start(header: asFeed ? Self.headerA : nil) else {
            Issue.record("kein Auftrag")
            return
        }
        let failing = fx.makeCache()
        await armFailure(.beforeKeychain, on: failing)
        await #expect(throws: HeaderTestFailure.self) { _ = try await fx.start(header: Self.headerB, cache: failing) }

        #expect(try !order.isStillValid(in: ModelContext(fx.container)))
        #expect(try await lateWrite(fx, order: order, asFeed: asFeed))
        #expect(try await titles(fx) == before)
    }

    // MARK: - I5: Vorrang der Wahl

    @Test func aValidCustomAddressIsUsedWhenNoHeaderIsRemembered() async throws {
        let fx = try Fixture(epgOverride: "https://epg.example.test/own.xml")
        try await seedHeaderOrigin(fx)
        let (importer, requests) = fx.importer(playlistHeader: nil)
        #expect(try await importer.refreshProgrammes(fx.source) == .refreshed(programmeCount: 1))
        #expect(requests.paths == ["/own.xml"])
    }

    @Test(arguments: ["gesperrt", "unlesbar"])
    func aValidCustomAddressIsUsedEvenWhenTheRememberedHeaderIsBlockedOrUnreadable(_ state: String) async throws {
        let fx = try Fixture(epgOverride: "https://epg.example.test/own.xml")
        try await seedHeaderOrigin(fx)
        try fx.plant(raw: Self.headerA)
        if state == "gesperrt" { EPGHeaderLedger.block(fx.source.id) } else { fx.backend.setFailReads(true) }
        let (importer, requests) = fx.importer(playlistHeader: nil)
        #expect(try await importer.refreshProgrammes(fx.source) == .refreshed(programmeCount: 1))
        #expect(requests.paths == ["/own.xml"])
        EPGHeaderLedger.lift(fx.source.id)
    }

    @Test func aMissingHeaderStillBlocksTheDerivation() async throws {
        let fx = try Fixture(secret: "https://provider.example/get.php?username=a&password=b")
        try await seedHeaderOrigin(fx)
        let (importer, requests) = fx.importer(playlistHeader: nil)
        #expect(try await importer.refreshProgrammes(fx.source) == .unavailable)
        #expect(requests.paths.isEmpty)
        #expect(try await titles(fx) == ["Alt"])
    }

    /// Während der Feed-Antwort ändert sich der Kopf-Stand (die Generation steigt).
    private func refreshWhileTheHeaderStateChanges(_ fx: Fixture) async throws -> ProgrammeRefreshOutcome {
        let id = fx.source.id
        let list = HeaderTestSupport.playlist(header: nil)
        let transport = HTTPTransport { url in
            if url.path.hasSuffix(".xml") {
                EPGHeaderLedger.advance(id)
                return Data(HeaderTestSupport.xmltv.utf8)
            }
            return Data(list.utf8)
        }
        return try await SourceImporter(transport: transport, store: fx.credentials, cache: fx.cache)
            .refreshProgrammes(fx.source)
    }

    @Test func aSilentCustomOrderIsNotBoundToTheHeaderGeneration() async throws {
        let fx = try Fixture(epgOverride: "https://epg.example.test/own.xml")
        try await seedHeaderOrigin(fx)
        #expect(try await refreshWhileTheHeaderStateChanges(fx) == .refreshed(programmeCount: 1))
    }

    @Test func aSilentHeaderOrderIsBoundToTheHeaderGeneration() async throws {
        let fx = try Fixture()
        try await seedHeaderOrigin(fx)
        try fx.plant(raw: Self.headerA)
        #expect(try await refreshWhileTheHeaderStateChanges(fx) == .superseded, "PR 5b (E-7): überholt")
        #expect(try await titles(fx) == ["Alt"])
    }

    // MARK: - D2 und Reset

    @Test func aFailedForgetOnDeletionKeepsTheHeaderBlocked() async throws {
        let fx = try Fixture()
        _ = try await fx.importer(playlistHeader: Self.headerA).0.import(fx.source)
        fx.backend.setFailRemovals(true)
        _ = try await fx.cache.removeAll(sourceID: fx.source.id)
        #expect(EPGHeaderLedger.snapshot(fx.source.id).blocked)
        fx.backend.setFailRemovals(false)
        _ = try await fx.cache.removeAll(sourceID: fx.source.id)
        #expect(!EPGHeaderLedger.snapshot(fx.source.id).blocked)
        #expect(fx.backend.count == 0)
    }

    @Test func aResetDuringTheStartBlocksNothingButInvalidatesBoundOrders() async throws {
        let fx = try Fixture()
        _ = try await titledImporter(fx, header: Self.headerA).import(fx.source)
        let order = try await admitSilentOrder(fx)
        let gate = ActivityQuiesce()
        fx.backend.setAfterWrite { account in
            if account.hasPrefix("epg-header.") { gate.engage() }
        }
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) { _ = try await fx.start(header: Self.headerB) }
        }
        #expect(!EPGHeaderLedger.snapshot(fx.source.id).blocked)
        #expect(try !order.isStillValid(in: ModelContext(fx.container)))
    }
}

extension EPGHeaderLedgerTests {
    // MARK: - Gerüst

    /// Ein stiller Lauf, der angemeldet ist und seine Feed-Antwort noch nicht abgeliefert hat.
    private func admitSilentOrder(_ fx: Fixture, bound: Bool = true) async throws -> EPGOrder {
        let id = fx.source.id
        let admission = try await fx.cache.beginPlaylistRefreshAttempt(
            storeID: id, at: Date(), orderGuard: fx.cache.orderCheck, expectedWrite: .legacyPath,
            select: {
                PlaylistRefreshSelection(value: true, headerGeneration: bound ? EPGHeaderLedger.snapshot(id).generation : nil)
            }
        )
        guard case .admitted(let order, _) = admission else { throw HeaderTestFailure() }
        return order
    }

    private func titledImporter(_ fx: Fixture, header: String?) -> SourceImporter {
        let list = HeaderTestSupport.playlist(header: header)
        let transport = HTTPTransport { url in
            func feed(_ title: String) -> Data {
                Data(HeaderTestSupport.xmltv.replacingOccurrences(of: "Neue Sendung", with: title).utf8)
            }
            if url.path == "/a.xml" { return feed("Sendung A") }
            if url.path == "/b.xml" { return feed("Sendung B") }
            return Data(list.utf8)
        }
        return SourceImporter(transport: transport, store: fx.credentials, cache: fx.cache)
    }

    private func titles(_ fx: Fixture) async throws -> [String] {
        try await fx.cache.programmes(sourceID: fx.source.id).map(\.title)
    }

    /// Lässt den alten Auftrag nachträglich schreiben: Feed oder Leerpfad. Gibt zurück, ob er scheitern musste.
    private func lateWrite(_ fx: Fixture, order: EPGOrder, asFeed: Bool) async throws -> Bool {
        if asFeed {
            let importer = titledImporter(fx, header: nil)
            let result = try await importer.runEPGStage(
                from: [try #require(URL(string: Self.headerA))], sourceID: fx.source.id,
                timing: ImportTimingRecorder(sourceID: fx.source.id, route: ImportTimingRoute(.m3uURL)),
                onEvent: nil, epgOrigin: .set("header"), expectedWrite: .legacyPath, admittedOrder: order
            )
            return result.failed
        }
        do {
            try await fx.cache.replaceProgrammes(order: order, [], epgOrigin: .set(nil), orderGuard: fx.cache.orderCheck)
            return false
        } catch is EPGOrderSuperseded {
            return true
        }
    }

    enum Failure: CaseIterable, CustomTestStringConvertible {
        case beforeKeychain, beforeRegistration, registrationThrows
        var testDescription: String {
            switch self {
            case .beforeKeychain: "vor dem Schlüsselbund"
            case .beforeRegistration: "vor der Anmeldung"
            case .registrationThrows: "Anmeldung wirft"
            }
        }
    }

    private func armFailure(_ failure: Failure, on cache: ChannelCacheRepository) async {
        await cache.setStartFailureForTest { phase in
            switch (failure, phase) {
            case (.beforeKeychain, .beforeKeychain), (.beforeRegistration, .beforeRegistration):
                throw HeaderTestFailure()
            case (.registrationThrows, .beforeRegistration):
                // Erst nach der Tabellenentscheidung: die Anmeldung selbst liest die Änderungszeilen nicht lesbar.
                cache.setChangeRowReadFailureForTesting(HeaderTestFailure())
            default: break
            }
        }
    }

    private func refusing(_ fx: Fixture) async -> ChannelCacheRepository {
        let cache = fx.makeCache()
        await cache.setOrderGuardForTest(RefusingAdmission())
        return cache
    }

    private func seedHeaderOrigin(_ fx: Fixture) async throws {
        try await fx.cache.replaceProgrammes(sourceID: fx.source.id, [
            CachedProgrammeDTO(
                channelTvgID: "das.de", title: "Alt",
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 2_000)
            )
        ], epgOrigin: .set("header"))
    }

}

/// Eine Auftragsprüfung, die jede Anmeldung ablehnt.
private struct RefusingAdmission: EPGOrderGuard {
    func admitAttempt(_ order: EPGOrder) throws -> Bool { false }
    func admitMarker(_ order: EPGOrder) throws -> Bool { true }
    func admitFailureWord(_ order: EPGOrder) throws -> Bool { true }
}
