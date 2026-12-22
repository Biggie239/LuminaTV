import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **B-726 PR2: der Episoden-Vergleich verdrahtet in den echten Import — Atomarität, Erinnerungs-
/// Grenze und Räumung.** Herausgelöst aus `SeriesEpisodeMemoryImportTests` (T-007-Muster,
/// SwiftLint `file_length`/`type_body_length`) — reine Struktur-Aufteilung, keine
/// Verhaltensänderung. Playlist-Wechsel-Tests liegen (dieselbe
/// Begründung) in `SeriesEpisodeMemoryPlaylistChangeTests`; Stempel-Entscheidungen in
/// `SeriesEpisodeMemoryStampingTests`.
@Suite struct SeriesEpisodeMemoryAtomicityTests {

    // MARK: - Atomarität

    /// **Der heikelste Punkt des Umbaus:** Scheitert der Umschwenk in Phase ③ (hier: die
    /// Episoden-Erinnerungsschreibung selbst wirft), bleibt die bereits bestehende Erinnerung
    /// unverändert — und der nächste ERFOLGREICHE Lauf darf eine zwischenzeitlich wieder
    /// aufgetauchte Episode deshalb nicht fälschlich als Neuzugang behandeln.
    @Test
    func gescheiterterUmschwenkLaesstDieErinnerungUnveraendertUndDerNaechsteLaufStempeltWiederaufgetauchtesNichtFalsch() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // Serie mit zwei Episoden, damit sie beim Verschwinden EINER Episode im Verzeichnis
        // stehen bleibt (nur so ist der Episoden-Vergleich von der Serien-Verzeichnis-Frage
        // trennbar — verschwindet die letzte Episode, verschwindet zwangsläufig auch die Serie).
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        let stampNachErstimport = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s1", in: container)
        try backdateEpisodeMemoryTracking(sourceID: sourceID, days: graceDaysElapsed, in: container)

        // `e1` verschwindet — wird gemerkt.
        try await repo.replaceChannels(
            sourceID: sourceID, [episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        let nachVerschwinden = try ModelContext(container).fetch(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(nachVerschwinden.map(\.episodeIdentity) == ["key-e1"])

        // Ein Umschwenk, der in Phase ③ scheitert (hier: absichtlich in der
        // Episoden-Erinnerungsschreibung), darf weder eine neue Zeile hinterlassen noch die
        // bestehende verändern.
        struct Abbruch: Error {}
        await #expect(throws: Abbruch.self) {
            // Als benannte Argumente statt Trailing-Closure-Kette (SwiftLint
            // `multiple_closures_with_trailing_closure`): zwei Closures derselben Aufrufstelle.
            try await repo.swapForTest(
                sourceID: sourceID, scopedKind: .series,
                episodeMemoryWrite: { context in
                    context.insert(CachedSeriesEpisodeMemory(
                        sourceID: sourceID, episodeIdentity: "sollte-nicht-bleiben", seriesKey: "s1",
                        lastSeenAt: .now
                    ))
                    throw Abbruch()
                },
                write: { _, _ in }
            )
        }
        let nachFehlschlag = try ModelContext(container).fetch(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(nachFehlschlag.map(\.episodeIdentity) == ["key-e1"], "weder verändert noch verloren")

        // `e1` taucht wieder auf — die Erinnerung aus dem erfolgreichen Lauf davor ist noch da,
        // also KEIN Neuzugang.
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        let stampDanach = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s1", in: container)
        #expect(stampDanach == stampNachErstimport)
    }

    /// Bricht Phase ② ab (hier über die kooperative Kanzellierung), darf keine Erinnerungszeile
    /// entstehen — der Katalog-Umschwenk selbst ist an anderer Stelle bereits abgesichert
    /// (`CatalogGenerationSwapTests`); hier zählt nur die neue Tabelle.
    @Test func abbruchInPhaseZweiErzeugtKeineErinnerungszeile() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )

        struct Abbruch: Error {}
        await #expect(throws: Abbruch.self) {
            try await repo.swapForTest(sourceID: sourceID, scopedKind: .series) { staging, context in
                context.insert(CachedChannel(
                    streamID: "halb", name: "Halbe Episode", groupTitle: Self.gruppe, kind: .series,
                    sourceID: sourceID, generation: staging
                ))
                try context.save()
                throw Abbruch()
            }
        }

