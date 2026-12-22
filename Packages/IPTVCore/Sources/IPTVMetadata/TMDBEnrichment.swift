import Foundation
import IPTVModels

/// Die öffentliche TMDB-Fassade für die Detailseiten (B-902 PR 5a) — Nachfolger des früheren
/// TheTVDB-Pendants, aber **mit Güte**: Jeder Treffer kommt als `TMDBMatch` (Zeile plus
/// Verbindungsgüte), damit die Anzeige feldweise zwischen TMDB und Anbieterdaten entscheiden kann
/// (Vorrang beim Lesen, nie beim Zusammenführen). `TMDBLookup` bleibt modulintern.
///
/// **Alles still.** Fehlender Zugang, Netz-, Drossel- und Formatfehler ergeben `nil` bzw. fehlende
/// reiche Angaben: Anreicherung ist Komfort, nie ein Blocker. Einzige Ausnahme ist der Abbruch —
/// er bleibt ein Abbruch (`CancellationError`), damit ein weggescrollter Aufrufer nichts Halbes
/// als Ergebnis behandelt. Der Zugang entsteht über `makeAccess` **erst beim Netzversuch** und damit
/// nach dem Blick in den Speicher.
public enum TMDBEnrichment {
    /// Ergebnis der Detailseiten-Auflösung.
    public struct Detail: Sendable, Equatable {
        /// Die Werkzeile samt Güte. Bei `isComplete == false` kann sie eine Teil-Zeile sein; ihre
        /// gespeicherten Texte und Bilder bleiben trotzdem sichtbar.
        public let match: TMDBMatch
        /// Besetzung, Regie, Laufzeit, Altersfreigabe — der **gültige gespeicherte Stand**, nicht
        /// die eigene Antwort (siehe `detail`). `nil`, wenn keiner vorliegt.
        public let rich: TMDBRichDetail?
        /// `false`, wenn die Vervollständigung scheiterte, die Zeile nur eine Teil-Zeile ist oder
        /// keine reichen Angaben vorliegen. Ein solcher Stand gehört nicht als fertig in den
        /// Sitzungsspeicher.
        public let isComplete: Bool
    }

    /// Die Kennungen einer gespeicherten Zeile — Lesefunktion für spätere Verbraucher (Plan 14),
    /// in B-902 ohne Leser.
    public struct Identifiers: Sendable, Equatable {
        public let tmdbID: Int
        public let imdbID: String?
        public let quality: TMDBMatchQuality
    }

    /// Nur ein bereits gespeicherter Treffer: kein Zugang, kein Netz, kein Schreibvorgang — auch
    /// eine Teil-Zeile. Für den ersten Zustand einer Detailseite.
    public static func cachedMatch(
        for identity: EnrichmentIdentity,
        detailTitle: String? = nil,
        year: Int? = nil,
        store: TMDBTitleStore,
        language: MetadataContentLanguage = .current
    ) async -> TMDBMatch? {
        // Der Zugang wird nie gebraucht; die Fabrik liefert deshalb keinen.
        let lookup = TMDBLookup(makeAccess: { nil }, store: store, language: language)
        return await lookup.cachedDetails(identity, detailTitle: detailTitle, year: year)
    }

    /// Zuordnung und reiche Angaben für die Detailseite.
    ///
    /// **Anfragen: höchstens 5, alle im `TMDBLookup`** (die Fassade selbst fragt nie). Die Auflösung braucht
    /// kalt 1 / 2 / 3, warm 0; mit Präfix-Zweitsuche (B-923: fremdes Sprachpräfix, Erstsuche ohne Treffer) eine mehr. Dazu kommt **ein** Ergänzungsabruf, wenn die Werkzeile vollständig aus dem
    /// Speicher kam, aber keine gültigen reichen Angaben vorliegen (etwa nach einer Quellenaktualisierung);
    /// dessen 404 folgt denselben Regeln wie jede 404 eines Detailabrufs (siehe `TMDBLookup.resolveForDetail`).
    /// Er entfällt, wenn der Durchlauf die Werkzeile selbst abgerufen hat (dann liegen die reichen Angaben schon vor),
    /// und nach seiner eigenen 404 — nicht aber nach einer 404 auf die Kennung: Kommt danach die vollständige
    /// Namenszeile ohne gültige reiche Angaben aus dem Speicher, wird sie ergänzt.
    ///
    /// **Geliefert wird der gespeicherte Stand**, nicht die eigene Antwort: Ein überholter Abruf
    /// (Quellenaktualisierung oder ein neuerer Abruf, der früher fertig wurde) zeigt so nie einen
    /// älteren Stand als den, den der Speicher gerade für gültig hält.
    ///
    /// - Parameters:
    ///   - identity: die Katalogzeile (roher Katalogname, Medienart, Anbieter-Kennung).
    ///   - detailTitle: der Panel-Titel der Detailseite.
    ///   - year: Panel-Jahr der Detailseite.
    ///   - sourceID: bindet die reichen Angaben an die Aktualisierung der Quelle.
    ///   - onRejectedProviderKey: wird gerufen, sobald TMDB die Kennung nicht kennt.
    ///   - now: Zeitpunkt **vor** dem Abruf; er stempelt die reichen Angaben.
    /// - Returns: `nil` ohne Treffer oder bei einem Fehler ohne gespeicherten Rückfall.
    /// - Throws: nur `CancellationError`.
    public static func detail(
        for identity: EnrichmentIdentity,
        detailTitle: String? = nil,
        year: Int? = nil,
        sourceID: UUID? = nil,
        store: TMDBTitleStore,
        language: MetadataContentLanguage = .current,
        makeAccess: @escaping @Sendable () -> TMDBAccess?,
        onRejectedProviderKey: (@Sendable (EnrichmentIdentity.ProviderKey) async -> Void)? = nil,
        now: Date = Date()
    ) async throws -> Detail? {
        let lookup = TMDBLookup(makeAccess: makeAccess, store: store, language: language)
        // Alles Netz geschieht im Lookup — auch der Ergänzungsabruf der reichen Angaben. Die Wahl trifft allein er:
        // ein Treffer, ein bestätigter Fehltreffer (`nil`) oder — nach einem Fehler — sein zulässiger Rückfall,
        // der eine in diesem Durchlauf per 404 verworfene Nummer nie enthält.
        let attempt = try await lookup.resolveForDetail(
            identity, detailTitle: detailTitle, year: year, sourceID: sourceID, now: now,
            onRejectedProviderKey: onRejectedProviderKey
        )
        guard let resolution = attempt.resolution ?? attempt.fallback,
              let details = resolution.details, let quality = resolution.quality else { return nil }
        let match = TMDBMatch(details: details, quality: quality)

        if let fresh = resolution.rich {
            try await persist(fresh, for: details, sourceID: sourceID, store: store, fetchedAt: now)
        }
        try Task.checkCancellation()

        // Der gültige Stand des Speichers — nicht die eigene Antwort. Gelesen wird zur wirklichen
        // Uhrzeit: Ein neuerer, früher fertiger Abruf trägt einen späteren Stempel als `now`.
        let rich = try? await store.cachedRichDetail(
            tmdbID: details.tmdbID, mediaType: details.mediaType, sourceID: sourceID, now: max(now, Date())
        )
        let isComplete = resolution.completionError == nil && details.hasFullDetails && rich != nil
        return Detail(match: match, rich: rich, isComplete: isComplete)
    }

