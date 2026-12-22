import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// B-908 P5d-1 (Plan §29.29.4, AB1 bis AB12): die Abbildung des Titelstands auf die eigenen Folgen als reine Funktion.
/// Jeder Fall weist den **eigenen Stand positiv** nach (Werte der eigenen Zeilen), nicht nur das Fehlen des Fremden.
@Suite struct TitleEpisodeMappingTests {
    private let source = UUID()
    private static func t(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_000_000 + seconds) }

    private func episode(_ stream: String, season: Int?, number: Int?, id: String? = nil) -> SeriesEpisodeProgressResolver.Episode {
        SeriesEpisodeProgressResolver.Episode(
            id: id, streamID: stream, seasonLabel: "Staffel \(season ?? 0)", seasonNumber: season,
            episodeLabel: "Folge \(number ?? 0)", episodeNumber: number
        )
    }

    private func own(
        _ stream: String, position: Double = 300, duration: Double = 1200, updated: TimeInterval = 100, finished: Bool = false
    ) -> WatchProgressSnapshot {
        WatchProgressSnapshot(
            streamID: stream, sourceID: source, kind: .series, positionSeconds: position, durationSeconds: duration,
            updatedAt: Self.t(updated), finished: finished,
            displayTitle: "Eigener Titel", episodeSeriesTitle: "Eigene Serie", containerExtension: "mkv"
        )
    }

    private func foreign(
        _ stream: String = "x1", position: Double = 600, duration: Double = 1200, updated: TimeInterval = 200,
        finished: Bool = false
    ) -> TitleEpisodeStand {
        TitleEpisodeStand(
            streamID: stream, positionSeconds: position, durationSeconds: duration, updatedAt: Self.t(updated), finished: finished
        )
    }

    private func reading(
        // swiftlint:disable:next large_tuple
        _ stands: [(Int, Int, TitleEpisodeStand)], withheld: Set<String> = []
    ) -> TitleEpisodeStandReading {
        TitleEpisodeStandReading(
            foreign: Dictionary(uniqueKeysWithValues: stands.map { (EpisodeNumbering(season: $0.0, episode: $0.1)!, $0.2) }),
            withheld: withheld
        )
    }

    private func shown(
        _ episodes: [SeriesEpisodeProgressResolver.Episode], own ownStands: [String: WatchProgressSnapshot],
        _ reading: TitleEpisodeStandReading
    ) -> [String: WatchProgressSnapshot] {
        TitleEpisodeMapping.shown(episodes: episodes, own: ownStands, reading: reading, sourceID: source)
    }

    private var oneEpisode: [SeriesEpisodeProgressResolver.Episode] { [episode("a1", season: 1, number: 2)] }

    @Test func ab1LeereLesungLiefertDenEigenenStand() {
        let stands = ["a1": own("a1")]
        #expect(shown(oneEpisode, own: stands, .own) == stands)
        #expect(shown(oneEpisode, own: stands, TitleEpisodeStandReading(foreign: [:], withheld: ["a1"])) == stands)
        #expect(shown(oneEpisode, own: [:], .own).isEmpty)
    }

    @Test func ab2FolgeOhneNummernBehaeltDenEigenenStand() {
        let episodes = [
            episode("a1", season: 1, number: nil), episode("a2", season: nil, number: 2), episode("a3", season: nil, number: nil),
            episode("a4", season: 0, number: 1), episode("a5", season: 1, number: 0)
        ]
        let stands = Dictionary(uniqueKeysWithValues: ["a1", "a2", "a3", "a4", "a5"].map { ($0, own($0)) })
        let all = reading([(1, 2, foreign()), (1, 1, foreign()), (1, 5, foreign())])
        #expect(shown(episodes, own: stands, all) == stands, "keine Zuordnung über eine Teilnummer, auch nicht über ein ungültiges Paar")
    }

    @Test func ab3PaarInDerEigenenListeDoppeltGiltFuerAlleEigenerStand() {
        let episodes = [episode("a1", season: 1, number: 2), episode("a2", season: 1, number: 2), episode("a3", season: 1, number: 3)]
        let stands = Dictionary(uniqueKeysWithValues: ["a1", "a2", "a3"].map { ($0, own($0)) })
        let result = shown(episodes, own: stands, reading([(1, 2, foreign()), (1, 3, foreign("x3"))]))
        #expect(result["a1"] == stands["a1"] && result["a2"] == stands["a2"], "beide Folgen des doppelten Paars behalten den eigenen Stand")
        #expect(result["a3"]?.positionSeconds == 600, "Positivprobe: das eindeutige Paar wird angereichert")
    }

    @Test func ab3bStreamMitZweiVerschiedenenPaarenBehaeltDenEigenenStand() {
        let episodes = [episode("a1", season: 1, number: 2, id: "r1"), episode("a1", season: 1, number: 3, id: "r2")]
        let stands = ["a1": own("a1")]
        #expect(shown(episodes, own: stands, reading([(1, 2, foreign()), (1, 3, foreign("x3"))])) == stands)
        // Dieselbe Kennung in zwei Zeilen mit demselben Paar bleibt eindeutig (zwei Anbieterzeilen, ein Stream).
        let twin = [episode("a1", season: 1, number: 2, id: "r1"), episode("a1", season: 1, number: 2, id: "r2")]
        #expect(shown(twin, own: stands, reading([(1, 2, foreign())]))["a1"]?.positionSeconds == 600)
    }

    @Test func ab4FremdJuengerUndFertigErgibtFertigUnterEigenerKennungAuchUeberEigenemTeilstand() throws {
        let stands = ["a1": own("a1", position: 300, updated: 100)]
        let result = shown(oneEpisode, own: stands, reading([(1, 2, foreign("x1", position: 1190, updated: 200, finished: true))]))
        let snapshot = try #require(result["a1"])
        #expect(snapshot.streamID == "a1" && snapshot.finished)
        #expect(snapshot.updatedAt == Self.t(200))
        #expect(snapshot.displayTitle == nil, "kein Titel aus der eigenen oder der fremden Zeile")
        #expect(result.keys.sorted() == ["a1"], "nur die eigene Kennung")
    }

    @Test func ab5FremdAelterOderGleichAltErgibtDenEigenenStand() {
        let stands = ["a1": own("a1", updated: 100)]
        #expect(shown(oneEpisode, own: stands, reading([(1, 2, foreign(updated: 50))])) == stands, "älter")
        #expect(shown(oneEpisode, own: stands, reading([(1, 2, foreign(updated: 100))])) == stands, "gleich alt: eigener Stand")
        #expect(shown(oneEpisode, own: stands, reading([(1, 2, foreign(updated: 100, finished: true))])) == stands, "gleich alt und fertig")
        // Positivprobe an derselben Bühne: eine Sekunde jünger genügt.
        #expect(shown(oneEpisode, own: stands, reading([(1, 2, foreign(updated: 101))]))["a1"]?.positionSeconds == 600)
    }

    @Test func ab6FremdJuengerMitLaengeInnerhalbZehnProzentErgibtDieFremdePosition() throws {
        let stands = ["a1": own("a1", position: 300, duration: 1200, updated: 100)]
        let result = shown(oneEpisode, own: stands, reading([(1, 2, foreign("x1", position: 600, duration: 1300, updated: 200))]))
        let snapshot = try #require(result["a1"])
        #expect(snapshot.streamID == "a1")
        #expect(snapshot.positionSeconds == 600 && snapshot.durationSeconds == 1300 && !snapshot.finished)
        #expect(snapshot.updatedAt == Self.t(200))
    }

    @Test func ab7UeberZehnProzentOderPositionHinterDemEigenenEndeErgibtDenEigenenStand() {
        let stands = ["a1": own("a1", position: 300, duration: 1200, updated: 100)]
        #expect(shown(oneEpisode, own: stands, reading([(1, 2, foreign(position: 600, duration: 2400))])) == stands, "Länge weicht stark ab")
        let shortOwn = ["a1": own("a1", position: 300, duration: 1100, updated: 100)]
        #expect(
            shown(oneEpisode, own: shortOwn, reading([(1, 2, foreign(position: 1130, duration: 1200))])) == shortOwn,
            "Position läge am bzw. hinter dem eigenen Ende"
        )
    }

    @Test func ab8OhneEigeneZeileGiltDerFremdeStand() throws {
        let result = shown(oneEpisode, own: [:], reading([(1, 2, foreign("x1", position: 600, duration: 1200))]))
        let snapshot = try #require(result["a1"])
        #expect(snapshot.streamID == "a1" && snapshot.positionSeconds == 600 && snapshot.durationSeconds == 1200)
        let finished = shown(oneEpisode, own: [:], reading([(1, 2, foreign(finished: true))]))
        #expect(finished["a1"]?.finished == true)
    }

    @Test func ab9FremdJuengerAberNichtFortsetzbarErgibtKeinenStand() {
        // Unter 10 Sekunden ist kein Fortsetzpunkt: Der jüngere Stand ersetzt auch einen älteren eigenen (wie beim Film).
        let stands = ["a1": own("a1", updated: 100), "a2": own("a2", updated: 100)]
        let episodes = oneEpisode + [episode("a2", season: 1, number: 3)]
        let result = shown(episodes, own: stands, reading([(1, 2, foreign(position: 5, updated: 200))]))
        #expect(result["a1"] == nil, "kein Stand für die Folge")
        #expect(result["a2"] == stands["a2"], "die Nachbarfolge behält ihren eigenen Stand")
        #expect(shown(oneEpisode, own: [:], reading([(1, 2, foreign(position: 5, updated: 200))])).isEmpty)
    }

    @Test func ab10EigenerFertigStandDerJuengerIstBleibt() {
        let stands = ["a1": own("a1", position: 1200, updated: 300, finished: true)]
        #expect(shown(oneEpisode, own: stands, reading([(1, 2, foreign(updated: 200))])) == stands)
    }

    @Test func ab11SchluesselNurEigeneKennungenUndKeineFelderDerFremdenZeile() throws {
        let episodes = [episode("a1", season: 1, number: 2), episode("a2", season: 1, number: 3)]
        let stands = ["a1": own("a1", updated: 100)]
        let result = shown(episodes, own: stands, reading([
            (1, 2, foreign("x1", updated: 200)), (1, 3, foreign("x2", updated: 200)), (4, 4, foreign("x3", updated: 200))
        ]))
        #expect(result.keys.sorted() == ["a1", "a2"], "weder fremde Kennungen noch fremde Paare ohne eigene Folge")
        for snapshot in result.values {
            #expect(snapshot.displayTitle == nil && snapshot.episodeSeriesTitle == nil && snapshot.containerExtension == nil)
            #expect(snapshot.sourceID == source && snapshot.kind == .series)
        }
        #expect(try #require(result["a1"]).positionSeconds == 600)
    }

    @Test func ab12EigeneKennungInWithheldErgibtDenEigenenStandAuchBeiJuengeremFremdFertig() {
        let episodes = [episode("a1", season: 1, number: 2), episode("a2", season: 1, number: 3)]
        let stands = ["a1": own("a1", updated: 100), "a2": own("a2", updated: 100)]
        let result = shown(episodes, own: stands, reading(
            [(1, 2, foreign("x1", updated: 200, finished: true)), (1, 3, foreign("x2", updated: 200, finished: true))],
            withheld: ["a1"]
        ))
        #expect(result["a1"] == stands["a1"], "gesperrte eigene Folge: eigener Stand, nicht „fertig“")
        #expect(result["a2"]?.finished == true, "Positivprobe: die freie Nachbarfolge bekommt die Anreicherung")
    }

    @Test func ab13FremderStandMitEigenerKennungWirdIgnoriert() {
        let stands = ["a1": own("a1")]
        #expect(shown(oneEpisode, own: stands, reading([(1, 2, foreign("a1", updated: 999))])) == stands)
    }
}
