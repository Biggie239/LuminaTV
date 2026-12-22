import Foundation
import Testing
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-7c-2b (Plan §30.r.5.1 „Startseite“, §30.r.11 VH1 bis VH3, GH3): die Faltung der Favoriten-Reihe mit **übernommenen
/// Gruppenlesungen**, als reine Wertrechnung ohne Fenster. Die Lesungen sind erfundene Werte (`TitleFavoriteGroupReading`); der
/// Nachschlag der Vertreter-Karten ist ein gezählter Nachbau. Jede Aussage hängt an Zählern und Werten, nie an Fristen.
@MainActor
@Suite struct HomeFavoriteGoneFoldHostedTests {
    private struct Failure: Error {}

    private let source = UUID()
    private let generation = UUID()
    private var mode: TitleListMode { TitleListMode(isGrouping: true, gate: TitleGroupingReadGate.snapshot) }
    private var vod: HomeFavoriteTitles.Group { HomeFavoriteTitles.Group(sourceID: source, kind: .vod) }
    private var seriesGroup: HomeFavoriteTitles.Group { HomeFavoriteTitles.Group(sourceID: source, kind: .series) }

    // MARK: Bausteine

    private func channel(_ id: String, kind: ChannelKind = .vod, title: String = "t:x", order: Int = 0, group: String? = "G") -> CachedChannel {
        CachedChannel(
            streamID: id, name: "Film \(id)", groupTitle: group, kind: kind, sourceID: source, importOrder: order,
            generation: generation, titleKey: title
        )
    }

    private func candidate(_ channel: CachedChannel, at seconds: Double) -> HomeFavoriteTitles.Candidate {
        HomeFavoriteTitles.Candidate(
            entry: .channel(channel), favoriteID: UUID(), addedAt: Date(timeIntervalSince1970: seconds),
            storedTitleKey: nil, isDirectoryForm: false
        )
    }

    private func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    /// Ein Eintrag der Lesung mit eigener Zeile (Vertreter ist das Mitglied).
    private func own(_ candidate: HomeFavoriteTitles.Candidate, title: String, at seconds: Double) -> TitleFavoriteListing.Entry {
        guard case .channel(let channel) = candidate.entry else { fatalError("nur Kanäle") }
        return TitleFavoriteListing.Entry(
            representative: .stream(channel.streamID),
            identity: TitleListIdentity(sourceID: source, kind: channel.kind, titleKey: title), memberIDs: [candidate.favoriteID],
            sortDate: date(seconds), origins: [.stream: .stream(channel.streamID)], representativeIsMember: true
        )
    }

    /// Ein Eintrag „nur entfernt“: Vertreter ist die erste freie Fassung `streamID`, die Zeile des Sterns gehört nicht zu den Kandidaten.
    private func gone(
        _ streamID: String, title: String, at seconds: Double, kind: ChannelKind = .vod
    ) -> TitleFavoriteListing.Entry {
        TitleFavoriteListing.Entry(
            representative: .stream(streamID), identity: TitleListIdentity(sourceID: source, kind: kind, titleKey: title),
            memberIDs: [UUID()], sortDate: date(seconds), origins: [.stream: .stream(streamID)], representativeIsMember: false
        )
    }

    private func key(_ channel: CachedChannel) -> CatalogRowKey {
        CatalogRowKey(
            sourceID: source, kind: channel.kind, generation: generation, streamID: channel.streamID, groupTitle: channel.groupTitle,
            importOrder: channel.importOrder, titleKey: channel.titleKey
        )
    }

    private func reading(
        _ entries: [TitleFavoriteListing.Entry], kind: ChannelKind = .vod, reps: [CatalogRowKey] = [], series: [CachedSeriesSnapshot] = []
    ) -> TitleFavoriteGroupReading {
        TitleFavoriteGroupReading(
            star: TitleStarMode(mode: mode, writeGate: TitleGroupingReleaseGate.snapshot),
            stand: TitleFavoriteStand(sourceID: source, kind: kind, generation: generation, hiddenMark: []),
            listing: .bundled(entries: entries, channels: [], series: series, generation: generation, hiddenMark: []),
            rowIdentities: [:], representatives: Dictionary(reps.map { ($0.titleKey, $0) }, uniquingKeysWith: { first, _ in first }),
            titles: [], cardIdentities: nil, gone: .included
        )
    }

    private struct Folded {
        let ids: [String]
        let goneIDs: [String]
        let lookups: [[ChannelLookupKey]]
    }

