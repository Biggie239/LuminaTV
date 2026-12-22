import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync

// **Der Ladeablauf der Anreicherung der Detailseiten — an einer Stelle** (B-822, PR 5a-4;
// Film seit B-902 PR 5a auf TMDB).
//
// Die Screens halten Zustand und Darstellung; was in welcher Reihenfolge und aus welcher Quelle
// geladen wird, steht hier, damit der Ablauf ohne Oberfläche prüfbar ist (gehostete Tests mit
// Transportzähler).
//
// **Film (TMDB):** Es gibt keinen Schalter — ob ein Schlüssel da ist, entscheidet `makeAccess`.
// Ohne Schlüssel bleibt es bei der Anbieterbasis plus allem, was lokal gespeichert ist. Basis und Treffer
// werden **nicht verschmolzen**: Der Ablauf liefert beide getrennt, den Vorrang entscheidet die Anzeige
// (`MetadataPriority`, Vorrang beim Lesen). Fehler bleiben wiederholbar.
//
// **Serien (TMDB, B-902 PR 5c):** Derselbe Ablauf wie beim Film — Basis (Panel beziehungsweise Playlist) und Treffer
// bleiben getrennt, den Vorrang entscheidet die Anzeige. Die Folgentexte einer Staffel laden über
// `TMDBEpisodePlotLoader`; auch sie kennen keinen Schalter.

/// Film-Detail (Xtream und M3U): Basis, danach Zuordnung samt reichen Angaben aus TMDB.
@MainActor
struct MovieEnrichmentFlow {
    struct Outcome {
        /// Die Anbieterbasis (Panel beziehungsweise Playlist) — unverschmolzen.
        let metadata: ItemMetadata
        /// Der TMDB-Treffer samt Güte; auch eine Teil-Zeile oder ein gespeicherter Rückfall.
        let match: TMDBMatch?
        let rich: TMDBRichDetail?
        /// `false`: kein Treffer, Teil-Zeile, fehlende reiche Angaben oder gescheiterte Vervollständigung.
        /// Ein solcher Stand gehört nicht als fertig in den Sitzungsspeicher (nächster Besuch wiederholt).
        let isComplete: Bool
    }

    /// Die Basisquelle: Panel (Xtream, im Betrieb mit lokalem Cache und Drossel davor) oder die
    /// Playlist (M3U).
    let base: any MetadataProvider
    let store: TMDBTitleStore
    let makeAccess: @Sendable () -> TMDBAccess?
    /// Das Sitzungsgedächtnis zurückgewiesener Kennungen — dasselbe wie das der Kacheln. `nil` ohne.
    let rejectionMemo: CardArtworkLoader?
    /// Der **rohe Katalogname**, unter dem die Kachel denselben Film sucht (B-753 ②).
    let catalogTitle: String
    let streamID: String
    let source: SourceSnapshot
    let contentLanguage: MetadataContentLanguage
    /// Die TMDB-Kennung **des Anbieters** aus der Katalogzeile (Listenkennung), die die Kachel kennt. Sie gilt, wenn
    /// das Panel keine liefert — sonst ginge eine vorhandene Kennung auf dem Weg zur Detailseite verloren.
    var catalogTMDBID: Int?

    /// **Derselbe Ablauf ohne Anbieter** für einen Titel, dessen Werk schon vertrauenswürdig bekannt ist (B-972, Start-Bühne):
    /// Das Panel brächte nur Kennung und Jahr für die Zuordnung, und ein träger Anbieter hielte TMDB und Wertungen auf.
    func knowing(_ match: TMDBMatch) -> MovieEnrichmentFlow {
        MovieEnrichmentFlow(
            base: KnownMovieBase(title: catalogTitle, year: match.details.year, tmdbID: match.details.tmdbID),
            store: store, makeAccess: makeAccess, rejectionMemo: rejectionMemo, catalogTitle: catalogTitle,
            streamID: streamID, source: source, contentLanguage: contentLanguage, catalogTMDBID: match.details.tmdbID
        )
    }

    /// Der Treffer, den der lokale Speicher schon kennt — ohne Panel, Zugang und Netz. Die Seite zeigt ihn
    /// gleich mit ihrem ersten Zustand (Gerätetest 2026-10-15).
    func knownMatch(providerTMDBID: Int?) async -> TMDBMatch? {
        guard let identity = await effectiveIdentity(providerTMDBID: providerTMDBID) else { return nil }
        return await TMDBEnrichment.cachedMatch(for: identity, store: store, language: contentLanguage)
    }

