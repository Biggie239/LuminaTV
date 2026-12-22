import Foundation
import Testing
@testable import IPTVModels

/// B-908, Plan 5.1 und 5.3: Vorauswahl und Kurzform als Tabellen. Alle Namen sind ausgedacht.
@Suite struct TitleVersionTests {
    private let german = Locale(identifier: "de_DE")

    private func version(
        _ id: String, _ name: String, category: String? = nil, language: String? = nil, position: Int
    ) -> TitleVersionCandidate {
        TitleVersionCandidate(id: id, name: name, categoryName: category, languageCode: language, playlistPosition: position)
    }

    // MARK: Qualität

    @Test(arguments: [
        ("Film 4K", VersionQuality.uhd), ("Film UHD", .uhd), ("Film 2160p", .uhd),
        ("Film FHD", .fullHD), ("Film 1080p", .fullHD), ("Film Full HD", .fullHD),
        ("Film HD", .hd), ("Film 720p", .hd), ("Film SD", .sd), ("Film 480p", .sd),
        ("Film", .unknown), ("Fahrstuhl", .unknown), ("Film (4K) HD", .uhd),
    ])
    func qualitaetWirdGelesen(name: String, expected: VersionQuality) {
        #expect(VersionQuality.detect(in: [name]).quality == expected)
    }

    @Test func hdrWirdErkannt() {
        #expect(VersionQuality.detect(in: ["Film 4K HDR"]) == (.uhd, true))
        #expect(VersionQuality.detect(in: ["Film HDR10"]) == (.unknown, true))
        #expect(VersionQuality.detect(in: ["Film 4K"]) == (.uhd, false))
    }

    @Test func qualitaetStehtAuchInDerKategorie() {
        #expect(VersionQuality.detect(in: ["Film", "Filme DE 4K"]).quality == .uhd)
    }

    @Test func rangfolge() {
        #expect(VersionQuality.uhd > .fullHD)
        #expect(VersionQuality.fullHD > .hd)
        #expect(VersionQuality.hd > .sd)
        #expect(VersionQuality.sd > .unknown)
    }

    // MARK: Kurzform

