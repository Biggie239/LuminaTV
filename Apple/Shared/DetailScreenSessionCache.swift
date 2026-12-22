import SwiftUI
import IPTVMetadata
import IPTVProviders

// **Die Wiederverwendung eines Detail-Standes, an einer Stelle** (B-709).
//
// Beide Detailseiten stellen dieselben zwei Fragen: „Habe ich das schon?" und „Darf ich das
// behalten?". Sie stehen hier statt zweimal im jeweiligen Ladelauf — und halten zugleich die
// Bildschirm-Dateien unter dem Längen-Gate des Projekts.
//
// Was NICHT wiederverwendet wird: Wiedergabe-Fortschritt und Download-Zustand. Beide sind lokal
// und billig (B-711: 0 ms) und müssen aktuell sein; sie werden bei jedem Öffnen frisch gelesen.

/// Die Identität der Anreicherung für Sitzungsschlüssel und Ladeauslöser aller drei Detail-Screens (Film, Xtream-
/// und M3U-Serie). **Seit B-902 PR 5c nur noch TMDB** — der frühere TheTVDB-Abdruck (Token-Generation, Opt-in)
/// hatte keinen Leser mehr und ist entfernt.
enum DetailSessionIdentity {}

extension DetailSessionIdentity {
    /// Abdruck des aktuell hinterlegten TMDB-Schlüssels; ohne Schlüssel ein fester Wert. Nie der Schlüssel selbst
    /// (SHA-256-Kurzform, ADR 0002).
    static func tmdbCredentialFingerprint(
        resolveKey: () -> ResolvedTMDBKey? = { TMDBKeyConfiguration.resolvedKey() }
    ) -> String {
        resolveKey()?.fingerprint ?? "kein-schluessel"
    }

    /// Auslöse-Identität der Ladeläufe: Schlüssel-Generation und **Inhaltssprache**. Titel und Genre
    /// liegen bei TMDB nur in der Abrufsprache vor; ein Stand in der falschen Sprache darf nie wiederverwendet
    /// werden (Plan 10.4).
    static func tmdbEnrichmentFingerprint(keyGeneration: Int, contentLanguage: MetadataContentLanguage) -> String {
        "tmdb\(keyGeneration)|\(contentLanguage.rawValue)"
    }

    /// Richtlinien-Anteil des Sitzungsschlüssels (`DetailSessionKey.policyFingerprint`) aller Detail-Screens.
    static func tmdbPolicyFingerprint(
        keyGeneration: Int, contentLanguage: MetadataContentLanguage,
        resolveKey: () -> ResolvedTMDBKey? = { TMDBKeyConfiguration.resolvedKey() }
    ) -> String {
        let enrichment = tmdbEnrichmentFingerprint(keyGeneration: keyGeneration, contentLanguage: contentLanguage)
        return "\(enrichment)-\(tmdbCredentialFingerprint(resolveKey: resolveKey))"
    }
}

// MARK: - Film

extension MovieDetailScreen {
    /// Identität des gehaltenen Standes. Die Stream-Kennung ist die Titel-Identität innerhalb der
    /// Quelle; Schlüssel-Abdruck und Inhaltssprache hängen mit drin, weil ein neuer Schlüssel den Ladelauf
    /// ohnehin ersetzt und Titel und Genre nur in einer Sprache vorliegen (B-902 PR 5a).
    var detailSessionKey: DetailSessionKey {
        DetailSessionKey(
            sourceID: source.id,
            itemID: item.streamID,
            policyFingerprint: DetailSessionIdentity.tmdbPolicyFingerprint(
                keyGeneration: tmdbKeyGeneration, contentLanguage: contentLanguage
            )
        )
    }

    /// Der gehaltene vollständige Stand, falls vorhanden — dann entfallen Panel und TMDB. Der Fortschritt
    /// ist zu diesem Zeitpunkt bereits frisch gelesen (siehe `load()`).
    func heldMovieState(for key: DetailSessionKey) -> DetailMetadataStore.MovieState? {
        detailMetadataStore.movieState(for: key)
    }

    /// Legt den Stand erst NACH dem Anreichern ab und nur, wenn er **vollständig** ist, der Lauf nicht
    /// abgebrochen wurde und der Key sich seither nicht geändert hat. Sonst läge ein Stand unter einem
    /// Abdruck, mit dem er nicht geholt wurde — und kein späteres Öffnen würde nachholen.
    func storeMovieStateIfComplete(
        _ outcome: MovieEnrichmentFlow.Outcome, for key: DetailSessionKey, generation: Int
    ) {
        guard !Task.isCancelled, outcome.isComplete,
              let tmdb = MovieTMDBState.resolved(match: outcome.match, rich: outcome.rich) else { return }
        guard key == detailSessionKey else { return }
        detailMetadataStore.store(
            .init(metadata: outcome.metadata, tmdb: tmdb), for: key, generation: generation
        )
    }
}

