import Foundation

/// B-628 — die Zuordnung „welcher TMDB-Text gehört zu welcher Folge des Anbieters".
///
/// **Ausschließlich über Staffel- und Folgennummer, ohne jede Heuristik.** Bei M3U stammen diese
/// Nummern aus dem `SxxExx`-Marker des Folgennamens (B-425); wo kein Marker erkennbar ist, zeigt
/// die Detailseite eine flache Liste — solche Folgen bleiben ohne Text. Über die Position zu
/// raten wäre naheliegend und falsch: Die Reihenfolge des Anbieters ist nicht verlässlich, und
/// ein Text an der falschen Folge ist schlimmer als gar keiner (er verrät womöglich die Handlung
/// einer Folge, die man noch nicht gesehen hat).
///
/// Rein und ohne Zustand: Der Aufrufer baut den Index aus dem, was er gerade hat, und wirft ihn
/// weg. Es gibt nichts, was veralten könnte.
public struct EpisodePlotIndex: Sendable, Equatable {
    /// Die Staffel, zu der dieser Index gehört. **Er wird beim Lesen geprüft:** Beim
    /// Staffelwechsel steht der alte Index noch, während der neue geladen wird — ohne diese
    /// Prüfung zeigte Folge 1 der neuen Staffel für die Dauer des Ladens den Text von Folge 1
    /// der ALTEN. Genau der Schaden, den die Nummern-Zuordnung verhindern soll: ein Text an der
    /// falschen Folge. Die Prüfung sitzt deshalb am Lesen, nicht an einer Aufräum-Reihenfolge.
    public let season: Int?
    private let plotsByEpisodeNumber: [Int: String]
    /// B-781: Die Folgentitel, nach derselben Nummer und mit derselben Staffelprüfung wie die
    /// Beschreibungen. Ein Titel an der falschen Folge wäre kein kleinerer Schaden als ein Text
    /// an der falschen Folge — er behauptete schlicht eine andere Folge.
    private let titlesByEpisodeNumber: [Int: String]
    /// B-822 (E4): der englische Rückfall der Beschreibung — nur dort, wo die Inhaltssprache keinen
    /// hatte. Eigene Zuordnung statt Vermischung mit `plotsByEpisodeNumber`: Die Textregel stellt den
    /// Anbietertext vor das Englische.
    private let fallbackPlotsByEpisodeNumber: [Int: String]
    /// B-902 PR 5b (F14): das TMDB-Standbild je Folge, nach derselben Nummer und mit derselben Staffelprüfung.
    private let stillsByEpisodeNumber: [Int: String]

    /// Aus einem Staffel-Abruf oder aus dem Zwischenspeicher — beide liefern dieselbe Liste.
    public init(_ episodes: [SeasonEpisodePlot], season: Int?) {
        var plots: [Int: String] = [:]
        var titles: [Int: String] = [:]
        var fallbackPlots: [Int: String] = [:]
        var stills: [Int: String] = [:]
        for entry in episodes where entry.seasonNumber == season {
            if let plot = Self.nonEmpty(entry.plot) { plots[entry.episodeNumber] = plot }
            // Ein Titel hat keinen Anbieter-Gegenspieler (B-781: der Rohtitel scheidet aus) — der
            // englische Rückfall steht deshalb direkt an der Stelle des fehlenden Titels.
            if let title = Self.nonEmpty(entry.title) ?? Self.nonEmpty(entry.fallbackTitle) {
                titles[entry.episodeNumber] = title
            }
            if let fallback = Self.nonEmpty(entry.fallbackPlot) { fallbackPlots[entry.episodeNumber] = fallback }
            if let still = Self.nonEmpty(entry.stillURL) { stills[entry.episodeNumber] = still }
        }
        self.season = season
        self.plotsByEpisodeNumber = plots
        self.titlesByEpisodeNumber = titles
        self.fallbackPlotsByEpisodeNumber = fallbackPlots
        self.stillsByEpisodeNumber = stills
    }

    public static let empty = EpisodePlotIndex([], season: nil)

    /// Leer heißt: weder Titel noch Beschreibungen noch Bilder.
    public var isEmpty: Bool {
        plotsByEpisodeNumber.isEmpty && titlesByEpisodeNumber.isEmpty && fallbackPlotsByEpisodeNumber.isEmpty
            && stillsByEpisodeNumber.isEmpty
    }