        let rows = try ModelContext(container).fetch(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(rows.isEmpty)
    }

    // MARK: - 3-Tage-Grenze der Erinnerung selbst

    /// Wiederauftauchen INNERHALB der Erinnerungsfrist: kein Stempel, weil die Episode als
    /// bekannt gilt.
    @Test func wiederauftauchenInnerhalbDerErinnerungsfristIstKeinNeuzugang() async throws {
        try await assertWiederauftauchen(nachTagen: withinRetentionDays, erwartetNeuzugang: false)
    }

    /// Wiederauftauchen NACH Ablauf der Erinnerungsfrist (Schritt E hat die Zeile vorher
    /// geräumt): die Episode gilt als unbekannt — ein echter Neuzugang.
    @Test func wiederauftauchenNachAblaufDerErinnerungsfristIstEinNeuzugang() async throws {
        try await assertWiederauftauchen(nachTagen: graceDaysElapsed, erwartetNeuzugang: true)
    }

    private func assertWiederauftauchen(nachTagen tage: Int, erwartetNeuzugang: Bool) async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        let stampNachErstimport = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s1", in: container)
        // Die Anlaufzeit der QUELLE ist hier bewusst schon lange abgelaufen — geprüft wird nur die
        // 3-Tage-Grenze der ERINNERUNG selbst, nicht die Anlaufzeit.
        try backdateEpisodeMemoryTracking(sourceID: sourceID, days: 60, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID, [episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        // Die Erinnerungszeile so zurückdatieren, dass sie am Prüftag entweder noch gilt oder
        // schon abgelaufen ist.
        try backdateEpisodeMemoryLastSeen(sourceID: sourceID, episodeIdentity: "key-e1", days: tage, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )

        let stampDanach = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s1", in: container)
        if erwartetNeuzugang {
            #expect(stampDanach != stampNachErstimport)
        } else {
            #expect(stampDanach == stampNachErstimport)
        }
    }

    // MARK: - Räumung (Schritt E)

    /// Abgelaufene Zeilen verschwinden, jüngere und die einer anderen Quelle bleiben.
    @Test func raeumungEntferntNurAbgelaufeneZeilenDerselbenQuelle() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        let andereQuelle = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try seedSource(sourceID: andereQuelle, in: container)

        let context = ModelContext(container)
        context.insert(CachedSeriesEpisodeMemory(
            sourceID: sourceID, episodeIdentity: "alt", seriesKey: "s1",
            lastSeenAt: Date.now.addingTimeInterval(-Double(graceDaysElapsed) * 86_400)
        ))
        context.insert(CachedSeriesEpisodeMemory(
            sourceID: sourceID, episodeIdentity: "jung", seriesKey: "s1",
            lastSeenAt: Date.now.addingTimeInterval(-Double(withinRetentionDays) * 86_400)
        ))
        context.insert(CachedSeriesEpisodeMemory(
            sourceID: andereQuelle, episodeIdentity: "fremd-alt", seriesKey: "s2",
            lastSeenAt: Date.now.addingTimeInterval(-Double(graceDaysElapsed) * 86_400)
        ))
        try context.save()

        // Irgendein Import derselben Quelle löst die Räumung aus (Phase ①, vor dem Staging).
        try await repo.replaceChannels(sourceID: sourceID, [], playlistIdentity: Self.playlist)

        let after = ModelContext(container)
        let eigene = try after.fetch(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(eigene.map(\.episodeIdentity) == ["jung"])
        let fremde = try after.fetch(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == andereQuelle }
        ))
        #expect(fremde.map(\.episodeIdentity) == ["fremd-alt"], "eine fremde Quelle räumt nicht mit")
    }

    // MARK: - Hilfen (bewusst eigene Kopien: `private` bindet in Swift an die DATEI, nicht an den Typ)
    //
    // Playlist-Wechsel-Tests liegen seit diesem Fix in `SeriesEpisodeMemoryPlaylistChangeTests`
    // (T-007-Muster, SwiftLint `file_length`/`type_body_length`) — mit eigener Kopie dieser Hilfen.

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

    private var withinRetentionDays: Int {
        max(1, Int(ChannelCacheRepository.episodeMemoryRetention / 86_400) - 1)
    }
}