    /// Die Kennungen zu einer Identität — nur aus dem Speicher, ohne Zugang und Netz.
    public static func identifiers(
        for identity: EnrichmentIdentity,
        catalogYear: Int? = nil,
        store: TMDBTitleStore,
        language: MetadataContentLanguage = .current
    ) async -> Identifiers? {
        guard let match = try? await store.cachedMatch(identity, catalogYear: catalogYear, contentLanguage: language) else {
            return nil
        }
        return Identifiers(tmdbID: match.details.tmdbID, imdbID: match.details.imdbID, quality: match.quality)
    }

    /// Das gespeicherte Standbild einer Folge — **nur aus dem Speicher**, ohne Zugang und Netz (B-902 PR 5b, für
    /// „Weiterschauen"). Eine Staffelzeile gibt es nur für ein Werk, dessen Staffel die Detailseite nach dem
    /// verbindlichen Ergebnis geholt hat; ohne Zeile `nil`.
    public static func cachedEpisodeStill(
        tmdbID: Int, season: Int, episode: Int, store: TMDBTitleStore,
        language: MetadataContentLanguage = .current
    ) async -> String? {
        guard let plots = try? await store.cachedEpisodePlots(
            tmdbID: tmdbID, season: season, contentLanguage: language
        ) else { return nil }
        return plots.first { $0.episodeNumber == episode }?.stillURL
    }

    /// Das gespeicherte Standbild einer Folge **für ein Werk, das der Anbieter selbst benennt** — „Weiterschauen"
    /// (B-902 PR 5b). Nur aus dem Speicher; ohne Netz, ohne Zugang und **ohne Rekonstruktion über den Namen**: Es zählt
    /// ausschließlich die vom Anbieter gelieferte TMDB-Kennung, und nur, wenn für genau diese Nummer und Medienart
    /// (Serie) eine gültige Werkzeile **und** die Staffelzeile gespeichert sind. Die Zuordnung ist dann
    /// vertrauenswürdig über die Kennung. Sonst `nil` (Anbieterbild).
    public static func cachedEpisodeStill(
        providerTMDBID: Int, season: Int, episode: Int, store: TMDBTitleStore,
        language: MetadataContentLanguage = .current
    ) async -> String? {
        guard (try? await store.cachedWork(tmdbID: providerTMDBID, mediaType: .tv, contentLanguage: language)) != nil
        else { return nil }
        return await cachedEpisodeStill(tmdbID: providerTMDBID, season: season, episode: episode, store: store, language: language)
    }

    // MARK: - Intern

    /// Speichert reiche Angaben. Ein Schreibfehler verhindert nur den nächsten Speichertreffer;
    /// ein Abbruch bleibt ein Abbruch.
    private static func persist(
        _ rich: TMDBRichDetail, for details: TMDBTitleDetails, sourceID: UUID?,
        store: TMDBTitleStore, fetchedAt: Date
    ) async throws {
        do {
            try await store.storeRichDetail(
                rich, tmdbID: details.tmdbID, mediaType: details.mediaType, sourceID: sourceID, fetchedAt: fetchedAt
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Nur der Speichertreffer geht verloren; die Anzeige liest den gültigen Stand ohnehin neu.
        }
    }
}
