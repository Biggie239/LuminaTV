import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **B-726 PR2: Playlist-Wechsel und Episoden-Erinnerung.** Herausgelöst aus
/// `SeriesEpisodeMemoryAtomicityTests` (T-007-Muster, SwiftLint `file_length`/`type_body_length`)
/// — reine Struktur-Aufteilung, keine Verhaltensänderung. Atomarität, Erinnerungsfrist und Räumung
/// (Schritt E) liegen weiterhin dort; Stempel-Entscheidungen in `SeriesEpisodeMemoryStampingTests`.
@Suite struct SeriesEpisodeMemoryPlaylistChangeTests {

    /// **Umbenannt:** vormals
    /// `playlistWechselRaeumtDieErinnerungUndStempeltNicht`. Ein Playlist-Wechsel räumt die
    /// Erinnerung NICHT mehr sofort — das Sofort-Räumen lag außerhalb der Transaktion, VOR dem
    /// Umschwenk, und riss bei einem danach scheiternden Import ein Loch zwischen sichtbarem
    /// (altem) Katalog und schon gelöschter Erinnerung. Alte Zeilen bleiben stattdessen liegen und
    /// laufen über die normale Erinnerungs-Räumung aus (Begründung an
    /// `ChannelCacheRepository.pruneExpiredSeriesEpisodeMemory`). Der Wechsel-Import selbst
    /// stempelt weiterhin nicht — das prüft
    /// `nachPlaylistWechselStempeltEinNeuzugangErstNachErneutAbgelaufenerAnlaufzeit`.
    @Test func playlistWechselLaesstAlteErinnerungStehenBisZurNormalenRaeumung() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        try backdateEpisodeMemoryTracking(sourceID: sourceID, days: 60, in: container)
        try await repo.replaceChannels(
            sourceID: sourceID, [episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        let vorWechsel = try ModelContext(container).fetchCount(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(vorWechsel == 1)

        // Neue Playlist — anderer Fingerabdruck. Die alte Erinnerungszeile bleibt unmittelbar
        // danach unverändert stehen, statt sofort geräumt zu werden.
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: "abdruck-neu"
        )
        let direktNachWechsel = try ModelContext(container).fetchCount(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(direktNachWechsel == 1, "die Erinnerung der alten Playlist bleibt zunächst stehen")

        // Erst wenn die Zeile ihre 3 Tage überschritten hat, räumt der nächste Import sie —
        // dieselbe Räumung wie bei jeder anderen abgelaufenen Zeile (Schritt E).
        try backdateEpisodeMemoryLastSeen(sourceID: sourceID, episodeIdentity: "key-e1", days: graceDaysElapsed, in: container)
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: "abdruck-neu"
        )
        let nachRaeumung = try ModelContext(container).fetchCount(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(nachRaeumung == 0, "läuft über die normale Erinnerungs-Räumung aus, nicht sofort")
    }

    /// Ein Import mit neuem Fingerabdruck, der NACH der Vorpflege
    /// (Phase ①, `pruneExpiredSeriesEpisodeMemory`) abbricht, darf weder die Erinnerung noch die
    /// Anlaufzeit verändern — beide Mutationen des Playlist-Wechsels liegen seit diesem Fix in
    /// Phase ③ (`applyCatalogSwapMetaUpdate`, `episodeMemoryWrite`) und damit im selben `save()`
    /// wie der Umschwenk, den `swapForTest` hier zum Scheitern bringt.
    @Test func abgebrochenerPlaylistWechselLaesstErinnerungUndAnlaufzeitUnveraendert() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        try backdateEpisodeMemoryTracking(sourceID: sourceID, days: 60, in: container)
        try await repo.replaceChannels(
            sourceID: sourceID, [episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        let erinnerungVorher = try ModelContext(container).fetchCount(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(erinnerungVorher == 1)
        let trackedVorher = try trackedSince(sourceID: sourceID, in: container)

        // Phase ① läuft unabhängig vom Erfolg des nachfolgenden Umschwenks — sie enthält seit
        // diesem Fix nur noch die Ablauf-Räumung, kein Playlist-spezifisches Verhalten mehr.
        try await repo.pruneExpiredSeriesEpisodeMemory(sourceID: sourceID, now: .now)

        // Der Umschwenk selbst bricht danach ab (swapForTest-Seam) — simuliert einen echten
        // Playlist-Wechsel-Import, der in Phase ③ scheitert.
        struct Abbruch: Error {}
        await #expect(throws: Abbruch.self) {
            try await repo.swapForTest(
                sourceID: sourceID, scopedKind: .series,
                metaUpdate: { meta in
                    meta.playlistIdentityDigest = "abdruck-neu"
                    meta.episodeMemoryTrackedSinceDate = .now
                },
                episodeMemoryWrite: { _ in throw Abbruch() },
                write: { _, _ in }
            )
        }

        let erinnerungDanach = try ModelContext(container).fetchCount(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(erinnerungDanach == 1, "Erinnerung bleibt unverändert")
        let trackedDanach = try trackedSince(sourceID: sourceID, in: container)
        #expect(trackedDanach == trackedVorher, "Anlaufzeit bleibt unverändert")
    }

    /// Ohne den Fix überlebt `episodeMemoryTrackedSinceDate` einen
    /// Playlist-Wechsel — die Anlaufzeit der ALTEN Playlist gilt dann sofort weiter, während die
    /// Erinnerung der NEUEN gerade erst bei null anfängt. Ein Neuzugang an einer bekannten Serie
    /// stempelte dann fälschlich SOFORT nach dem Wechsel (Produktregel 4). Mit dem Fix beginnt die
    /// Anlaufzeit für die neue Playlist von vorn, und der erste Neuzugang danach stempelt noch
    /// NICHT.
    @Test func nachPlaylistWechselStempeltEinNeuzugangErstNachErneutAbgelaufenerAnlaufzeit() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // Alte Playlist: Anlaufzeit längst abgelaufen.
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        try backdateEpisodeMemoryTracking(sourceID: sourceID, days: 60, in: container)
        try await repo.replaceChannels(
            sourceID: sourceID, [episode("e1", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        let trackedVorWechsel = try trackedSince(sourceID: sourceID, in: container)

        // Playlist-Wechsel — derselbe Serien-/Episoden-Zuschnitt, aber ein neuer Fingerabdruck.
        // Dieser Übergangs-Import stempelt noch nichts (Regel 5), setzt aber die Anlaufzeit neu.
        try await repo.replaceChannels(
            sourceID: sourceID, [episode("e1", key: "s1", title: "Serie Eins")],
            playlistIdentity: "abdruck-neu"
        )
        let trackedNachWechsel = try trackedSince(sourceID: sourceID, in: container)
        #expect(
            trackedNachWechsel != nil && trackedNachWechsel != trackedVorWechsel,
            "die Anlaufzeit startet mit dem Wechsel-Import neu, statt weiter auf dem 60 Tage alten Wert zu stehen"
        )

        // Direkt danach: e2 „taucht" unter der neuen Playlist zum ersten Mal auf — ein echter
        // Neuzugang, aber die Anlaufzeit der neuen Playlist hat gerade erst begonnen.
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: "abdruck-neu"
        )

        let stamp = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s1", in: container)
        #expect(
            stamp == nil,
            "ohne Fix hätte die überlebende Anlaufzeit hier sofort gestempelt — Produktregel 4"
        )
    }

    // MARK: - Hilfen (bewusst eigene Kopien: `private` bindet in Swift an die DATEI, nicht an den Typ)

    private static let gruppe = "Serien Top"
    private static let playlist = "abdruck-episoden"

    private func episode(_ streamID: String, key: String, title: String) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: streamID, name: "\(title) \(streamID)", logoURL: "http://logo/\(streamID).png",
            groupTitle: Self.gruppe, kind: .series, normalizedStreamKey: "key-\(streamID)",
            seriesKey: key, seriesDisplayTitle: title
        )
    }

    private func seriesFirstSeenAt(sourceID: UUID, seriesKey: String, in container: ModelContainer) throws -> Date? {
        let rows = try ModelContext(container).fetch(FetchDescriptor<CachedSeries>(
            predicate: #Predicate<CachedSeries> { $0.sourceID == sourceID && $0.seriesKey == seriesKey }
        ))
        return rows.first?.firstSeenAt
    }

    private func backdateEpisodeMemoryTracking(sourceID: UUID, days: Int, in container: ModelContainer) throws {
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        guard let meta = try context.fetch(descriptor).first else {
            Issue.record("keine CachedSourceMeta-Zeile — Erstimport lief nicht durch")
            return
        }
        meta.episodeMemoryTrackedSinceDate = Date.now.addingTimeInterval(-Double(days) * 86_400)
        try context.save()
    }

    private func trackedSince(sourceID: UUID, in container: ModelContainer) throws -> Date? {
        let descriptor = FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        return try ModelContext(container).fetch(descriptor).first?.episodeMemoryTrackedSinceDate
    }

    private func backdateEpisodeMemoryLastSeen(
        sourceID: UUID, episodeIdentity: String, days: Int, in container: ModelContainer
    ) throws {
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.episodeIdentity == episodeIdentity }
        )
        guard let row = try context.fetch(descriptor).first else {
            Issue.record("keine Erinnerungszeile für \(episodeIdentity)")
            return
        }
        row.lastSeenAt = Date.now.addingTimeInterval(-Double(days) * 86_400)
        try context.save()
    }

    private var graceDaysElapsed: Int {
        Int(ChannelCacheRepository.episodeMemoryGracePeriod / 86_400) + 1
    }
}