    /// Faltet mit den Lesungen; der Nachschlag kennt `catalog` (nach Stream-Kennung) und wird gezählt. Die Ankerabrufe der Bestandsfaltung
    /// scheitern (Zeilen ohne Identität bleiben eigene Karten).
    private func fold(
        _ candidates: [HomeFavoriteTitles.Candidate], readings: [HomeFavoriteTitles.Group: TitleFavoriteGroupReading],
        catalog: [CachedChannel] = []
    ) -> Folded {
        var lookups: [[ChannelLookupKey]] = []
        let hands = HomeFavoriteTitles.Hands(
            channels: { _, _, _ in throw Failure() }, directories: { _, _ in throw Failure() },
            cards: { keys in
                lookups.append(keys)
                return Dictionary(uniqueKeysWithValues: keys.compactMap { key in
                    catalog.first { $0.streamID == key.streamID }.map { (key, $0) }
                })
            }
        )
        let folded = HomeFavoriteTitles.folded(candidates, mode: mode, hands: hands, gone: readings)
        return Folded(ids: folded.entries.map(Self.id), goneIDs: folded.goneEntries.map(Self.id), lookups: lookups)
    }

    private static func id(_ entry: HomeContent.HomeFavoriteEntry) -> String {
        switch entry {
        case .channel(let channel): channel.streamID
        case .series(let series): "series:\(series.seriesKey)"
        }
    }

    // MARK: Tests

    /// GH3 (Plätze): Eine Gruppe mit Lesung folgt **der Ordnung der Lesung** (Titel „nur entfernt“ zuerst, wie das Datum seiner Zeile es
    /// sagt), und die Karten anderer Gruppen (hier Live) reihen sich nach Datum dazwischen. Ohne Lesung ist es wörtlich die Bestandsfaltung.
    @Test func placesFollowTheOrderOfTheReadingAndMergeWithOtherGroups() {
        let moonlit = candidate(channel("a", title: "t:1"), at: 200)
        let quiet = candidate(channel("c", title: "t:2"), at: 300)
        let live = candidate(channel("L", kind: .live), at: 350)
        let orbit = channel("y", title: "t:3")
        let candidates = [live, quiet, moonlit]
        let entries = [gone("y", title: "t:3", at: 400), own(quiet, title: "t:2", at: 50), own(moonlit, title: "t:1", at: 200)]
        let folded = fold(candidates, readings: [vod: reading(entries, reps: [key(orbit)])], catalog: [orbit])
        #expect(folded.ids == ["y", "L", "a", "c"], "Datum 400, 350 (Live), 200, 50: die alte entfernte Zeile rückt Quiet Orbit nach hinten")
        #expect(folded.goneIDs == ["y"])
        let base = fold(candidates, readings: [:])
        #expect(base.ids == ["L", "c", "a"], "ohne Lesung die Bestandsfaltung, ohne einen Abruf")
        #expect(base.lookups.isEmpty && base.goneIDs.isEmpty)
    }

    /// VH1, VH3 (L-56): Weicht **irgendein** Feld der Vertreterzeile (Generation, Reihenfolge, Gruppe, Kennung) von der Katalogzeile der Ansicht ab
    /// oder gibt es die Zeile dort nicht (mehrdeutige oder neue Stream-Kennung), entfällt der **ganze** Gone-Anteil der Gruppe vor der
    /// Platzrechnung: kein Titel „nur entfernt“, die eigenen Karten bleiben.
    @Test(arguments: ["generation", "importOrder", "groupTitle", "titleKey", "absent"])
    func aDifferingRepresentativeRowDropsTheWholeGroupsGonePart(field: String) {
        let quiet = candidate(channel("c", title: "t:2"), at: 300)
        let orbit = channel("y", title: "t:3", order: 3)
        let entries = [gone("y", title: "t:3", at: 400), own(quiet, title: "t:2", at: 300)]
        let ready = fold([quiet], readings: [vod: reading(entries, reps: [key(orbit)])], catalog: [orbit])
        #expect(ready.ids == ["y", "c"], "Voraussetzung: bei gleicher Zeile steht die Karte da")
        let other: CachedChannel
        switch field {
        case "generation": other = { let row = channel("y", title: "t:3", order: 3); row.generation = UUID(); return row }()
        case "importOrder": other = channel("y", title: "t:3", order: 9)
        case "groupTitle": other = channel("y", title: "t:3", order: 3, group: "Anderswo")
        case "titleKey": other = channel("y", title: "t:fremd", order: 3)
        default: other = channel("nicht-y")
        }
        let folded = fold([quiet], readings: [vod: reading(entries, reps: [key(orbit)])], catalog: [other])
        #expect(folded.ids == ["c"], "kein Titel „nur entfernt“, die eigene Karte bleibt")
        #expect(folded.goneIDs.isEmpty)
    }