    /// Das TMDB-Standbild zu einer Folge — `nil` unter denselben Bedingungen wie beim Text (Nummer fehlt, andere
    /// Staffel, TMDB hat keines). Welches Bild die Zeile zeigt, entscheidet `EpisodeImageChoice`.
    public func still(forEpisode episodeNumber: Int?, inSeason seasonNumber: Int?) -> String? {
        guard matches(episodeNumber: episodeNumber, seasonNumber: seasonNumber) else { return nil }
        return episodeNumber.flatMap { stillsByEpisodeNumber[$0] }
    }

    /// Der Text zu einer Folge — `nil`, wenn die Nummer fehlt (nicht erkennbarer Folgenname), die
    /// Folge zu einer anderen Staffel gehört, oder TMDB zu dieser Nummer nichts hat.
    public func plot(forEpisode episodeNumber: Int?, inSeason seasonNumber: Int?) -> String? {
        guard matches(episodeNumber: episodeNumber, seasonNumber: seasonNumber) else { return nil }
        return episodeNumber.flatMap { plotsByEpisodeNumber[$0] }
    }

    /// **Der Text, den die Folge zeigt** (B-822): Deutsch → Anbietertext → Englisch, Englisch →
    /// Anbietertext — die Regel des Titels (`PlotSelection`), auf die Folge angewendet. Der
    /// englische Rückfall steht damit hinter dem Anbietertext, nicht davor.
    ///
    /// **Nach Güte (B-902 PR 5c, Plan 5.2):** Bei einer **schwachen** Serienzuordnung steht ein vorhandener
    /// Anbietertext **vor** TMDB — der TMDB-Text könnte zu einem anderen Werk gehören und verriete
    /// womöglich die Handlung einer fremden Folge. TMDB füllt dann nur die Lücke. Ohne Angabe gilt die
    /// Zuordnung als vertrauenswürdig (Regel oben).
    public func displayPlot(
        forEpisode episodeNumber: Int?, inSeason seasonNumber: Int?, providerText: String?,
        contentLanguage: MetadataContentLanguage = .current,
        quality: TMDBMatchQuality = .trusted
    ) -> String? {
        if quality == .weak, let provider = Self.nonBlank(providerText) { return provider }
        let primary = plot(forEpisode: episodeNumber, inSeason: seasonNumber)
        let fallback = fallbackPlot(forEpisode: episodeNumber, inSeason: seasonNumber)
        let texts: [PlotSelection.Language: String?] = switch contentLanguage {
        case .german: [.deu: primary, .eng: fallback]
        case .english: [.eng: primary]
        }
        return PlotSelection.select(
            contentLanguage: contentLanguage, tmdbTexts: texts.compactMapValues { $0 }, providerText: providerText
        )
    }

    /// Der englische Rückfalltext zu einer Folge (B-822, E4) — `nil` unter denselben Bedingungen wie
    /// beim Text. Der Aufrufer reicht ihn als `.eng` an `PlotSelection`.
    public func fallbackPlot(forEpisode episodeNumber: Int?, inSeason seasonNumber: Int?) -> String? {
        guard matches(episodeNumber: episodeNumber, seasonNumber: seasonNumber) else { return nil }
        return episodeNumber.flatMap { fallbackPlotsByEpisodeNumber[$0] }
    }

    /// Der Titel zu einer Folge — `nil` unter denselben Bedingungen wie beim Text. Der Aufrufer
    /// zeigt dann „Folge N" (B-781); der Rohtitel des Anbieters kommt nicht mehr in Frage.
    public func title(forEpisode episodeNumber: Int?, inSeason seasonNumber: Int?) -> String? {
        guard matches(episodeNumber: episodeNumber, seasonNumber: seasonNumber) else { return nil }
        return episodeNumber.flatMap { titlesByEpisodeNumber[$0] }
    }

    private static func nonBlank(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    private func matches(episodeNumber: Int?, seasonNumber: Int?) -> Bool {
        guard episodeNumber != nil, let seasonNumber else { return false }
        return seasonNumber == season
    }
}