    /// - Parameters:
    ///   - held: der vollständige Stand aus der Sitzung, falls vorhanden — dann entfallen Panel und
    ///     TMDB ganz. Unvollständige Stände legt die Seite nie ab.
    ///   - onBase: läuft, sobald die Basis steht, **vor** dem Detailabruf (die Seite zeigt sie sofort,
    ///     mit dem Treffer, den der Speicher schon kennt).
    /// - Throws: Fehler der Basisquelle sowie `CancellationError`. Die Anreicherung wirft nie.
    func run(
        held: DetailMetadataStore.MovieState?, onBase: (ItemMetadata, TMDBMatch?) -> Void
    ) async throws -> Outcome {
        if let held {
            onBase(held.metadata, held.tmdb.match)
            return Outcome(metadata: held.metadata, match: held.tmdb.match, rich: held.tmdb.rich, isComplete: true)
        }
        let metadata = try await base.metadata(for: streamID, source: source)
        try Task.checkCancellation()
        // Identität wie bisher: roher Katalogname, Panel-Titel und -Jahr als Zusätze. Die Kennung des
        // Anbieters nur, wenn die Sitzung sie nicht schon zurückgewiesen hat.
        let identity = await effectiveIdentity(providerTMDBID: metadata.tmdbID ?? catalogTMDBID)
        let known: TMDBMatch?
        if let identity {
            known = await TMDBEnrichment.cachedMatch(
                for: identity, detailTitle: metadata.title, year: metadata.year, store: store, language: contentLanguage
            )
        } else {
            known = nil
        }
        onBase(metadata, known)
        guard let identity else { return Outcome(metadata: metadata, match: nil, rich: nil, isComplete: false) }
        let memo = rejectionMemo
        let detail = try await TMDBEnrichment.detail(
            for: identity, detailTitle: metadata.title, year: metadata.year, sourceID: source.id,
            store: store, language: contentLanguage, makeAccess: makeAccess,
            onRejectedProviderKey: { key in await memo?.noteRejectedProviderKey(key) }
        )
        try Task.checkCancellation()
        // Der endgültige Treffer kommt allein aus der Fassade: Sie führt gespeicherte Rückfälle bei Fehlern
        // ausdrücklich und liefert bei einem bestätigten Fehltreffer `nil` — der vorläufige Treffer `known`
        // (nur für `onBase`) darf eine zurückgewiesene Zeile nie wieder einsetzen.
        return Outcome(
            metadata: metadata, match: detail?.match, rich: detail?.rich, isComplete: detail?.isComplete ?? false
        )
    }

    private func effectiveIdentity(providerTMDBID: Int?) async -> EnrichmentIdentity? {
        guard let identity = EnrichmentIdentity(title: catalogTitle, mediaType: .movie, providerTMDBID: providerTMDBID)
        else { return nil }
        guard let rejectionMemo else { return identity }
        return await rejectionMemo.effectiveIdentity(identity)
    }
}

/// Die Basis eines Films, dessen Werk schon feststeht: nur Kennung und Jahr, ohne Abruf.
private struct KnownMovieBase: MetadataProvider {
    let title: String
    let year: Int?
    let tmdbID: Int

    func metadata(for streamID: String, source: SourceSnapshot) async throws -> ItemMetadata {
        ItemMetadata(
            title: title, posterURL: nil, plot: nil, year: year, rating: nil, genre: nil,
            durationSeconds: nil, tmdbID: tmdbID
        )
    }
}

/// Die Basis eines M3U-Films: Playlisten haben keine Panel-Quelle (B-421). Titel und Beschreibung
/// kommen aus dem Eintrag, Plakat und Bild liefert die Seite aus dem Playlist-Logo; eine Anbieter-
/// Kennung gibt es nicht.
struct PlaylistMovieMetadataProvider: MetadataProvider {
    let title: String
    let plot: String?

    func metadata(for streamID: String, source: SourceSnapshot) async throws -> ItemMetadata {
        ItemMetadata(
            title: title, posterURL: nil, plot: plot, year: nil, rating: nil, genre: nil,
            durationSeconds: nil, tmdbID: nil
        )
    }
}

/// Serien-Detail (Xtream und M3U): Zuordnung samt reichen Angaben aus TMDB. Die Basis (Panel, Playlist) liegt
/// bei der Seite; dieser Ablauf liefert Treffer und reiche Angaben **getrennt davon** — Vorrang beim Lesen.
@MainActor
struct SeriesEnrichmentFlow {
    struct Outcome {
        /// Der TMDB-Treffer samt Güte; auch eine Teil-Zeile oder ein gespeicherter Rückfall. `nil` bei einem
        /// bestätigten Fehltreffer (eine verworfene Nummer erscheint nie wieder).
        let match: TMDBMatch?
        let rich: TMDBRichDetail?
        /// `false`: kein Treffer, Teil-Zeile, fehlende reiche Angaben oder gescheiterte Vervollständigung.
        /// Ein solcher Stand gehört nicht als fertig in den Sitzungsspeicher (nächster Besuch wiederholt).
        let isComplete: Bool
    }

