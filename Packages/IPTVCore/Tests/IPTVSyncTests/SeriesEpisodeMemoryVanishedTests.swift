import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **B-726 PR2: `vanished` darf nie aus der VERSCHMOLZENEN Bekannt-Menge
/// gebildet werden.** Keiner der ursprünglichen 24 Tests deckte das ab: Die alte Fassung von
/// `knownSeriesEpisodeIdentities` lieferte `sichtbarer Katalog ∪ Erinnerung` als EIN Wörterbuch,
/// und `vanished = known.keys - imported.keys` zählte damit auch bereits erinnerte Episoden erneut
/// — eine dauerhaft verschwundene Episode bekäme bei JEDEM weiteren Import eine neue
/// Erinnerungszeile mit frischem `lastSeenAt`. Zwei Folgen: unbegrenztes Wachstum der Tabelle, und
/// die Erinnerungsfrist aus Produktregel 3 liefe nie ab. Begründung und Fix ausführlich an
/// `SeriesEpisodeNewcomerComparison`/`ChannelCacheRepository+SeriesEpisodeMemory
/// .knownSeriesEpisodeIdentities`.
@Suite struct SeriesEpisodeMemoryVanishedTests {

    /// **Der Kernbeweis:** Eine Episode verschwindet und bleibt über mehrere aufeinanderfolgende
    /// Importe verschwunden. Es darf zu jedem Zeitpunkt nur EINE Erinnerungszeile für sie geben,
    /// und ihr `lastSeenAt` bleibt der Zeitpunkt des ERSTEN Verschwindens — nicht der des
    /// jüngsten Imports, der sie weiterhin nicht sieht.
    @Test func verschwundeneEpisodeBleibtNurEineZeileUeberMehrereImporteHinweg() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // Baseline: e1 und e2 sichtbar, beide an s1.
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )

        // e1 verschwindet — erste Erinnerungszeile entsteht.
        try await repo.replaceChannels(
            sourceID: sourceID, [episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        let nachErstemVerschwinden = try memoryRows(sourceID: sourceID, in: container)
        #expect(nachErstemVerschwinden.map(\.episodeIdentity) == ["key-e1"])

        // Auf einen unterscheidbaren Zeitpunkt zurückdatieren — der Beleg, dass ein SPÄTERER
        // Import diesen Wert NICHT auf "jetzt" vorzieht.
        try backdateEpisodeMemoryLastSeen(sourceID: sourceID, episodeIdentity: "key-e1", days: withinRetentionDays, in: container)
        let ersterVerschwindenZeitpunkt = try memoryRows(sourceID: sourceID, in: container)
            .first { $0.episodeIdentity == "key-e1" }?.lastSeenAt

        // Zwei weitere Importe, in denen e1 WEITERHIN fehlt — der Fehler hätte hier je eine neue
        // Zeile mit frischem `lastSeenAt` erzeugt.
        try await repo.replaceChannels(
            sourceID: sourceID, [episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        try await repo.replaceChannels(
            sourceID: sourceID, [episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )

        let danach = try memoryRows(sourceID: sourceID, in: container)
        #expect(danach.map(\.episodeIdentity) == ["key-e1"], "genau eine Zeile, kein Wachstum je Import")
        #expect(
            danach.first?.lastSeenAt == ersterVerschwindenZeitpunkt,
            "lastSeenAt bleibt der Zeitpunkt des ERSTEN Verschwindens, kein Import aktualisiert ihn"
        )
    }

    /// **Der Test, der beweist, dass 3 Tage wirklich 3 Tage sind.** Ohne den Fix hätte jeder der
    /// drei „weiterhin abwesend"-Importe die Erinnerung erneuert (oder eine weitere Zeile
    /// hinterlassen) — die Ablaufprüfung hätte dann nie eine Zeile getroffen, die tatsächlich älter
    /// als 3 Tage ist, und die Episode hätte beim Wiederauftauchen nie wieder als neu gegolten.
    @Test func wiederauftauchenNachAblaufDerErinnerungsfristIstEinNeuzugang() async throws {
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
        try backdateEpisodeMemoryTracking(sourceID: sourceID, days: 60, in: container)

        // Drei aufeinanderfolgende Importe, in denen e1 abwesend bleibt.
        for _ in 0..<3 {
            try await repo.replaceChannels(
                sourceID: sourceID, [episode("e2", key: "s1", title: "Serie Eins")],
                playlistIdentity: Self.playlist
            )
        }
        let vorAblauf = try memoryRows(sourceID: sourceID, in: container)
        #expect(vorAblauf.map(\.episodeIdentity) == ["key-e1"], "auch nach drei Zyklen genau eine Zeile")

        // Erst jetzt auf über 3 Tage zurückdatieren — die Räumung des NÄCHSTEN Imports greift.
        try backdateEpisodeMemoryLastSeen(sourceID: sourceID, episodeIdentity: "key-e1", days: graceDaysElapsed, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )

        let stampDanach = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s1", in: container)
        #expect(stampDanach != stampNachErstimport, "nach Ablauf der Erinnerungsfrist zählt die Rückkehr als Neuzugang")
    }

    /// **Der zweite Teil des Fehlers:** Eine große, aber unbeteiligte Erinnerungsmenge darf Regel 7
    /// nicht auslösen, solange der SICHTBARE Bestand stabil bleibt. Vorher maßen die Schwellen an
    /// der Vereinigung — 1.000 Erinnerungszeilen plus eine einzelne sichtbare Episode hätten den
    /// Vergleich bereits über die Mindest-Bekannt-Menge gehoben und die winzige Überlebensrate
    /// (1 von 1.001) hätte einen Masseneinbruch vorgetäuscht, der nie stattgefunden hat.
    @Test func eineGrosseErinnerungsmengeLoestRegel7NichtAusWennDerSichtbareBestandStabilBleibt() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // 1.000 unbeteiligte Erinnerungszeilen — mit dem sichtbaren Bestand dieser Quelle gibt es
        // keine Überschneidung, sie simulieren nur eine über Monate gewachsene Erinnerung.
        let context = ModelContext(container)
        for i in 0..<1_000 {
            context.insert(CachedSeriesEpisodeMemory(
                sourceID: sourceID, episodeIdentity: "erinnert-\(i)", seriesKey: "laengst-verschwunden",
                lastSeenAt: .now
            ))
        }
        try context.save()

        try await repo.replaceChannels(
            sourceID: sourceID, [episode("e1", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        let stampNachErstimport = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s1", in: container)
        try backdateEpisodeMemoryTracking(sourceID: sourceID, days: graceDaysElapsed, in: container)

        // Sichtbarer Bestand bleibt winzig UND stabil (e1 bleibt, e2 kommt neu dazu) — nur die
        // Erinnerung ist groß.
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )

        let stampDanach = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s1", in: container)
        #expect(
            stampDanach != stampNachErstimport,
            "der Vergleich darf wegen der großen Erinnerung nicht aussetzen — der Neuzugang muss stempeln"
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

    private func memoryRows(sourceID: UUID, in container: ModelContainer) throws -> [CachedSeriesEpisodeMemory] {
        try ModelContext(container).fetch(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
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

    /// Knapp über der Produktions-Erinnerungsfrist — an die Konstante gebunden.
    private var graceDaysElapsed: Int {
        Int(ChannelCacheRepository.episodeMemoryGracePeriod / 86_400) + 1
    }

    /// Sicher innerhalb der Erinnerungsfrist.
    private var withinRetentionDays: Int {
        max(1, Int(ChannelCacheRepository.episodeMemoryRetention / 86_400) - 1)
    }
}
