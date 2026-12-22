import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVPlayerSession
import IPTVProviders
import IPTVSync

/// Anreicherung der Film-Detailseite — herausgezogen, weil `MovieDetailScreen.swift` an der Längengrenze
/// des Projekts liegt. Dieselbe Aufteilung wie `+Downloads` und `+PlayerOverlay`. Den Ladeablauf selbst
/// trägt `MovieEnrichmentFlow`; was die Seite zeigt, entscheidet `MetadataPriority` (B-902 PR 5a).
extension MovieDetailScreen {
    /// Die Inhaltssprache der Seite. Titel und Genre gelten nur, wenn die gespeicherte Zeile in dieser
    /// Sprache geholt wurde; sie steckt deshalb in Sitzungsschlüssel und Ladeauslöser.
    var contentLanguage: MetadataContentLanguage { .current }

    /// Der Ladeablauf dieses Besuchs. M3U-Filme haben keine Panel-Quelle (B-421) und lesen ihre Basis aus
    /// dem Playlist-Eintrag. `item.title` ist bewusst der ROHE Katalogname, aus dem die Kachel ihre Identität
    /// bildet (B-753). Das Gedächtnis zurückgewiesener Kennungen teilt sich die Seite mit den Kacheln.
    func makeMovieFlow() -> MovieEnrichmentFlow {
        let base: any MetadataProvider = source.kind == .xtream
            ? CachedProviderDetailProvider(
                // B-822 PR 4: Anbieter-Beschreibung lokal gecacht (30 Tage) und gedrosselt.
                base: Self.sharedBaseProvider,
                cache: ProviderDetailCache.make(modelContainer: modelContext.container),
                throttle: Self.sharedProviderDetailThrottle
            )
            : PlaylistMovieMetadataProvider(title: item.title, plot: item.plot)
        return MovieEnrichmentFlow(
            base: base,
            store: TMDBTitleStore.make(modelContainer: modelContext.container),
            makeAccess: makeTMDBAccess,
            rejectionMemo: artworkLoaderProvider.loader,
            catalogTitle: item.title, streamID: item.streamID, source: source, contentLanguage: contentLanguage,
            catalogTMDBID: listTMDBID
        )
    }

    // MARK: - Anzeige: eine Auswertung

    /// **Alle sichtbaren Werte in einem Zug** (`MovieDetailDisplay`) — iOS und tvOS lesen dieselbe Auswertung.
    var movieDisplay: MovieDetailDisplay {
        MovieDetailDisplay(
            itemTitle: item.title, fallbackLogoURL: fallbackLogoURL, metadata: metadata,
            storedProviderBackdropURL: knownBackdrop.owner == item.id ? knownBackdrop.providerBackdrop : nil,
            match: currentTMDB?.match, rich: currentTMDB?.rich, contentLanguage: contentLanguage
        )
    }

    var movieFields: MetadataPriority.Fields { movieDisplay.fields }

    func moviePosterURL(for display: MovieDetailDisplay) -> String? {
        let store = artworkLoaderProvider.sharedArtworkStore
        return display.posterURL(isUnavailable: { store.isPosterUnavailable($0) })
    }

    // MARK: - Rückweg zur Kachel und lokale Lesung

    /// B-756: Der Besuch hat die Anreicherung gefüllt — die Kachel soll das sofort sehen. Hier statt an den
    /// Aufrufstellen, weil BEIDE Wege (Xtream und M3U) durch diese Funktion laufen. `item.title` ist
    /// bewusst der ROHE Katalogname, aus dem die Kachel ihre Identität bildet (B-753). Mit Kennung lädt
    /// der Speicher beide Identitäten nach (Name und Name plus Kennung).
    ///
    /// - Parameters:
    ///   - providerTMDBID: die Kennung **des Anbieters** (oder `nil`).
    ///   - generation: der Katalogstand beim Start des Ladelaufs.
    func refreshTile(providerTMDBID: Int?, generation: Int) async {
        let store = artworkLoaderProvider.sharedArtworkStore
        // B-975: Die Bühnen übernehmen den Titel, den diese Seite jetzt zeigt.
        store.noteDetailTitle(movieDisplay.heroTitle, showing: tmdbState, for: CatalogEntryKey(
            sourceID: source.id, kind: .vod, entryID: item.streamID, catalogTitle: item.title
        ), generation: generation)
        await store.reloadFromEnrichment(
            title: item.title, mediaType: .movie, listTMDBID: listTMDBID, detailTMDBID: providerTMDBID
        )
    }