    let store: TMDBTitleStore
    let makeAccess: @Sendable () -> TMDBAccess?
    /// Das Sitzungsgedächtnis zurückgewiesener Kennungen — dasselbe wie das der Kacheln. `nil` ohne.
    let rejectionMemo: CardArtworkLoader?
    /// Der **rohe Katalogname**, unter dem die Kachel dieselbe Serie sucht (B-753 ②) — die Identität.
    let catalogTitle: String
    /// Panel-Titel und -Jahr (Xtream), falls vom Katalognamen verschieden; M3U kennt beides nicht.
    var detailTitle: String?
    var detailYear: Int?
    /// Die TMDB-Kennung **des Anbieters**: Panel-Kennung, sonst die Listenkennung der Kachel — sonst ginge eine
    /// vorhandene Kennung auf dem Weg zur Detailseite verloren. M3U hat keine.
    var providerTMDBID: Int?
    let sourceID: UUID?
    let contentLanguage: MetadataContentLanguage

    /// Der Treffer, den der lokale Speicher schon kennt — ohne Zugang und Netz. Die Seite zeigt ihn gleich mit ihrem
    /// ersten sichtbaren Zustand, damit ein bekanntes Bild nicht erst nach dem Anbieterbild erscheint.
    func knownMatch() async -> TMDBMatch? {
        guard let identity = await effectiveIdentity() else { return nil }
        return await TMDBEnrichment.cachedMatch(
            for: identity, detailTitle: detailTitle, year: detailYear, store: store, language: contentLanguage
        )
    }

    /// - Parameter held: der vollständige Stand aus der Sitzung, falls vorhanden — dann entfällt jede Anfrage.
    /// - Throws: nur `CancellationError`. Die Anreicherung wirft sonst nie.
    func run(held: SeriesTMDBState?) async throws -> Outcome {
        if let held {
            return Outcome(match: held.match, rich: held.rich, isComplete: true)
        }
        // Die Kennung nur, wenn die Sitzung sie nicht schon zurückgewiesen hat.
        guard let identity = await effectiveIdentity() else { return Outcome(match: nil, rich: nil, isComplete: false) }
        let memo = rejectionMemo
        let detail = try await TMDBEnrichment.detail(
            for: identity, detailTitle: detailTitle, year: detailYear, sourceID: sourceID,
            store: store, language: contentLanguage, makeAccess: makeAccess,
            onRejectedProviderKey: { key in await memo?.noteRejectedProviderKey(key) }
        )
        try Task.checkCancellation()
        // Der endgültige Treffer kommt allein aus der Fassade (Rückfälle bei Fehlern führt sie ausdrücklich,
        // ein bestätigter Fehltreffer ist `nil`) — kein zweiter Blick in den Speicher an dieser Stelle.
        return Outcome(match: detail?.match, rich: detail?.rich, isComplete: detail?.isComplete ?? false)
    }

    private func effectiveIdentity() async -> EnrichmentIdentity? {
        guard let identity = EnrichmentIdentity(title: catalogTitle, mediaType: .tv, providerTMDBID: providerTMDBID)
        else { return nil }
        guard let rejectionMemo else { return identity }
        return await rejectionMemo.effectiveIdentity(identity)
    }
}

/// Die Folgentexte einer Staffel (beide Serien-Detailseiten): der Lader aus dem Paket. Kein Lese-Tor — ohne
/// Zugangsmittel liefert der Speicher trotzdem, was er hat. Die Werknummer ist die **TMDB-Nummer der Serie**.
struct EpisodePlotFlow {
    let store: TMDBTitleStore
    let makeAccess: @Sendable () -> TMDBAccess?
    let contentLanguage: MetadataContentLanguage

    /// - Returns: `nil` heißt „gerade nicht zu haben“.
    /// - Throws: nur `CancellationError`.
    func plots(tmdbID: Int, season: Int) async throws -> [SeasonEpisodePlot]? {
        try await TMDBEpisodePlotLoader(store: store, makeAccess: makeAccess, contentLanguage: contentLanguage)
            .plots(tmdbID: tmdbID, season: season)
    }
}
