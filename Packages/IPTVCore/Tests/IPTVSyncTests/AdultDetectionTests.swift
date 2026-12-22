import Foundation
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-876 PR 3: Die Erkennung wird konservativ ausgebaut. Wirkung hat sie nur auf die Suche (B-838)
/// und die Vorauswahl der Startkategorie; diese Tests halten das Kennzeichen für Live und Serien,
/// die erweiterte Namensliste und die Grenzen dazu fest.
///
/// **Namen:** Die echten M3U-Exporte der Testanbieter liegen lokal nicht vor. Alle Kategorienamen
/// hier sind realistische, aber erfundene Muster — sie belegen die Regel, nicht die Anbieter.
@Suite struct AdultDetectionTests {
    private let sourceID = UUID()

    private func group(_ title: String?, count: Int, adult: Int = 0) -> ChannelGroupSummary {
        ChannelGroupSummary(
            sourceID: sourceID, groupTitle: title, channelCount: count, adultChannelCount: adult
        )
    }

    // MARK: - Kennzeichen dekodieren

    private static let flagCases: [(String, Int?)] = [
        (#""is_adult": 1,"#, 1), (#""is_adult": "1","#, 1), (#""is_adult": 0,"#, 0),
        (#""is_adult": "0","#, 0), (#""is_adult": "","#, nil), (#""is_adult": null,"#, nil),
        (#""is_adult": "ja","#, nil), (#""is_adult": true,"#, nil), (#""is_adult": [1],"#, nil),
        (#""is_adult": {"a": 1},"#, nil), ("", nil)
    ]

    @Test(arguments: flagCases)
    func liveStreamReadsTheFlagLeniently(field: String, expected: Int?) throws {
        let json = Data(#"{\#(field) "stream_id": 7, "name": "Sender", "category_id": "3"}"#.utf8)
        let stream = try JSONDecoder().decode(XtreamLiveStream.self, from: json)
        #expect(stream.isAdult == expected)
        #expect(stream.name == "Sender")
        #expect(ImportMapping.xtreamLive(stream).isAdult == (expected == 1))
    }

    @Test(arguments: flagCases)
    func seriesReadsTheFlagLeniently(field: String, expected: Int?) throws {
        let json = Data(#"{\#(field) "series_id": 7, "name": "Serie", "category_id": "3"}"#.utf8)
        let series = try JSONDecoder().decode(XtreamSeries.self, from: json)
        #expect(series.isAdult == expected)
        #expect(series.name == "Serie")
        #expect(ImportMapping.xtreamSeries(series).isAdult == (expected == 1))
    }

    /// Ein unlesbares Kennzeichen darf nie die ganze Liste kippen: Die Nachbarn dekodieren weiter.
    @Test func garbageFlagDoesNotFailTheWholeList() throws {
        let live = Data(#"[{"stream_id": 1, "is_adult": {"x": []}}, {"stream_id": 2, "is_adult": "1"}]"#.utf8)
        let series = Data(#"[{"series_id": 1, "is_adult": [[]]}, {"series_id": 2, "is_adult": 1}]"#.utf8)
        let liveRows = try JSONDecoder().decode([XtreamLiveStream].self, from: live)
        let seriesRows = try JSONDecoder().decode([XtreamSeries].self, from: series)
        #expect(liveRows.map(\.isAdult) == [nil, 1])
        #expect(seriesRows.map(\.isAdult) == [nil, 1])
    }

    /// Das Kennzeichen ist die einzige Abweichung: Alle übrigen Felder des Datensatzes bleiben
    /// gleich, mit und ohne Kennzeichen.
    @Test func theFlagChangesNothingButIsAdult() throws {
        let plainLive = try JSONDecoder().decode(XtreamLiveStream.self, from: Data(
            #"{"stream_id": 7, "name": "Sender", "epg_channel_id": "x.de", "category_id": "3"}"#.utf8))
        let flaggedLive = try JSONDecoder().decode(XtreamLiveStream.self, from: Data(
            #"{"stream_id": 7, "name": "Sender", "epg_channel_id": "x.de", "category_id": "3", "is_adult": "1"}"#.utf8))
        let names = ["3": "Nachtprogramm"]
        #expect(ImportMapping.xtreamLive(plainLive, categoryNames: names).isAdult == false)
        let liveFlagged = ImportMapping.xtreamLive(flaggedLive, categoryNames: names)
        #expect(liveFlagged.isAdult)
        #expect(fieldsExceptAdult(liveFlagged)
            == fieldsExceptAdult(ImportMapping.xtreamLive(plainLive, categoryNames: names)))

        let plainSeries = XtreamSeries(num: 1, name: "S", seriesID: 9, cover: "c", categoryID: "3", plot: nil, rating: "8")
        let flaggedSeries = XtreamSeries(
            num: 1, name: "S", seriesID: 9, cover: "c", categoryID: "3", plot: nil, rating: "8", isAdult: 1
        )
        let seriesFlagged = ImportMapping.xtreamSeries(flaggedSeries, categoryNames: names)
        #expect(seriesFlagged.isAdult)
        #expect(fieldsExceptAdult(seriesFlagged)
            == fieldsExceptAdult(ImportMapping.xtreamSeries(plainSeries, categoryNames: names)))
    }

    // MARK: - Mehrheitsregel in den Gruppenzeilen

    @Test(arguments: [ChannelKind.live, .series])
    func importedFlagsReachTheGroupRowsAndKeepTheMajorityRule(kind: ChannelKind) async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let source = UUID()
        try seedSource(sourceID: source, in: container)

        var rows = (1...3).map {
            CachedChannelDTO(streamID: "a\($0)", name: "A\($0)", groupTitle: "Spezial", kind: kind, isAdult: true)
        }
        rows.append(CachedChannelDTO(streamID: "a4", name: "A4", groupTitle: "Spezial", kind: kind))
        // Ein einzelner markierter Titel in einer gewöhnlichen Kategorie.
        rows += (1...5).map {
            CachedChannelDTO(streamID: "b\($0)", name: "B\($0)", groupTitle: "Drama", kind: kind, isAdult: $0 == 1)
        }
        try await repo.replaceChannels(sourceID: source, kind: kind, rows)

        let groups = try await repo.groups(sourceIDs: [source], kind: kind, locks: .off)
        let spezial = try #require(groups.first { $0.groupTitle == "Spezial" })
        let drama = try #require(groups.first { $0.groupTitle == "Drama" })
        #expect(spezial.adultChannelCount == 3)
        #expect(drama.adultChannelCount == 1)
        #expect(AdultGroupClassifier.isAdult(spezial))
        #expect(!AdultGroupClassifier.isAdult(drama))
    }

    @Test func majorityBoundaryIsUnchanged() {
        #expect(AdultGroupClassifier.isAdult(group("Sammlung", count: 10, adult: 6)))
        #expect(!AdultGroupClassifier.isAdult(group("Sammlung", count: 10, adult: 5)))
        #expect(!AdultGroupClassifier.isAdult(group("Sammlung", count: 0, adult: 0)))
    }

    // MARK: - Namensliste

    /// Jeder Eintrag der bisherigen Liste erkennt weiter (Vorher-Nachher-Vergleich).
    @Test(arguments: [
        "XXX", "Adults", "Porn", "Porno", "Pornos", "Erotik", "Erotic", "Erotica", "Hentai", "Sex",
        "FSK18", "AB18", "Adult Only", "Adult Movies", "Adult VOD", "Adult Content",
        "Für Erwachsene", "Erwachsenenfilme", "FSK 18", "Ab 18", "18+", "+18"
    ])
    func previousEntriesStayRecognised(title: String) {
        #expect(AdultGroupClassifier.isAdultTitle(title))
    }

    /// Neue Einträge, jeweils in einer realistischen Anbieter-Schreibweise.
    @Test(arguments: [
        "🔞", "🔞 Nachtkino", "|DE| 🔞 FILME",
        "NSFW", "Comedy | NSFW", "nsfw clips",
        "|ES| Adultos", "CINE ADULTOS", "Películas para Adultos",
        "|IT| Adulti", "Film per Adulti", "ADULTI VOD",
        "|FR| Adultes", "Films Adultes", "Contenu pour Adultes",
        // Schon vor PR 3 erkannt; hier als Regression festgehalten.
        "FOR ADULTS", "Movies for Adults", "Nur für Erwachsene", "|DE| NUR FÜR ERWACHSENE"
    ])
    func newEntriesAreRecognised(title: String) {
        #expect(AdultGroupClassifier.isAdultTitle(title))
    }

    @Test(arguments: [
        // „adult" allein und seine Sprachvarianten für junge Zielgruppen / Senioren
        "Adult Swim", "Young Adult", "Young Adults", "Jeunes Adultes", "Giovani Adulti",
        "Jóvenes Adultos", "Adultos Mayores", "|ES| Adultos Mayores",
        // Wortgrenzen
        "Sfw Comedy", "Nsfwx", "Adultsville", "Adultesse", "Adultinger",
        // gewöhnliche Namen
        "Familie & Kinder", "Kinder & Familie", "Erwachsenenbildung", "🎬 Filme", "🔥 Top 10",
        "Dokumentation & Kultur", "Film & Krimi"
    ])
    func ordinaryNamesStayOrdinary(title: String) {
        #expect(!AdultGroupClassifier.isAdultTitle(title))
    }

    /// Die Ausnahmen für Jugend/Senioren heben ein eindeutiges Zeichen im selben Namen nicht auf.
    @Test func neutralPhrasesDoNotShieldExplicitMarkers() {
        #expect(AdultGroupClassifier.isAdultTitle("Young Adults XXX"))
        #expect(AdultGroupClassifier.isAdultTitle("Adultos Mayores 18+"))
        #expect(AdultGroupClassifier.isAdultTitle("Jeunes Adultes 🔞"))
    }
}

/// Alle gespeicherten Felder außer `isAdult`, als Text — der Vergleich „nur das Kennzeichen unterscheidet sich".
private func fieldsExceptAdult(_ dto: CachedChannelDTO) -> [String] {
    Mirror(reflecting: dto).children.compactMap { child in
        child.label == "isAdult" ? nil : "\(child.label ?? "?")=\(String(describing: child.value))"
    }
}
