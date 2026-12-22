import Foundation

/// Der Lade-Ablauf für die Folgen-Texte **einer Staffel** bei TMDB (B-902 PR 5c) — Nachfolger des früheren
/// TheTVDB-Laders: erst der Speicher, sonst der Abruf, dessen Ergebnis deuten, speichern.
/// Der Typ hält keinen Zustand.
///
/// **Der Abruf ist je Staffel, die Zeile auch.** TMDB liefert die Folgen einer Staffel in **einer**
/// Antwort (`/3/tv/{id}/season/{n}`) — anders als das frühere TheTVDB, das die Serie seitenweise lieferte. Ein
/// Abruf füllt deshalb genau eine Zeile (`TMDBTitleStore+Episodes`).
///
/// **Anfragen je kalter Staffel:**
/// - Inhaltssprache Deutsch, alle Folgen mit Titel **und** Beschreibung: **1**.
/// - Inhaltssprache Deutsch, mindestens ein Text fehlt: **2** — der zweite Abruf holt die englische
///   Fassung und legt sie je Folge **neben** den deutschen Text (`fallbackTitle`, `fallbackPlot`),
///   nur dort, wo der deutsche fehlt (E4).
/// - Inhaltssprache Englisch: **1**, nie ein zweiter.
/// - Warm: **0**.
///
/// Scheitert nur der zweite Abruf, ist das deutsche Ergebnis brauchbar und wird geliefert, aber **nicht
/// gespeichert** — der nächste Besuch holt beides erneut.
public struct TMDBEpisodePlotLoader: Sendable {
    private let store: TMDBTitleStore
    /// Der Zugang entsteht **erst bei Bedarf**: Ein Speicher, der einen Schlüssel voraussetzt, ist keiner.
    private let makeAccess: @Sendable () -> TMDBAccess?
    private let contentLanguage: MetadataContentLanguage

    public init(
        store: TMDBTitleStore,
        makeAccess: @escaping @Sendable () -> TMDBAccess?,
        contentLanguage: MetadataContentLanguage = .current
    ) {
        self.store = store
        self.makeAccess = makeAccess
        self.contentLanguage = contentLanguage
    }

    /// Titel, Beschreibungen und Standbilder einer Staffel.
    ///
    /// - Returns: `nil` heißt **„gerade nicht zu haben"**; eine (auch leere) Liste heißt „das ist der
    ///   Stand" und darf gezeigt werden.
    /// - Throws: nur `CancellationError`. Ein Abbruch bleibt ein Abbruch und wird nicht zu `nil`.
    ///
    /// - **Speicher hat etwas** (auch Leeres) → das ist der Stand, ohne Zugang und Netz.
    /// - **TMDB kennt die Staffel nicht** (404) → ein leerer Stand, gespeichert: eine endgültige Antwort,
    ///   keine gescheiterte Anfrage (Anbieter zählen Staffeln oft anders).
    /// - **Alles andere schiefgegangen** (Netz, Drosselung, 401, unlesbar) → `nil`, nichts gespeichert.
    /// - **Kein Zugang** → `nil`, aber erst **nach** dem Blick in den Speicher.
    public func plots(tmdbID: Int, season: Int) async throws -> [SeasonEpisodePlot]? {
        if let cached = try? await store.cachedEpisodePlots(
            tmdbID: tmdbID, season: season, contentLanguage: contentLanguage
        ) {
            return cached
        }
        try Task.checkCancellation()
        guard let access = makeAccess() else { return nil }
        let primary = access.withLanguage(contentLanguage)

        var fetched: [SeasonEpisodePlot]
        do {
            fetched = try await primary.perform { try await $0.season(tvID: tmdbID, season: season) }
        } catch TMDBError.notFound {
            // Endgültige Antwort: leere Staffel, gespeichert; der nächste Besuch fragt nicht erneut.
            try await persist([], tmdbID: tmdbID, season: season)
            return []
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }

        let isComplete: Bool
        (fetched, isComplete) = try await applyingFallbackIfNeeded(fetched, tmdbID: tmdbID, season: season, access: access)

        try Task.checkCancellation()
        // E4: Ein misslungener Rückfall lässt das deutsche Ergebnis stehen, schreibt aber nichts.
        guard isComplete else { return fetched }
        try await persist(fetched, tmdbID: tmdbID, season: season)
        return fetched
    }

    /// E4: Fehlt auf der deutschen Seite ein Text, kommt der englische Rückfall dazu. `isComplete` ist
    /// `false`, wenn er nötig war, sich aber nicht holen ließ; ein Abbruch wird weitergereicht.
    private func applyingFallbackIfNeeded(
        _ fetched: [SeasonEpisodePlot], tmdbID: Int, season: Int, access: TMDBAccess
    ) async throws -> (plots: [SeasonEpisodePlot], isComplete: Bool) {
        guard contentLanguage == .german, fetched.contains(where: Self.lacksText) else { return (fetched, true) }
        do {
            let english = try await access.withLanguage(.english).perform {
                try await $0.season(tvID: tmdbID, season: season)
            }
            return (Self.merging(german: fetched, english: english), true)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return (fetched, false)
        }
    }

    /// Schreibt die Staffel. Ein Abbruch bleibt ein Abbruch; gewöhnliche Schreibfehler sind kein Grund,
    /// den frisch geladenen Stand zu verwerfen (er wird nur beim nächsten Besuch erneut geholt).
    private func persist(_ plots: [SeasonEpisodePlot], tmdbID: Int, season: Int) async throws {
        try Task.checkCancellation()
        do {
            try await store.storeEpisodePlots(plots, tmdbID: tmdbID, season: season, contentLanguage: contentLanguage)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return
        }
    }

    /// Fehlt dieser Folge Titel oder Beschreibung (leer zählt als fehlend)?
    private static func lacksText(_ episode: SeasonEpisodePlot) -> Bool {
        isBlank(episode.title) || isBlank(episode.plot)
    }

    private static func isBlank(_ text: String?) -> Bool {
        text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true
    }

    /// Ergänzt jede Folge um die englischen Texte — **nur** dort, wo der deutsche fehlt. Zugeordnet wird
    /// über die Folgennummer (die Staffel ist dieselbe), kein Raten über die Position. Das Standbild
    /// ist sprachneutral: fehlt es der deutschen Antwort, darf das englische einspringen.
    private static func merging(german: [SeasonEpisodePlot], english: [SeasonEpisodePlot]) -> [SeasonEpisodePlot] {
        let byNumber = Dictionary(english.map { ($0.episodeNumber, $0) }, uniquingKeysWith: { first, _ in first })
        return german.map { episode in
            guard let other = byNumber[episode.episodeNumber] else { return episode }
            return SeasonEpisodePlot(
                seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber,
                title: episode.title, plot: episode.plot,
                fallbackTitle: isBlank(episode.title) && !isBlank(other.title) ? other.title : nil,
                fallbackPlot: isBlank(episode.plot) && !isBlank(other.plot) ? other.plot : nil,
                stillURL: episode.stillURL ?? other.stillURL
            )
        }
    }
}
