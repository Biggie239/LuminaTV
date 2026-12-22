import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **B-726 PR2: der Episoden-Vergleich verdrahtet in den echten Import — Stempel-Entscheidungen.**
/// Herausgelöst aus `SeriesEpisodeMemoryImportTests` (T-007-Muster, SwiftLint `file_length`/
/// `type_body_length`) — reine Struktur-Aufteilung, keine Verhaltensänderung. Atomarität, die
/// 3-Tage-Grenze der Erinnerung, Räumung und Playlist-Wechsel liegen in
/// `SeriesEpisodeMemoryAtomicityTests`.
///
/// **Bewusst außerhalb dieser Suite:** Regel-7-Massenschutz und der absolute Verschwunden-Deckel
/// sind bereits an `SeriesEpisodeNewcomerComparisonTests` erschöpfend geprüft (reine Funktion,
/// beliebige Größenordnung ohne Store-Kosten). Eine zusätzliche Store-Instanz mit tausenden Zeilen
/// nur für dieselbe Aussage wäre teure Redundanz, keine zusätzliche Absicherung.
@Suite struct SeriesEpisodeMemoryStampingTests {

    /// **Der Kernfall von Produktregel 1**, aber erst NACH der Anlaufzeit (Nutzerentscheid
    /// 2026-09-16: 3 Tage): Eine zweite Episode an einer bereits bekannten, mehrfolgigen Serie hebt die
    /// Serie hervor — sobald die Episoden-Erinnerung der Quelle seit mindestens 3 Tagen geführt
    /// wird.
    @Test func neueEpisodeAnBekannterSerieStempeltNurNachDerAnlaufzeit() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID, [episode("e1", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        let stampNachErstimport = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s1", in: container)
        try backdateEpisodeMemoryTracking(sourceID: sourceID, days: graceDaysElapsed, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )

        let stampDanach = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s1", in: container)
        #expect(stampDanach != nil)
        #expect(stampDanach != stampNachErstimport, "der Neuzugang muss den Stempel wirklich vorziehen")
    }

    /// Dieselbe neue Episode, aber die Anlaufzeit läuft noch — kein Stempel an der bekannten
    /// Serie. Eine wirklich neue Serie ist davon unberührt (zweiter Teil des Tests).
    @Test func neueEpisodeAnBekannterSerieStempeltNichtWaehrendDerAnlaufzeit() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID, [episode("e1", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )
        let stampNachErstimport = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s1", in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins"),
             episode("n1", key: "s2", title: "Serie Zwei")],
            playlistIdentity: Self.playlist
        )

        let stampS1 = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s1", in: container)
        #expect(stampS1 == stampNachErstimport, "die bekannte Serie bekommt während der Anlaufzeit keinen neuen Stempel")
        let stampS2 = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s2", in: container)
        #expect(stampS2 != nil, "eine wirklich neue Serie stempelt weiterhin sofort — sie braucht keine Episoden-Erinnerung")
    }

    /// Eine unveränderte bekannte Episode bekommt nie einen Stempel — auch nicht nach der
    /// Anlaufzeit.
    @Test func unveraenderteBekannteEpisodeStempeltNieAuchNichtNachDerAnlaufzeit() async throws {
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
        try backdateEpisodeMemoryTracking(sourceID: sourceID, days: graceDaysElapsed, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s1", title: "Serie Eins")],
            playlistIdentity: Self.playlist
        )

        let stampDanach = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s1", in: container)
        #expect(stampDanach == stampNachErstimport)
    }

    /// **Regel 6:** Eine bekannte Episode, die die Serie wechselt, ist kein Neuzugang für die neue
    /// Serie — auch nach der Anlaufzeit nicht.
    @Test func bekannteEpisodeDieDieSerieWechseltStempeltDieNeueSerieNicht() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s1", title: "Serie Eins"), episode("e2", key: "s2", title: "Serie Zwei")],
            playlistIdentity: Self.playlist
        )
        let stampS2NachErstimport = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s2", in: container)
        try backdateEpisodeMemoryTracking(sourceID: sourceID, days: graceDaysElapsed, in: container)

        // `e1` wechselt von `s1` zu `s2` — `s2` bekommt dafür keinen frischen Stempel, weil `e1`
        // dem Vergleich als BEKANNT gilt (nur mit anderer Zuordnung).
        try await repo.replaceChannels(
            sourceID: sourceID,
            [episode("e1", key: "s2", title: "Serie Zwei"), episode("e2", key: "s2", title: "Serie Zwei")],
            playlistIdentity: Self.playlist
        )

        let stampS2Danach = try seriesFirstSeenAt(sourceID: sourceID, seriesKey: "s2", in: container)
        #expect(stampS2Danach == stampS2NachErstimport)
    }

    /// Episoden ohne `normalizedStreamKey` fehlt die stabile Identität (Produktregel 4) — sie
    /// zählen nicht zur Bekannt-Menge, lösen keinen Stempel aus und erzeugen keine Erinnerung.
    @Test func episodeOhneIdentitaetWirdNieGestempeltUndErzeugtKeineErinnerung() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let ohneIdentitaet = CachedChannelDTO(
            streamID: "ohne-id", name: "Serie Eins S01E01", groupTitle: Self.gruppe, kind: .series,
            seriesKey: "s1", seriesDisplayTitle: "Serie Eins"
        )
        try await repo.replaceChannels(sourceID: sourceID, [ohneIdentitaet], playlistIdentity: Self.playlist)
        try backdateEpisodeMemoryTracking(sourceID: sourceID, days: graceDaysElapsed, in: container)
        // Nächster Lauf: dieselbe identitätslose Zeile fehlt — dürfte trotzdem keine Erinnerung
        // erzeugt haben.
        try await repo.replaceChannels(sourceID: sourceID, [], playlistIdentity: Self.playlist)

        let rows = try ModelContext(container).fetch(FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        #expect(rows.isEmpty)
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

    /// Knapp über der Produktions-Anlaufzeit — an die Konstante gebunden.
    private var graceDaysElapsed: Int {
        Int(ChannelCacheRepository.episodeMemoryGracePeriod / 86_400) + 1
    }
}