    @Test func kurzformAlsTabelle() {
        let candidates = [
            version("a", "Film 4K", category: "Filme DE", language: "DE", position: 0),
            version("b", "Film HD", category: "Movies EN", language: "EN", position: 1),
            version("c", "Film", category: "Filme DE", language: "DE", position: 2),
            version("d", "Film FHD HDR", category: "Kino", position: 3),
            version("e", "Film", category: "Klassiker", position: 4),
            version("f", "Film Rohname", category: nil, position: 5),
            version("g", "Film HDR", category: "Kino", position: 6),
        ]
        let labels = VersionLabel.labels(for: candidates, locale: german)
        let table = labels.map { [$0.title, $0.subtitle ?? "-", $0.ordinal.map(String.init) ?? "-"] }
        #expect(table == [
            ["Deutsch · 4K", "Filme DE", "-"],
            ["Englisch · HD", "Movies EN", "-"],
            ["Deutsch", "Filme DE", "-"],
            ["Full HD HDR", "Kino", "-"],
            ["Klassiker", "-", "-"],
            ["Film Rohname", "-", "-"],
            ["HDR", "Kino", "-"],
        ])
    }

    @Test func gleicheKurzformUndKategorieBekommtLaufendeNummer() {
        let candidates = [
            version("a", "Film 4K", category: "Filme DE", language: "DE", position: 0),
            version("b", "Film UHD", category: "Filme DE", language: "DE", position: 1),
            version("c", "Film 4K", category: "Filme DE 2", language: "DE", position: 2),
            version("d", "Film 4K", category: "Filme DE", language: "DE", position: 3),
        ]
        let labels = VersionLabel.labels(for: candidates, locale: german)
        #expect(labels.map(\.ordinal) == [1, 2, nil, 3])
        #expect(labels.map(\.displayTitle) == ["Deutsch · 4K 1", "Deutsch · 4K 2", "Deutsch · 4K", "Deutsch · 4K 3"])
        #expect(Set(labels.map(\.id)).count == 4)
    }

    @Test func sprachnameFolgtDerSprachumgebung() {
        let candidate = version("a", "Film", language: "DE", position: 0)
        #expect(VersionLabel.labels(for: [candidate], locale: Locale(identifier: "en_US")).first?.title == "German")
        #expect(VersionLabel.labels(for: [candidate], locale: german).first?.title == "Deutsch")
    }

    @Test func unbekannterSprachcodeBleibtAlsCode() {
        let candidate = version("a", "Film", language: "ZZZZ", position: 0)
        #expect(VersionLabel.labels(for: [candidate], locale: german).first?.title == "ZZZZ")
    }

    @Test func leereKategorieGiltAlsFehlend() {
        let candidate = version("a", "Rohname", category: "  ", position: 0)
        #expect(VersionLabel.labels(for: [candidate], locale: german).first?.title == "Rohname")
    }

    // MARK: Vorauswahl

    private var pool: [TitleVersionCandidate] {
        [
            version("de-hd", "Film HD", language: "DE", position: 3),
            version("en-4k", "Film 4K", language: "EN", position: 1),
            version("de-4k", "Film 4K", language: "DE", position: 2),
            version("fr-sd", "Film SD", language: "FR", position: 0),
            version("de-4k-late", "Film UHD", language: "DE", position: 9),
        ]
    }

    @Test func leereListeGibtNichts() {
        #expect(TitleVersionPreference.preselected(from: []) == nil)
    }

    @Test func einstiegsfassungSchlaegtOnlineAlles() {
        let pick = TitleVersionPreference.preselected(
            from: pool, entryID: "fr-sd", rememberedID: "en-4k", downloadedIDs: ["de-hd"], isOffline: false,
            preferredLanguages: ["DE"]
        )
        #expect(pick == "fr-sd")
    }

    /// Offline zählen Einstieg und gemerkte Fassung nur innerhalb der
    /// heruntergeladenen Fassungen (E6); eine Streaming-Fassung verdrängt die geladene nicht.
    @Test func offlineVerdraengtStreamingEinstiegNichtDieGeladene() {
        let pick = TitleVersionPreference.preselected(
            from: pool, entryID: "fr-sd", rememberedID: "en-4k", downloadedIDs: ["de-hd"], isOffline: true,
            preferredLanguages: ["DE"]
        )
        #expect(pick == "de-hd")
    }

    @Test func offlineVerdraengtGemerkteStreamingFassungNichtDieGeladene() {
        let pick = TitleVersionPreference.preselected(
            from: pool, rememberedID: "en-4k", downloadedIDs: ["de-hd"], isOffline: true
        )
        #expect(pick == "de-hd")
    }

    @Test func offlineGiltGemerkteFassungInnerhalbDerGeladenen() {
        let pick = TitleVersionPreference.preselected(
            from: pool, rememberedID: "fr-sd", downloadedIDs: ["de-hd", "fr-sd"], isOffline: true,
            preferredLanguages: ["DE"]
        )
        #expect(pick == "fr-sd")
    }

    @Test func offlineGiltEinstiegInnerhalbDerGeladenen() {
        let pick = TitleVersionPreference.preselected(
            from: pool, entryID: "fr-sd", rememberedID: "de-hd", downloadedIDs: ["de-hd", "fr-sd"], isOffline: true
        )
        #expect(pick == "fr-sd")
    }

    @Test func einstiegsfassungAusserhalbDerListeZaehltNicht() {
        let pick = TitleVersionPreference.preselected(from: pool, entryID: "gibt-es-nicht", rememberedID: "en-4k")
        #expect(pick == "en-4k")
    }

    @Test func gemerkteFassungSchlaegtSpracheUndQualitaet() {
        let pick = TitleVersionPreference.preselected(from: pool, rememberedID: "de-hd", preferredLanguages: ["EN"])
        #expect(pick == "de-hd")
    }

    @Test func gemerkteFassungAusserhalbDerListeFaelltDurch() {
        let pick = TitleVersionPreference.preselected(from: pool, rememberedID: "weg", preferredLanguages: ["DE"])
        #expect(pick == "de-4k")
    }

    @Test func offlineBevorzugtHeruntergeladeneFassung() {
        let pick = TitleVersionPreference.preselected(
            from: pool, downloadedIDs: ["fr-sd", "de-hd"], isOffline: true, preferredLanguages: ["DE"]
        )
        // Beide heruntergeladen: dann gelten Sprache, Qualität, Position innerhalb davon.
        #expect(pick == "de-hd")
    }

    @Test func onlineIgnoriertHeruntergeladene() {
        let pick = TitleVersionPreference.preselected(
            from: pool, downloadedIDs: ["fr-sd"], isOffline: false, preferredLanguages: ["DE"]
        )
        #expect(pick == "de-4k")
    }

    @Test func offlineOhneHeruntergeladeneFassungWaehltNormal() {
        let pick = TitleVersionPreference.preselected(
            from: pool, downloadedIDs: ["nicht-in-liste"], isOffline: true, preferredLanguages: ["EN"]
        )
        #expect(pick == "en-4k")
    }

    @Test func ersteGeraetesprachemitTrefferGewinnt() {
        let pick = TitleVersionPreference.preselected(from: pool, preferredLanguages: ["IT", "fr", "DE"])
        #expect(pick == "fr-sd")
    }

    @Test func ohneSprachtrefferEntscheidetQualitaet() {
        let pick = TitleVersionPreference.preselected(from: pool, preferredLanguages: ["IT"])
        #expect(pick == "en-4k")
    }

    @Test func gleicheQualitaetEntscheidetDiePlaylistPosition() {
        let pick = TitleVersionPreference.preselected(from: pool, preferredLanguages: ["DE"])
        #expect(pick == "de-4k")
    }

    @Test func ohneAlleHinweiseGewinntDiePlaylistPosition() {
        let plain = [version("x", "A", position: 5), version("y", "B", position: 2), version("z", "C", position: 7)]
        #expect(TitleVersionPreference.preselected(from: plain) == "y")
    }

    @Test func geraetesprachenWerdenKanonisch() {
        #expect(TitleVersionPreference.deviceLanguageCodes(from: ["de-DE", "en_US", "de-AT", "fr"]) == ["DE", "EN", "FR"])
        #expect(TitleVersionPreference.deviceLanguageCodes(from: []).isEmpty)
    }
}
