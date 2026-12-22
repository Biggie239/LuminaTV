import Testing
@testable import IPTVDesignSystem

/// B-677: Die Vorrangsregel für das Bild einer Downloads-Zeile.
///
/// Geprüft wird die **Entscheidung**, nicht ihre Schreibweise: Jeder Fall setzt die Kandidaten so,
/// dass genau ein Ergebnis richtig sein kann.
@Suite("DownloadArtworkPlan")
struct DownloadArtworkPlanTests {
    @Test("Bei einer Folge gewinnt der Serien-Treffer")
    func seriesPosterWinsForEpisode() {
        let url = DownloadArtworkPlan.posterURL(
            hasSeriesTitle: true,
            seriesPosterURL: "https://example.test/serie.jpg",
            channelPosterURL: "https://example.test/folge.jpg",
            channelLogoURL: "https://example.test/logo.jpg"
        )
        #expect(url == "https://example.test/serie.jpg")
    }

    /// Die B-584-Lehre als Test: Ohne Serien-Treffer fällt eine Folge auf das Anbieterbild zurück
    /// — **nicht** auf den Katalog-Treffer der Folge. Der wäre bei M3U häufig ein Standbild aus
    /// genau dieser Folge und hätte hier nichts zu suchen.
    @Test("Eine Folge befragt den Katalog-Treffer nie")
    func episodeIgnoresChannelPoster() {
        let url = DownloadArtworkPlan.posterURL(
            hasSeriesTitle: true,
            seriesPosterURL: nil,
            channelPosterURL: "https://example.test/folge.jpg",
            channelLogoURL: "https://example.test/logo.jpg"
        )
        #expect(url == "https://example.test/logo.jpg")
    }

    /// **Diese Kombination erzeugt die heutige Verdrahtung nie**: Hat ein Film ein
    /// Anbieterbild, fragt die App TMDB gar nicht erst — der angereicherte Kandidat ist dann leer.
    /// Der Fall wird trotzdem festgehalten, weil er die Regel für den Tag pinnt, an dem sich diese
    /// app-weite Entscheidung ändert. Ein Test, der eine Invariante sichert, ist etwas anderes als
    /// einer, der einen Zustand behauptet, den es nicht gibt — deshalb steht es hier.
    @Test("Beim Film gewinnt der Katalog-Treffer")
    func channelPosterWinsForMovie() {
        let url = DownloadArtworkPlan.posterURL(
            hasSeriesTitle: false,
            seriesPosterURL: "https://example.test/serie.jpg",
            channelPosterURL: "https://example.test/film.jpg",
            channelLogoURL: "https://example.test/logo.jpg"
        )
        #expect(url == "https://example.test/film.jpg")
    }

    @Test("Ohne angereichertes Bild trägt das Anbieterbild")
    func logoIsTheFallback() {
        let url = DownloadArtworkPlan.posterURL(
            hasSeriesTitle: false,
            seriesPosterURL: nil,
            channelPosterURL: nil,
            channelLogoURL: "https://example.test/logo.jpg"
        )
        #expect(url == "https://example.test/logo.jpg")
    }

    @Test("Ohne jeden Kandidaten bleibt es beim Platzhalter")
    func placeholderWithoutCandidates() {
        let url = DownloadArtworkPlan.posterURL(
            hasSeriesTitle: false, seriesPosterURL: nil, channelPosterURL: nil, channelLogoURL: nil
        )
        #expect(url == nil)
    }

