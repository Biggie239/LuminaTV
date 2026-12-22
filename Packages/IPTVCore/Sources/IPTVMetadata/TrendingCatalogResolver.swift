import Foundation
import SwiftData
import IPTVSync

/// Verbindet die Beliebtheitsliste mit dem Katalog-Abgleich (`TrendingCatalogMatcher`, IPTVSync) zu
/// EINEM Aufruf je STAPEL Einträge (B-780; seit B-902 PR 6 mit den TMDB-Wochenlisten).
///
/// **Reihenfolge des Abgleichs:** Zuerst die **exakte Anbieter-Kennung** — trägt eine Katalogzeile
/// (`CachedChannel.providerTMDBID`) die TMDB-Nummer des Eintrags, ist sie der Treffer, auch ohne
/// Jahr und ohne gleichen Titel. Gibt es keine solche Zeile, entscheidet die Titelregel: Nadelmenge
/// aus dem lokalen Titel, dem Originaltitel und etwaigen Aliassen — alle exakt, kein unscharfer
/// Vergleich; Filme brauchen zusätzlich das Jahr (±1). **Keine Übersetzungs-Nachholaufrufe:** ein
/// Titel, der im Katalog nur unter einem abweichenden Verleihtitel steht, ist eine Lücke.
///
/// `resolveMovies`/`resolveSeries` reichen die gebauten Einträge an genau EINEN
/// `TrendingCatalogMatcher`-Aufruf durch — der scannt dafür selbst nur einmal je
/// (Quelle, Art, Generation).
public struct TrendingCatalogResolver: Sendable {
    private let modelContainer: ModelContainer

    /// Der Katalog-Scan läuft über `TrendingCatalogMatcher.resolve…OffCallerExecutor`: Er erzeugt
    /// seinen Matcher selbst, abseits des Hauptakteurs — deshalb bekommt der Resolver den Container
    /// und keine Matcher-Instanz.
    public init(modelContainer: ModelContainer) {
        self.modelContainer = modelContainer
    }

    /// Löst einen STAPEL Filme gegen EINE Quelle auf — ein Matcher-Aufruf, der selbst nur einmal scannt.
    public func resolveMovies(entries: [TrendingEntry], sourceID: UUID) async throws -> [TrendingResolution] {
        guard !entries.isEmpty else { return [] }
        let movieEntries = entries.map(Self.buildMovieEntry)
        return try await TrendingCatalogMatcher.resolveMoviesOffCallerExecutor(
            modelContainer: modelContainer, entries: movieEntries, sourceID: sourceID
        )
    }

    /// Löst einen STAPEL Serien gegen EINE Quelle auf — ein Matcher-Aufruf, der selbst nur einmal scannt.
    public func resolveSeries(entries: [TrendingEntry], sourceID: UUID) async throws -> [TrendingResolution] {
        guard !entries.isEmpty else { return [] }
        let seriesEntries = entries.map(Self.buildSeriesEntry)
        return try await TrendingCatalogMatcher.resolveSeriesOffCallerExecutor(
            modelContainer: modelContainer, entries: seriesEntries, sourceID: sourceID
        )
    }
}

// MARK: - Reine Nadel-Bildung (testbar ohne Aktor, Muster `AutoRefreshPolicy`)

extension TrendingCatalogResolver {
    static func buildMovieEntry(entry: TrendingEntry) -> TrendingCatalogMatcher.MovieEntry {
        TrendingCatalogMatcher.MovieEntry(
            needles: needles(entry: entry), expectedYear: entry.year, aliasYearFallback: nil,
            providerTMDBID: entry.id
        )
    }

    static func buildSeriesEntry(entry: TrendingEntry) -> TrendingCatalogMatcher.SeriesEntry {
        TrendingCatalogMatcher.SeriesEntry(needles: needles(entry: entry), providerTMDBID: entry.id)
    }

    /// Primärname, Originaltitel und Aliasse zählen gleichermaßen.
    private static func needles(entry: TrendingEntry) -> Set<TrendingMatchRule.Needle> {
        let names = [entry.title] + (entry.originalTitle.map { [$0] } ?? []) + entry.aliases
        return Set(names.compactMap { TrendingMatchRule.Needle(rawTitle: $0) })
    }
}
