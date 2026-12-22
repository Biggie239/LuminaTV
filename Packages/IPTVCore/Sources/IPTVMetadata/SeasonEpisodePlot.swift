import Foundation

/// B-628 — Titel und Beschreibung einer einzelnen Folge, zusammen mit ihrer Nummer.
///
/// B-781 hat den **Titel** ergänzt: Die Episodenliste zeigte bis dahin den Rohtitel des
/// Anbieters („DE - The Pitt (2025) (US) S01 E01"), und der einzige verlässliche Ersatz dafür
/// ist der echte Folgentitel der Quelle. Beides kommt aus derselben Staffel-Antwort und derselben
/// Zuordnung über die Folgennummer — deshalb ein Feld mehr statt eines zweiten Weges.
///
/// B-902 (F14): Das Standbild der Folge (`stillURL`) kommt aus derselben TMDB-Staffelantwort; nur
/// TMDB füllt es. Angezeigt wird es ab PR 5b, Rückfall ist das Anbieter-Folgenbild.
public struct SeasonEpisodePlot: Sendable, Equatable {
    public let seasonNumber: Int
    public let episodeNumber: Int
    /// Der Folgentitel der Quelle, oder `nil`. **Ohne jede Prüfung auf Plausibilität** (B-781):
    /// Steht dort „Folge 1", weil die Quelle für diese Sprache keinen echten Titel kennt, wird genau
    /// das gezeigt — eine Heuristik, die Titel auf „hässlich" prüft, ist ausdrücklich nicht
    /// gewollt.
    public let title: String?
    public let plot: String?
    /// B-822 (E4): der **englische** Titel beziehungsweise Text, wenn die Inhaltssprache Deutsch ist
    /// und die deutsche Seite von TMDB für diese Folge keinen hatte. Nur bei TMDB gefüllt, und
    /// nur dort, wo `title`/`plot` fehlen — er steht daneben statt darin, damit die Textregel
    /// (`PlotSelection`: Deutsch → Anbieter → Englisch) den Anbietertext vor das Englische stellen
    /// kann.
    public let fallbackTitle: String?
    public let fallbackPlot: String?
    /// Volle Adresse des TMDB-Standbilds, oder `nil`.
    public let stillURL: String?

    public init(
        seasonNumber: Int, episodeNumber: Int, title: String? = nil, plot: String?,
        fallbackTitle: String? = nil, fallbackPlot: String? = nil, stillURL: String? = nil
    ) {
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.title = title
        self.plot = plot
        self.fallbackTitle = fallbackTitle
        self.fallbackPlot = fallbackPlot
        self.stillURL = stillURL
    }
}