    /// Gerätetest 2026-10-15: Eine bereits gespeicherte Zeile und das gespeicherte Anbieter-Querbild stehen
    /// gleich, noch vor dem Panel-Aufruf. Rein lokal, ohne Zugang und Netz; erst die beendete Lesung gibt
    /// die Fläche frei.
    func loadKnownBackdrop(using flow: MovieEnrichmentFlow) async {
        let known = await flow.knownMatch(providerTMDBID: listTMDBID)
        // B-889: Das gespeicherte Anbieter-Querbild (Xtream) liegt ebenfalls lokal bereit.
        var providerBackdrop: String?
        if source.kind == .xtream {
            providerBackdrop = await ProviderDetailCache.make(modelContainer: modelContext.container)
                .knownBackdropURL(sourceID: source.id, streamID: item.streamID)
        }
        guard !Task.isCancelled else { return }
        tmdbState = MovieTMDBState.adopting(known, over: tmdbState)
        rebindRatings()
        // Das Bild selbst entscheidet `movieFields`; der Zustand hält nur „gelesen" und die Anbieter-Szene.
        knownBackdrop = knownBackdrop.finishingRead(url: nil, providerBackdrop: providerBackdrop, for: item.id)
    }
}

/// **Was die Film-Detailseite zeigt — als reiner Wert** (B-902 PR 5a), damit die Verdrahtung an der sichtbaren
/// Ausgabe prüfbar ist (gehostete Tests mit widersprüchlichen Anbieter- und TMDB-Daten) und iOS und tvOS
/// nicht auseinanderlaufen. Basis und Treffer bleiben getrennt; `MetadataPriority.fields` wertet **einmal**
/// aus. Der TMDB-Titel ist nur Anzeige — `PlayableItem`, Downloads, Favoriten und Fortschritt behalten den
/// Anbieter-Titel des Eintrags.
struct MovieDetailDisplay {
    let fields: MetadataPriority.Fields
    private let metadata: ItemMetadata?
    private let fallbackLogoURL: String?
    private let itemTitle: String
    /// Alle bekannten Anbieter-Querbilder (Panel, gespeicherter Stand) — als weitere Szenenbild-Kandidaten.
    private let providerScenes: [String]

    init(
        itemTitle: String, fallbackLogoURL: String?, metadata: ItemMetadata?, storedProviderBackdropURL: String? = nil,
        match: TMDBMatch?, rich: TMDBRichDetail?, contentLanguage: MetadataContentLanguage
    ) {
        self.itemTitle = itemTitle
        self.fallbackLogoURL = fallbackLogoURL
        self.metadata = metadata
        providerScenes = [metadata?.providerBackdropURL, storedProviderBackdropURL].compactMap { $0 }
        let provider = MetadataPriority.ProviderValues(
            // B-975: der Katalogname, nicht der Panel-Titel — sonst wichen Detailseite und Bühne voneinander ab.
            title: itemTitle,
            posterURL: metadata?.posterURL ?? fallbackLogoURL,
            backdropURL: [metadata?.providerBackdropURL, storedProviderBackdropURL]
                .lazy.compactMap { DisplayArtworkPriority.usable($0) }.first,
            plot: metadata?.plot,
            year: metadata?.year,
            genre: metadata?.genre,
            runtimeSeconds: metadata?.durationSeconds,
            cast: metadata?.cast,
            director: metadata?.director,
            rating: metadata?.rating
        )
        fields = MetadataPriority.fields(enriched: match, rich: rich, provider: provider, contentLanguage: contentLanguage)
    }