    /// Anbieterdaten liefern häufiger eine leere Zeichenkette als `nil`. Sie darf nicht als Bild
    /// durchgehen, sonst zeigte die Zeile eine leere Fläche statt des Platzhalters.
    @Test("Leere Zeichenketten zählen nicht als Bild", arguments: ["", "   ", "\n"])
    func blankStringsAreNotImages(blank: String) {
        #expect(DownloadArtworkPlan.posterURL(
            hasSeriesTitle: false, seriesPosterURL: blank, channelPosterURL: blank,
            channelLogoURL: blank
        ) == nil)
        #expect(DownloadArtworkPlan.posterURL(
            hasSeriesTitle: false, seriesPosterURL: nil, channelPosterURL: blank,
            channelLogoURL: "https://example.test/logo.jpg"
        ) == "https://example.test/logo.jpg")
    }

    // MARK: - Anbieterbild der Zeile gegen das der Seite (B-696)

    /// Der Wert der Zeile ist die Wahl ihres eigenen Anlege-Moments — bei M3U sogar folgengenau.
    /// Der Wert der Seite darf ihn nie verdrängen.
    @Test("Das Anbieterbild der Zeile gewinnt gegen das der Seite")
    func zeilenkandidatGewinntGegenSeitenkandidaten() {
        #expect(DownloadArtworkPlan.providerArtworkCandidate(
            rowValue: "https://example.test/zeile.jpg", pageValue: "https://example.test/seite.jpg"
        ) == "https://example.test/zeile.jpg")
    }

    /// **Der Fund selbst.** Eine Zeile aus der Zeit vor B-695 hat kein eigenes Anbieterbild; ohne
    /// den Rückfall auf die Seite bliebe sie ohne TMDB-Treffer dauerhaft beim Platzhalter.
    @Test("Fehlt der Zeile das Anbieterbild, füllt die Seite die Lücke")
    func seitenkandidatFuelltFehlendenZeilenwert() {
        #expect(DownloadArtworkPlan.providerArtworkCandidate(
            rowValue: nil, pageValue: "https://example.test/seite.jpg"
        ) == "https://example.test/seite.jpg")
        #expect(DownloadArtworkPlan.providerArtworkCandidate(
            rowValue: nil, pageValue: nil
        ) == nil)
    }

    /// Eine leere Zeichenkette ist auch hier keine Adresse — sonst gälte die Lücke als gefüllt und
    /// die Seite käme nie zum Zug.
    @Test("Ein leerer Zeilenwert zählt nicht als Kandidat", arguments: ["", "   ", "\n"])
    func leererZeilenwertZaehltNichtAlsKandidat(blank: String) {
        #expect(DownloadArtworkPlan.providerArtworkCandidate(
            rowValue: blank, pageValue: "https://example.test/seite.jpg"
        ) == "https://example.test/seite.jpg")
        #expect(DownloadArtworkPlan.providerArtworkCandidate(
            rowValue: blank, pageValue: blank
        ) == nil)
    }

    /// **Die Rangfolge bleibt unangetastet.** Das Anbieterbild der Seite ist ein Rückfall, kein
    /// Sieger — es tritt an derselben Stelle an wie jedes andere Anbieterbild. Liefe es
    /// versehentlich als `seriesPosterURL` ein, schlüge es den TMDB-Treffer und wäre wegen der
    /// Erste-Schreibung-gewinnt-Garantie dauerhaft das falsche Bild.
    @Test("Ein TMDB-Treffer schlägt das Anbieterbild der Seite")
    func tmdbTrefferSchlaegtSeitenkandidaten() {
        let kandidat = DownloadArtworkPlan.providerArtworkCandidate(
            rowValue: nil, pageValue: "https://example.test/seite.jpg"
        )
        #expect(DownloadArtworkPlan.posterURL(
            hasSeriesTitle: true,
            seriesPosterURL: "https://example.test/tmdb.jpg",
            channelPosterURL: nil,
            channelLogoURL: kandidat
        ) == "https://example.test/tmdb.jpg")
    }

    @Test func aBrokenLocalFileGivesWayToTheNetworkImageAndStaysOut() {
        let (datei, netz) = ("file:///plakat.jpg", "https://bild.example/plakat.jpg")
        func bild(tot: Set<String>) -> String? {
            DownloadArtworkPlan.firstUsable(local: datei, remote: netz) { tot.contains($0) }
        }

        #expect(bild(tot: []) == datei)
        #expect(bild(tot: [datei]) == netz)
        #expect(bild(tot: [netz]) == datei)
        #expect(bild(tot: [datei, netz]) == nil)
        #expect(DownloadArtworkPlan.firstUsable(local: nil, remote: " ") { _ in false } == nil)
    }
}