// MARK: - Serie (Xtream)

extension SeriesDetailScreen {
    /// Die Inhaltssprache der Seite. Titel und Genre gelten nur, wenn die gespeicherte Zeile in dieser Sprache
    /// geholt wurde; sie steckt deshalb in Sitzungsschlüssel und Ladeauslöser.
    var contentLanguage: MetadataContentLanguage { .current }

    /// **Der Abdruck der Anreicherung ist Schlüssel-Generation und Inhaltssprache** (B-902 PR 5c): Trifft ein
    /// frischer TMDB-Schlüssel ein oder wechselt die Sprache, beendet SwiftUI den vorigen Lauf und lädt neu.
    /// Ein neuer Schlüssel darf keinen Stand ohne Anreicherung aus der Zeit davor zeigen.
    var enrichmentFingerprint: String {
        DetailSessionIdentity.tmdbEnrichmentFingerprint(keyGeneration: tmdbKeyGeneration, contentLanguage: contentLanguage)
    }

    /// Identität des gehaltenen Serienstandes — Quelle, Serien-Kennung, Schlüssel und Inhaltssprache.
    var detailSessionKey: DetailSessionKey {
        DetailSessionKey(
            sourceID: source.id,
            itemID: seriesStreamID,
            policyFingerprint: DetailSessionIdentity.tmdbPolicyFingerprint(
                keyGeneration: tmdbKeyGeneration, contentLanguage: contentLanguage
            )
        )
    }

    /// `true`, wenn ein gehaltener Serienstand übernommen wurde — Folgenliste eingeschlossen.
    /// Der Fortschritt wird hier ausdrücklich frisch aufgelöst, bevor die Oberfläche bedienbar
    /// wird: Ein früher Episoden-Tipp soll nicht ohne „Neu beginnen" starten.
    ///
    /// **Gelesen wird zuerst, übernommen erst danach** (B-908 P4c-1, A2): Fortschritt, Weiterschauen-Vorauswahl und die
    /// Übernahme einer Fassungswahl werden zusammen mit der Folgenliste an der Schreibstelle des noch gültigen
    /// Ladelaufs gesetzt — nach der Prüfung der Katalogzahl, ohne `await` dazwischen. Ein Ersatzlauf mit anderer
    /// Folgenliste findet die Vorauswahl und die Übernahme damit unverbraucht.
    func applyCachedSeriesStateIfAvailable(
        for key: DetailSessionKey, generation: Int, run: Int
    ) async -> Bool {
        guard let cached = detailMetadataStore.seriesState(for: key) else { return false }
        let read = await readProgress(for: cached.info, request: reserveProgressRequest())
        guard !Task.isCancelled else { return true }
        guard detailMetadataStore.currentCatalogGeneration(for: key.sourceID) == generation else { return false }
        // Der Folgenstand wird **vor** der Übernahme gelesen (ES-H16); Abbruch- und Katalogprüfung stehen hinter diesem
        // letzten `await`, unmittelbar vor `commitProgress` (Plan §29.29.2 C, ES-O4).
        await loadEpisodeStand(
            order: EpisodeStandOrder(loadRun: run, request: read.request, fromTask: false),
            episodes: episodeEntries(for: cached.info)
        )
        guard !Task.isCancelled else { return true }
        // Nach dem Warten: Ein Import in einem anderen Fenster kann die Zahl erhöht
        // haben. Die alte Folgenliste darf dann nicht mehr gesetzt werden — und ein dafür
        // abgeschlossener Stand darf den Rückfall auf `loadSeries` nicht kurzschließen (F9).
        guard detailMetadataStore.currentCatalogGeneration(for: key.sourceID) == generation else {
            _ = standState.slot.begin(episodeStamp)
            standState.overlay = nil
            return false
        }
        guard commitProgress(read, for: cached.info, run: run) else { return true }
        phase = .loaded(cached.info)
        // Treffer und reiche Angaben als EIN Stand; `nil` heißt „nachholen" (siehe `SeriesState`).
        tmdbState = cached.tmdb
        rebindRatings()
        return true
    }

    /// Legt die Folgenliste ab — den TMDB-Stand nur, wenn er **vollständig** war (`tmdb == nil` sonst: der nächste
    /// Besuch holt die Anreicherung nach, die teure Folgenliste bleibt gehalten).
    func storeSeriesState(
        info: XtreamSeriesInfo, tmdb: SeriesTMDBState?, for key: DetailSessionKey, generation: Int
    ) {
        guard !Task.isCancelled else { return }
        guard key == detailSessionKey else { return }
        // B-823: Eine aus dem lokalen Speicher gezeigte Liste ist kein frischer Stand und gehört
        // nicht in den Sitzungsspeicher — sonst überdauerte sie die Rückkehr der Verbindung.
        guard storedListDate == nil else { return }
        detailMetadataStore.store(.init(info: info, tmdb: tmdb), for: key, generation: generation)
    }
}