    /// GH3 (Aufwand, VH2): 45 Titel „nur entfernt“: **ein** gebündelter Nachschlag mit höchstens 40 Schlüsseln; Plätze dahinter bekommen
    /// weder Karte noch Nachschlag und lassen die Gruppe nicht entfallen. Die Zahl der toten Titel ändert nichts daran.
    @Test func onlyTheFirstPlacesGetACardAndOneLookup() {
        let rows = (0..<45).map { channel("v\($0)", title: "t:\($0)", order: $0) }
        let entries = rows.enumerated().map { gone($1.streamID, title: $1.titleKey, at: 1_000 - Double($0)) }
        let reps = rows.prefix(HomeFavoriteTitles.goneLimit).map(key)
        let folded = fold([], readings: [vod: reading(entries, reps: Array(reps))], catalog: rows)
        #expect(folded.ids == rows.prefix(HomeFavoriteTitles.goneLimit).map(\.streamID), "die 40 neuesten, neueste zuerst")
        #expect(folded.lookups.count == 1 && folded.lookups.first?.count == HomeFavoriteTitles.goneLimit, "ein Nachschlag für 40 Plätze")
    }

    /// R36: Fehlt eine Karte in **einer** Gruppe (hier Serien), entfällt nur deren Gone-Anteil; die andere Gruppe (Filme) bleibt.
    @Test func aMissingCardDropsOnlyItsOwnGroup() {
        let film = channel("fy", title: "t:f")
        let show = channel("sy", kind: .series, title: "t:s")
        let ownShow = candidate(channel("s1", kind: .series, title: "t:1"), at: 100)
        let readings = [
            vod: reading([gone("fy", title: "t:f", at: 400)], reps: [key(film)]),
            seriesGroup: reading([gone("sy", title: "t:s", at: 300, kind: .series), own(ownShow, title: "t:1", at: 100)], kind: .series, reps: [key(show)])
        ]
        let folded = fold([ownShow], readings: readings, catalog: [film])
        #expect(folded.ids == ["fy", "s1"], "die Serien-Gruppe fällt auf die eigene Karte zurück, die Film-Gruppe zeigt ihre Karte")
    }

    /// Eine Zeile, die die Lesung nicht kennt (nicht unter den Mitgliedern), bleibt eine eigene Karte: keine Karte geht verloren.
    @Test func aRowTheReadingDoesNotKnowStaysAnOwnCard() {
        let known = candidate(channel("a", title: "t:1"), at: 200)
        let stray = candidate(channel("s", title: "t:9"), at: 100)
        let folded = fold([known, stray], readings: [vod: reading([own(known, title: "t:1", at: 200)])])
        #expect(folded.ids == ["a", "s"])
    }

    /// GH4: Eine Fassung steht nie zweimal da: Die Kandidatenzeile hat eine fremde gespeicherte Kennung (eigener Eintrag) und ist zugleich
    /// die erste freie Fassung eines Titels „nur entfernt“.
    @Test func aVersionIsNeverShownTwice() {
        let row = channel("y", title: "t:3", order: 3)
        let shown = candidate(row, at: 200)
        let entries = [gone("y", title: "t:3", at: 400), TitleFavoriteListing.Entry(
            representative: .stream("y"), identity: nil, memberIDs: [shown.favoriteID], sortDate: date(200),
            origins: [.stream: .stream("y")], representativeIsMember: true
        )]
        let folded = fold([shown], readings: [vod: reading(entries, reps: [key(row)])], catalog: [row])
        #expect(folded.ids == ["y"], "genau eine Karte")
    }

    /// GH5: Die Karte eines Titels „nur entfernt“ einer M3U-Serie ist der Verzeichnis-Schnappschuss der Lesung; fehlt er, entfällt die Gruppe.
    @Test func aDirectorySeriesRepresentativeComesFromTheSnapshot() {
        let snapshot = CachedSeriesSnapshot(
            sourceID: source, groupTitle: "Serien", seriesKey: "m3u-key", displayTitle: "Serie M", logoURL: nil, episodeCount: 3, titleKey: "t:ms"
        )
        let entry = TitleFavoriteListing.Entry(
            representative: .series(seriesKey: "m3u-key", groupTitle: "Serien"),
            identity: TitleListIdentity(sourceID: source, kind: .series, titleKey: "t:ms"), memberIDs: [UUID()], sortDate: date(300),
            origins: [.directory: .series(seriesKey: "m3u-key", groupTitle: "Serien")], representativeIsMember: false
        )
        let ownShow = candidate(channel("s1", kind: .series, title: "t:1"), at: 100)
        let ownEntry = own(ownShow, title: "t:1", at: 100)
        let withSnapshot = reading([entry, ownEntry], kind: .series, series: [snapshot])
        #expect(fold([ownShow], readings: [seriesGroup: withSnapshot]).ids == ["series:m3u-key", "s1"])
        let without = reading([entry, ownEntry], kind: .series)
        #expect(fold([ownShow], readings: [seriesGroup: without]).ids == ["s1"], "ohne Schnappschuss entfällt der Gone-Anteil")
    }
}
#endif
