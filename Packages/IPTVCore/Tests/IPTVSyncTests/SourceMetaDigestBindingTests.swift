import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-939: Fingerabdruck und Anlaufzeit sind an die Katalog-Generation gebunden, die
/// sie belegen — `SourceMetaSelection` wählt die Zeile je Art, und die Zusammenführung hält die
/// Zuordnung zusammen oder setzt den Vergleich aus.
@Suite struct SourceMetaDigestBindingTests {
    private struct Setup {
        let container: ModelContainer
        let cache: ChannelCacheRepository
        let p: UUID
    }

    private func makeSetup() throws -> Setup {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let p = UUID()
        try seedSource(sourceID: p, in: container)
        return Setup(container: container, cache: ChannelCacheRepository.make(modelContainer: container), p: p)
    }

    private func insert(_ rows: [CachedSourceMeta], in s: Setup) throws {
        let context = ModelContext(s.container)
        for row in rows { context.insert(row) }
        try context.save()
    }

    private func metaRowCount(_ s: Setup) throws -> Int {
        let p = s.p
        return try ModelContext(s.container).fetchCount(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == p })
        )
    }

    private func meta(
        _ s: Setup, at seconds: TimeInterval, vod: UUID? = nil, series: UUID? = nil
    ) -> CachedSourceMeta {
        let row = CachedSourceMeta(sourceID: s.p, lastRefreshedAt: Date(timeIntervalSince1970: seconds))
        row.setActiveChannelGeneration(vod, for: .vod)
        row.setActiveChannelGeneration(series, for: .series)
        return row
    }

    private func digestRow(
        _ s: Setup, at seconds: TimeInterval, digest: String?, vod: UUID? = nil, series: UUID? = nil
    ) -> CachedSourceMeta {
        let row = meta(s, at: seconds, vod: vod, series: series)
        row.playlistIdentityDigest = digest
        return row
    }

    /// Ältere Zeile: Seriengeneration A mit Fingerabdruck „A". Jüngere markerlose Zeile: Fingerabdruck
    /// „B". Ein Import von „B" darf nicht als vergleichbar mit Generation A gelten — vor und nach der
    /// Zusammenführung. Ebenso die Film- und Serien-Abzeichen.
    ///
    /// Rot-Probe: der alte Stand las den Fingerabdruck der jüngsten Zeile („B") neben der Generation
    /// der älteren und lieferte `.comparable(generation: A)` bzw. ein Ergebnis statt `nil`.
    @Test func theDigestComesFromTheRowOfTheChosenGeneration() async throws {
        let s = try makeSetup()
        let (vodGeneration, seriesGeneration) = (UUID(), UUID())
        try insert([
            digestRow(s, at: 2_000, digest: "B"),
            digestRow(s, at: 1_000, digest: "A", vod: vodGeneration, series: seriesGeneration)
        ], in: s)

        func check() async throws {
            #expect(try await s.cache.episodeMemoryComparability(sourceID: s.p, playlistIdentity: "B") == .playlistChanged)
            #expect(try await s.cache.episodeMemoryComparability(sourceID: s.p, playlistIdentity: "A")
                    == .comparable(generation: seriesGeneration))
            #expect(try await s.cache.seriesFirstSeenStamps(sourceID: s.p, playlistIdentity: "B", limit: 100) == nil)
            #expect(try await s.cache.firstSeenStamps(sourceID: s.p, playlistIdentity: "B", limit: 100) == nil)
            #expect(try await s.cache.firstSeenStamps(sourceID: s.p, playlistIdentity: "A", limit: 100) != nil)
        }
        try await check()
        try await s.cache.markRefreshed(sourceID: s.p)
        #expect(try metaRowCount(s) == 1)
        try await check()
    }

    /// Die Anlaufzeit der Episoden-Erinnerung gehört zur Zeile der Serien-Generation.
    ///
    /// Rot-Probe: der alte Stand las sie von der jüngsten Zeile (`false`).
    @Test func theGracePeriodStampComesFromTheSeriesRow() async throws {
        let s = try makeSetup()
        let older = digestRow(s, at: 1_000, digest: "A", series: UUID())
        older.episodeMemoryTrackedSinceDate = Date(timeIntervalSince1970: 10)
        try insert([digestRow(s, at: 2_000, digest: "A"), older], in: s)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        #expect(try await s.cache.isEpisodeMemoryGracePeriodElapsed(sourceID: s.p, now: now))
        try await s.cache.markRefreshed(sourceID: s.p)
        #expect(try await s.cache.isEpisodeMemoryGracePeriodElapsed(sourceID: s.p, now: now))
    }

    /// Belegen die gewählten Zeilen von Filmen und Serien verschiedene Fingerabdrücke, ist die Zuordnung
    /// nicht belegt: Die Zusammenführung setzt den Fingerabdruck auf „keiner", jeder Vergleich setzt aus
    /// (`.unknown`). Stimmen sie überein, bleibt er.
    ///
    /// Rot-Probe: der alte Stand behielt den Fingerabdruck der jüngsten Zeile („X") und lieferte
    /// `.playlistChanged` statt `.unknown`.
    @Test func conflictingDigestsSuspendEveryComparison() async throws {
        let conflicting = try makeSetup()
        try insert([
            digestRow(conflicting, at: 2_000, digest: "X", vod: UUID()),
            digestRow(conflicting, at: 1_000, digest: "Y", series: UUID())
        ], in: conflicting)
        try await conflicting.cache.markRefreshed(sourceID: conflicting.p)
        #expect(try await conflicting.cache.episodeMemoryComparability(sourceID: conflicting.p, playlistIdentity: "Y") == .unknown)
        #expect(try await conflicting.cache.episodeMemoryComparability(sourceID: conflicting.p, playlistIdentity: "X") == .unknown)

        let agreeing = try makeSetup()
        let series = UUID()
        try insert([
            digestRow(agreeing, at: 2_000, digest: "X", vod: UUID()),
            digestRow(agreeing, at: 1_000, digest: "X", series: series)
        ], in: agreeing)
        try await agreeing.cache.markRefreshed(sourceID: agreeing.p)
        #expect(try await agreeing.cache.episodeMemoryComparability(sourceID: agreeing.p, playlistIdentity: "X")
                == .comparable(generation: series))
    }

    // MARK: - Markerloser Vergleichsbestand

    /// (a) Jüngste Zeile: Fingerabdruck B, KEIN Serien-Marker (der Serienvergleich liest sie als
    /// Rückfallzeile). Ältere Zeile: Film-Marker und Fingerabdruck A. Die gewählten Zeilen widersprechen
    /// sich — nach der Zusammenführung darf A nicht als vergleichbar gelten.
    ///
    /// Rot-Probe (`413ed90eb`): Die Konsensprüfung sah nur die Marker-Zeile, der Überlebende trug A, und
    /// `episodeMemoryComparability` lieferte `.comparable(generation: nil)`.
    @Test func aMarkerlessSeriesHoldingDoesNotInheritTheMovieDigest() async throws {
        let s = try makeSetup()
        try insert([
            digestRow(s, at: 2_000, digest: "B"),
            digestRow(s, at: 1_000, digest: "A", vod: UUID())
        ], in: s)
        #expect(try await s.cache.episodeMemoryComparability(sourceID: s.p, playlistIdentity: "A") == .playlistChanged)

        try await s.cache.markRefreshed(sourceID: s.p)

        #expect(try metaRowCount(s) == 1)
        #expect(try await s.cache.episodeMemoryComparability(sourceID: s.p, playlistIdentity: "A") == .unknown)
        #expect(try await s.cache.episodeMemoryComparability(sourceID: s.p, playlistIdentity: "B") == .unknown)
    }

    /// (b) Umgekehrt: Ältere Zeile mit Serien-Marker und Fingerabdruck A; die jüngste markerlose Zeile
    /// (Rückfallzeile der Filme) trägt B.
    ///
    /// Rot-Probe (`413ed90eb`): Der Überlebende trug A, `.comparable(generation: <Serien>)`.
    @Test func aMarkerlessMovieHoldingDoesNotInheritTheSeriesDigest() async throws {
        let s = try makeSetup()
        try insert([
            digestRow(s, at: 2_000, digest: "B"),
            digestRow(s, at: 1_000, digest: "A", series: UUID())
        ], in: s)

        try await s.cache.markRefreshed(sourceID: s.p)

        #expect(try metaRowCount(s) == 1)
        #expect(try await s.cache.episodeMemoryComparability(sourceID: s.p, playlistIdentity: "A") == .unknown)
        #expect(try await s.cache.firstSeenStamps(sourceID: s.p, playlistIdentity: "B", limit: 100) == nil)
    }

    /// Konflikt → Zusammenführung → erster Import mit bekanntem Fingerabdruck → zweiter Import: Die
    /// fremde Anlaufzeit der jüngsten Zeile wird verworfen, der erste Import setzt sie neu, und sie ist
    /// danach nicht vorzeitig abgelaufen.
    ///
    /// Rot-Probe (`413ed90eb`): Die alte Anlaufzeit (1970) blieb am Überlebenden stehen, der erste Import
    /// setzte sie wegen des vorherigen Fingerabdrucks `nil` nicht zurück: nach dem Import „abgelaufen".
    @Test func aConflictDiscardsTheForeignGracePeriodAndTheFirstImportRestartsIt() async throws {
        let s = try makeSetup()
        let newest = digestRow(s, at: 3_000, digest: nil)
        newest.episodeMemoryTrackedSinceDate = Date(timeIntervalSince1970: 10)
        try insert([
            newest,
            digestRow(s, at: 2_000, digest: "X", vod: UUID()),
            digestRow(s, at: 1_000, digest: "Y", series: UUID())
        ], in: s)

        try await s.cache.markRefreshed(sourceID: s.p)
        #expect(try metaRowCount(s) == 1)
        #expect(try await s.cache.isEpisodeMemoryGracePeriodElapsed(sourceID: s.p, now: Date()) == false)

        try await s.cache.replaceChannels(sourceID: s.p, [], playlistIdentity: "NEW")
        #expect(try await s.cache.isEpisodeMemoryGracePeriodElapsed(sourceID: s.p, now: Date()) == false)
        #expect(try await s.cache.episodeMemoryComparability(sourceID: s.p, playlistIdentity: "NEW")
                == .comparable(generation: try ChannelFetch.activeGeneration(
                    sourceID: s.p, kind: .series, in: ModelContext(s.container))))

        try await s.cache.replaceChannels(sourceID: s.p, [], playlistIdentity: "NEW")
        #expect(try await s.cache.isEpisodeMemoryGracePeriodElapsed(sourceID: s.p, now: Date()) == false,
                "die Anlaufzeit gehört zur aktuellen Playlist")
    }
}