    /// Der Titel für die Anzeige (Navigationsleiste und iOS-Hero).
    var title: String { fields.title ?? itemTitle }
    /// Derselbe bereinigte Titel wie im iOS-Kopf (`DetailHeroTitle.display`): ohne Sprachpräfix wie
    /// „DE - “, Qualitäts- und Herkunftsmarken (B-841) — der Wert für das tvOS-Layout.
    var heroTitle: String { DetailHeroTitle.display(title) }
    /// Die Wertung als Abzeichen-Text (`PosterRatingBadge`), `nil` heißt keine.
    var ratingText: String? { PosterRatingBadge.text(for: fields.rating) }
    /// Drehbuch als Liste für `CrewLine` und tvOS-Layout (die Wertliste steckt schon kommagetrennt in einem Eintrag).
    var writers: [String] { fields.writer.map { [$0] } ?? [] }

    /// Das Hero-Bild: das erste **verfügbare** Szenenbild in Gütereihenfolge, danach die Plakate (Detailplakat
    /// nach Güte, Anbieter-/Playlist-Bild). Tote Adressen (B-753) fallen je Kandidat aus — nicht erst nach der
    /// Vorrangentscheidung, sonst verdrängte ein totes Vorzugsbild ein brauchbares Ersatzbild.
    func heroBackdropURL(isUnavailable: (String) -> Bool) -> String? {
        firstAvailable(fields.backdropCandidates + providerScenes + posterCandidates, isUnavailable: isUnavailable)
    }

    /// Das Szenenbild des Detailkopfs auf iPhone und iPad: nur echte Szenenbilder in Gütereihenfolge, **nie**
    /// ein Plakat oder Logo (B-898 R5a) — der Kopf stellt ein Plakat eingepasst statt beschnitten dar.
    func sceneURL(isUnavailable: (String) -> Bool) -> String? {
        firstAvailable(fields.backdropCandidates + providerScenes, isUnavailable: isUnavailable)
    }

    /// Das Detailplakat: das erste verfügbare Plakat in Gütereihenfolge — nie ein Szenenbild.
    func posterURL(isUnavailable: (String) -> Bool) -> String? {
        firstAvailable(posterCandidates, isUnavailable: isUnavailable)
    }

    /// Plakat-Kandidaten in Gütereihenfolge, dahinter die Anbieterbilder als letzter Rückfall. Die Hochkantflächen
    /// (Plakat, Player) bekommen nur diese Liste, nie ein Szenenbild.
    var posterCandidates: [String] {
        fields.posterCandidates + [metadata?.posterURL, fallbackLogoURL].compactMap { $0 }
    }

    /// Der Kontext für den Player — mit denselben **verfügbarkeitsgeprüften** Kandidaten wie die Detailseite
    /// (ein als tot gemeldetes Vorzugsplakat darf nicht bis in den Player durchreichen). Die Hochkantfläche
    /// bekommt ausschließlich Plakat-Kandidaten (B-668); die tvOS-Filminfo behält ihren Rückfall auf ein
    /// Szenenbild, wenn kein Plakat verfügbar ist. `liveZap` bleibt `nil`.
    func overlayContext(isUnavailable: (String) -> Bool) -> PlayerOverlayContext {
        let portrait = posterURL(isUnavailable: isUnavailable)
        return PlayerOverlayContext(
            posterURL: portrait ?? firstAvailable(fields.backdropCandidates + providerScenes, isUnavailable: isUnavailable),
            portraitPosterURL: portrait,
            categoryLabel: fields.genre,
            summary: fields.plot
        )
    }

    private func firstAvailable(_ candidates: [String], isUnavailable: (String) -> Bool) -> String? {
        candidates.lazy.compactMap { DisplayArtworkPriority.usable($0) }.first { !isUnavailable($0) }
    }
}
