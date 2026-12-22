import Foundation
import IPTVModels

/// Ein Titel der Beliebtheitsliste (B-822, PR 7; Form seit B-780) — Filme UND Serien teilen dieselbe
/// Form. Der Typ ist `Codable`: er wird unverändert in `TrendingWeekSnapshot` persistiert
/// (`TrendingListFileStore`).
///
/// Die Reihenfolge in `TrendingWeekSnapshot.movies`/`.series` IST die Rangfolge nach `score`; ein
/// eigenes `rank`-Feld wäre eine redundante zweite Quelle der Wahrheit.
public struct TrendingEntry: Sendable, Equatable, Codable {
    /// Kennung des Titels in der Quelle der Liste (TMDB: Film- bzw. Serien-Nummer; die
    /// Nummernräume von Film und Serie sind getrennt, die Liste je Art ebenfalls).
    public let id: Int
    public let title: String
    /// Zweite exakte Nadel für den Katalog-Abgleich: Anbieter führen Titel teils unter dem
    /// Originaltitel statt der lokalisierten Form.
    public let originalTitle: String?
    /// Sprachcode des Originals (B-975); `nil` auch in Dateien von vor dem Feld.
    public let originalLanguage: String?
    /// Volle Anzeige-URL, wie `TMDBDetails.posterPath`.
    public let posterPath: String?
    /// Volle Anzeige-URL, wie `TMDBDetails.backdropPath`.
    public let backdropPath: String?
    public let plot: String?
    public let year: Int?
    public let rating: String?
    /// Weitere Namen des Titels — zusätzliche exakte Nadeln für den Abgleich.
    public let aliases: [String]

    public init(
        id: Int,
        title: String,
        originalTitle: String?,
        posterPath: String?,
        backdropPath: String?,
        plot: String?,
        year: Int?,
        rating: String?,
        aliases: [String] = [],
        originalLanguage: String? = nil
    ) {
        self.id = id
        self.title = title
        self.originalTitle = originalTitle
        self.originalLanguage = originalLanguage
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.plot = plot
        self.year = year
        self.rating = rating
        self.aliases = aliases
    }
}

extension TrendingEntry {
    /// Der Listeneintrag als Treffer für **diesen** Katalogeintrag (B-975) — mit derselben Güteregel wie auf der
    /// Detailseite. Für die Bühne, solange noch keine gespeicherte Zeile vorliegt.
    public func match(
        for identity: EnrichmentIdentity, contentLanguage: MetadataContentLanguage
    ) -> TMDBMatch {
        let details = TMDBTitleDetails(
            tmdbID: id, mediaType: identity.mediaType, year: year,
            matchedTitle: TMDBTitleTranslation.translated(
                title: title, original: originalTitle, originalLanguage: originalLanguage, contentLanguage: contentLanguage
            ),
            matchedOriginalTitle: originalTitle, artworkLanguage: contentLanguage.rawValue
        )
        return TMDBMatch(details: details, quality: TMDBMatchQuality.evaluate(
            identity: identity, catalogYear: TitleSanitizer.yearHint(identity.title), details: details
        ))
    }
}

/// Der gesamte Inhalt der Beliebtheits-Datei (B-780; seit B-902 aus TMDB) — beide Listen
/// (Filme, Serien) plus die Angaben, die über ihre Gültigkeit entscheiden: `fetchedAt`
/// (Ablauf) und `contentLanguage` (die Inhaltssprache, in der die Liste geholt wurde).
public struct TrendingWeekSnapshot: Sendable, Equatable, Codable {
    public let fetchedAt: Date
    /// `MetadataContentLanguage.rawValue` (z. B. `"de-DE"`) — als Zeichenkette, damit die Datei nicht
    /// an einer künftigen Erweiterung von `MetadataContentLanguage` zerbricht.
    public let contentLanguage: String
    public let movies: [TrendingEntry]
    public let series: [TrendingEntry]

    public init(
        fetchedAt: Date, contentLanguage: String, movies: [TrendingEntry], series: [TrendingEntry]
    ) {
        self.fetchedAt = fetchedAt
        self.contentLanguage = contentLanguage
        self.movies = movies
        self.series = series
    }

    /// Standard-Gültigkeitsdauer einer Trendliste: einmal pro Woche neu holen (Nutzerentscheid
    /// 2026-10-16).
    public static let maxAge: TimeInterval = 7 * 24 * 60 * 60

    /// Wie lange eine abgelaufene Liste noch **angezeigt** werden darf (B-826, E1a: vier Wochen,
    /// also drei verpasste Wochenabrufe). Sehr alte Posterpfade können verschwinden, und
    /// „beliebt" verliert nach Wochen seinen Sinn; die Grenze hält die Abhängigkeit von einem
    /// einzigen Abruf endlich.
    public static let displayMaxAge: TimeInterval = 28 * 24 * 60 * 60

    /// **Frisch — es ist kein Neuabruf fällig** (seit B-826 gilt die Frage
    /// „darf gezeigt werden?" getrennt in `isDisplayable`).
    /// Vorher beantworteten zwei Stellen dieselbe Frage verschieden: `TrendingListFileStore.read`
    /// prüfte Alter und Sprache, der App-seitige Zwischenspeicher im Arbeitsspeicher nur die
    /// Sprache. Eine App, die lange läuft, zeigte deshalb nach dem ersten Laden unbegrenzt
    /// dieselbe Wochenliste — die Datei wurde nie wieder gelesen und kein Neuabruf angestoßen.
    ///
    /// Das Alter muss **nichtnegativ** sein: Ein `fetchedAt` in der Zukunft (falsche Gerätezeit,
    /// beschädigte Datei) darf die Liste nicht unbegrenzt gültig halten, weil eine negative
    /// Differenz sonst jeden Vergleich gegen `maxAge` besteht.
    public func isValid(
        for contentLanguage: String, now: Date = Date(), maxAge: TimeInterval = Self.maxAge
    ) -> Bool {
        guard self.contentLanguage == contentLanguage else { return false }
        return (0...maxAge).contains(now.timeIntervalSince(fetchedAt))
    }

    /// **Darf gezeigt werden** (B-826, E1): Eine abgelaufene, aber noch nicht zu alte Liste bleibt
    /// sichtbar, bis ein neuer Abruf gelingt — auch offline. Gleiche Form wie `isValid` (ein
    /// `ClosedRange`-Vergleich), damit ein Zukunfts-Zeitstempel (PR #478) beide Fragen gleich trifft.
    public func isDisplayable(
        for contentLanguage: String, now: Date = Date(),
        maxAge: TimeInterval = Self.displayMaxAge
    ) -> Bool {
        guard self.contentLanguage == contentLanguage else { return false }
        return (0...maxAge).contains(now.timeIntervalSince(fetchedAt))
    }
}
