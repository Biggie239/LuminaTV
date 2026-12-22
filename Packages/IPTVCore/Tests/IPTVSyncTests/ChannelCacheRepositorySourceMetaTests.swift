import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// B-409: der Kanal-Cache ist geräte-lokal, `Source.lastRefreshedAt`
/// aber CloudKit-synced — die „Zuletzt aktualisiert"-Anzeige muss deshalb die LOKALE Cache-
/// Frische zeigen, nicht den zuletzt SYNCED Wert irgendeines Geräts. Diese Tests decken den neuen,
/// rein lokalen Zeitstempel-Speicher (`CachedSourceMeta`) ab.
@Suite struct ChannelCacheRepositorySourceMetaTests {
    @Test func lastRefreshedReturnsNilForUnknownSource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)

        #expect(try await repo.lastRefreshed(sourceID: UUID()) == nil)
    }

    @Test func markRefreshedThenLastRefreshedRoundtrips() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let date = Date(timeIntervalSince1970: 1_700_000_000)

        try await repo.markRefreshed(sourceID: sourceID, at: date)

        #expect(try await repo.lastRefreshed(sourceID: sourceID) == date)
    }

    /// Ein zweiter `markRefreshed`-Aufruf für dieselbe Quelle darf keine zweite Zeile anlegen —
    /// er überschreibt den bestehenden Stempel (Update statt Duplikat).
    @Test func markRefreshedTwiceUpdatesRatherThanDuplicates() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        let second = Date(timeIntervalSince1970: 1_700_000_500)

        try await repo.markRefreshed(sourceID: sourceID, at: first)
        try await repo.markRefreshed(sourceID: sourceID, at: second)

        #expect(try await repo.lastRefreshed(sourceID: sourceID) == second)
    }

    /// Zwei Quellen tragen unabhängige Zeitstempel.
    @Test func markRefreshedLeavesOtherSourcesUntouched() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)
        let dateA = Date(timeIntervalSince1970: 1_700_000_000)
        let dateB = Date(timeIntervalSince1970: 1_800_000_000)

        try await repo.markRefreshed(sourceID: sourceA, at: dateA)
        try await repo.markRefreshed(sourceID: sourceB, at: dateB)

        #expect(try await repo.lastRefreshed(sourceID: sourceA) == dateA)
        #expect(try await repo.lastRefreshed(sourceID: sourceB) == dateB)
    }

    /// `removeAll(sourceID:)` (Quellen-Löschung) muss auch den lokalen Meta-Eintrag mitreißen —
    /// sonst würde ein späterer neuer Import mit derselben (wiederverwendeten) UUID fälschlich
    /// einen alten Zeitstempel erben.
    @Test func removeAllClearsSourceMetaForSourceOnly() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceA = UUID()
        try seedSource(sourceID: sourceA, in: container)
        let sourceB = UUID()
        try seedSource(sourceID: sourceB, in: container)

        try await repo.markRefreshed(sourceID: sourceA, at: Date())
        try await repo.markRefreshed(sourceID: sourceB, at: Date())

        try await repo.removeAll(sourceID: sourceA)

        #expect(try await repo.lastRefreshed(sourceID: sourceA) == nil)
        #expect(try await repo.lastRefreshed(sourceID: sourceB) != nil)
    }
}
