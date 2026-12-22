import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 5b, Plan §23.4: Fälligkeit und Reihenfolge der Erneuerung — rein, ohne Netz.
@Suite struct EPGRefreshPlanTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }

    // MARK: - Fälligkeit (K-07)

    struct DueCase: Sendable, CustomTestStringConvertible {
        let name: String
        let interval: Int?
        let refreshedHoursAgo: Double?
        let attemptedHoursAgo: Double?
        let due: Bool
        var testDescription: String { name }
    }

    static let dueCases: [DueCase] = [
        DueCase(name: "nie gelaufen, Vorgabe", interval: nil, refreshedHoursAgo: nil, attemptedHoursAgo: nil, due: true),
        DueCase(name: "Vorgabe 12 h, vor 11 h", interval: nil, refreshedHoursAgo: 11, attemptedHoursAgo: nil, due: false),
        DueCase(name: "Vorgabe 12 h, vor 12 h", interval: nil, refreshedHoursAgo: 12, attemptedHoursAgo: nil, due: true),
        DueCase(name: "6 h, vor 5 h", interval: 6, refreshedHoursAgo: 5, attemptedHoursAgo: nil, due: false),
        DueCase(name: "6 h, vor 7 h", interval: 6, refreshedHoursAgo: 7, attemptedHoursAgo: nil, due: true),
        DueCase(name: "24 h, vor 13 h", interval: 24, refreshedHoursAgo: 13, attemptedHoursAgo: nil, due: false),
        DueCase(name: "48 h, vor 47 h", interval: 48, refreshedHoursAgo: 47, attemptedHoursAgo: nil, due: false),
        DueCase(name: "48 h, vor 49 h", interval: 48, refreshedHoursAgo: 49, attemptedHoursAgo: nil, due: true),
        DueCase(name: "Nur von Hand, nie gelaufen", interval: 0, refreshedHoursAgo: nil, attemptedHoursAgo: nil, due: false),
        DueCase(name: "Nur von Hand, uralt", interval: 0, refreshedHoursAgo: 1_000, attemptedHoursAgo: nil, due: false),
        DueCase(name: "Versuch vor 30 min sperrt", interval: 6, refreshedHoursAgo: 100, attemptedHoursAgo: 0.5, due: false),
        DueCase(name: "Versuch vor 61 min sperrt nicht", interval: 6, refreshedHoursAgo: 100, attemptedHoursAgo: 61.0 / 60, due: true),
        DueCase(name: "Uhr zurückgestellt: Versuchsstempel in der Zukunft zählt nicht", interval: 6, refreshedHoursAgo: 100,
                attemptedHoursAgo: -2, due: true),
        DueCase(name: "Uhr zurückgestellt: Erneuerungsstempel in der Zukunft zählt nicht", interval: 6, refreshedHoursAgo: -2,
                attemptedHoursAgo: nil, due: true)
    ]

    @Test(arguments: dueCases)
    func isDueWithInterval(_ item: DueCase) {
        let due = EPGRefreshPolicy.isDue(
            lastRefreshAt: item.refreshedHoursAgo.map(ago), lastAttemptAt: item.attemptedHoursAgo.map(ago),
            intervalHours: item.interval, now: now
        )
        #expect(due == item.due)
    }

    @Test func theOldOverloadStaysAsItWas() {
        #expect(EPGRefreshPolicy.isDue(lastRefreshAt: ago(13), lastAttemptAt: nil, now: now))
        #expect(!EPGRefreshPolicy.isDue(lastRefreshAt: ago(11), lastAttemptAt: nil, now: now))
        #expect(!EPGRefreshPolicy.isDue(lastRefreshAt: ago(13), lastAttemptAt: ago(0.5), now: now))
    }

    // MARK: - Plan

    private let playlist = UUID()
    private func provider(
        write: EPGStorePolicy.ImportWrite = .legacyPath, interval: Int? = nil, refreshed: Date? = nil, attempted: Date? = nil
    ) -> EPGRefreshFacts.Provider {
        EPGRefreshFacts.Provider(
            playlist: playlist, importWrite: write, intervalHours: interval, lastRefreshAt: refreshed, lastAttemptAt: attempted
        )
    }

    private func external(
        interval: Int? = nil, refreshed: Date? = nil, attempted: Date? = nil, marker: Bool = false,
        address: EPGAddressAvailability = .local, replaces: Bool = false
    ) -> EPGRefreshFacts.External {
        EPGRefreshFacts.External(
            entryID: UUID(), intervalHours: interval, lastRefreshAt: refreshed, lastAttemptAt: attempted,
            hasOwnMarker: marker, address: address, replacesActivePlaylist: replaces
        )
    }

    @Test func automaticPassPlansTheDueProviderAndTheDueExternals() {
        let due = external()
        let fresh = external(refreshed: ago(1))
        let plan = EPGRefreshPlanner.plan(
            EPGRefreshFacts(provider: provider(), externals: [fresh, due]), mode: .automatic(network: .unmetered), now: now
        )
        #expect(plan == [.provider(playlist: playlist), .external(entryID: due.entryID)])
    }

    @Test(arguments: [NetworkState.offline, .metered, .constrained])
    func automaticPassNeedsUnmeteredNetwork(_ network: NetworkState) {
        let facts = EPGRefreshFacts(provider: provider(), externals: [external()])
        #expect(EPGRefreshPlanner.plan(facts, mode: .automatic(network: network), now: now).isEmpty)
        #expect(EPGRefreshPlanner.plan(facts, mode: .manual, now: now).count == 2, "der Handstart fragt das Netz nicht")
    }

    @Test func manualOnlyIsNeverAutomatic() {
        let manual = external(interval: 0)
        let facts = EPGRefreshFacts(provider: provider(interval: 0), externals: [manual])
        #expect(EPGRefreshPlanner.plan(facts, mode: .automatic(network: .unmetered), now: now).isEmpty)
    }

    @Test func manualOnlyStillSyncsByHand() {
        let manual = external(interval: 0, refreshed: ago(1), attempted: ago(0.1))
        let facts = EPGRefreshFacts(provider: provider(interval: 0), externals: [manual])
        let plan = EPGRefreshPlanner.plan(facts, mode: .manual, now: now)
        #expect(plan == [.provider(playlist: playlist), .external(entryID: manual.entryID)])
    }

    @Test func aTableWithNothingToWriteIsNotPlannedAutomatically() {
        let facts = EPGRefreshFacts(provider: provider(write: .nothing), externals: [])
        #expect(EPGRefreshPlanner.plan(facts, mode: .automatic(network: .unmetered), now: now).isEmpty)
        #expect(EPGRefreshPlanner.plan(facts, mode: .manual, now: now) == [.provider(playlist: playlist)],
                "der Handstart endet später als „nichts zu schreiben“")
    }

    @Test func aSourceWithoutLocalAddressIsNotPlannedAutomatically() {
        let missing = external(address: .missing)
        let facts = EPGRefreshFacts(provider: nil, externals: [missing])
        #expect(EPGRefreshPlanner.plan(facts, mode: .automatic(network: .unmetered), now: now).isEmpty)
        #expect(EPGRefreshPlanner.plan(facts, mode: .manual, now: now) == [.external(entryID: missing.entryID)])
    }

    @Test func anUnreadableKeychainIsNotPlannedAutomaticallyEither() {
        let unreadable = external(address: .unreadable)
        let facts = EPGRefreshFacts(provider: nil, externals: [unreadable])
        #expect(EPGRefreshPlanner.plan(facts, mode: .automatic(network: .unmetered), now: now).isEmpty)
    }

    @Test func c11TheReplacementComesBeforeTheProvider() {
        let other = external()
        let replacement = external(replaces: true)
        let loaded = external(marker: true, replaces: true)
        let plan = EPGRefreshPlanner.plan(
            EPGRefreshFacts(provider: provider(), externals: [other, loaded, replacement]),
            mode: .automatic(network: .unmetered), now: now
        )
        #expect(plan == [
            .external(entryID: replacement.entryID), .provider(playlist: playlist),
            .external(entryID: other.entryID), .external(entryID: loaded.entryID)
        ])
    }

    @Test func externalSourcesArePlannedWithoutAnActiveProvider() {
        let due = external()
        let plan = EPGRefreshPlanner.plan(
            EPGRefreshFacts(provider: nil, externals: [due]), mode: .automatic(network: .unmetered), now: now
        )
        #expect(plan == [.external(entryID: due.entryID)])
    }

    // MARK: - Lage lesen (K-08, K-10, C24)

    @Test func ineffectiveSourcesAreNeverPlanned() async throws {
        let world = try CoordinatorWorld()
        var ids: [UUID] = []
        for index in 0..<5 { ids.append(try await world.addExternal(name: "Q\(index)")) }
        // Eine ausschalten, dann eine sechste anlegen (geht, weil nur fünf eingeschaltet zählen), dann eine löschen.
        try await world.device.repository.setEnabled(entryID: ids[1], enabled: false)
        let sixth = try await world.addExternal(name: "Q5")
        try await world.device.repository.delete(entryID: ids[3])

        let facts = try await world.coordinator().readFacts(activePlaylist: nil, tolerant: true)

        let planned = facts.externals.map(\.entryID)
        #expect(!planned.contains(ids[1]), "ausgeschaltet")
        #expect(!planned.contains(ids[3]), "gelöscht")
        #expect(planned.contains(sixth), "die gelöschte und die ausgeschaltete geben ihre Plätze frei")
        #expect(planned.count == 4)
    }

    @Test func aSixthEnabledSourceBeyondTheLimitIsNotEffective() async throws {
        let world = try CoordinatorWorld()
        for index in 0..<5 { try await world.addExternal(name: "Q\(index)") }
        // Die sechste über Zeilen von einem anderen Gerät: create-Zeile mit hohem Platz.
        let extra = UUID()
        try await world.device.deliver([epgRow(.create, extra, name: "Sechste", version: UUID(), flag: true, index: 99)])
        let facts = try await world.coordinator().readFacts(activePlaylist: nil, tolerant: true)
        #expect(facts.externals.count == 5)
        #expect(!facts.externals.map(\.entryID).contains(extra))
    }

    @Test func externalSourcesAreReadWithoutAnActivePlaylist() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let facts = try await world.coordinator().readFacts(activePlaylist: nil, tolerant: true)
        #expect(facts.provider == nil)
        #expect(facts.externals.map(\.entryID) == [entry])
        #expect(facts.externals.first?.address == .local)
    }

    @Test func anUnreadableKeychainReadsAsUnreadableNotAsMissing() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        world.cache.setEPGAddressStoreForTesting(UnreadableVersionsStore(base: world.device.store))
        let facts = try await world.coordinator().readFacts(activePlaylist: nil, tolerant: true)
        #expect(facts.externals.first { $0.entryID == entry }?.address == .unreadable)
    }
}
