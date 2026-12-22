import Foundation
import SwiftData
import IPTVModels

/// Lokaler TMDB-Anreicherungs-Cache für 2.0 (B-902, Plan 6.1) — **nicht verdrahtet** bis PR 4a.
/// `@ModelActor` wie `TitleEnrichmentStore`; Treffer ohne erneuten Abruf, 30 Tage Haltbarkeit.
/// Fehlgeschlagene Abrufe werden **nie** eingetragen — nur `store` bei Erfolg.
///
/// **Die Leseregel ist die des `TitleEnrichmentStore`:** Mit Anbieter-Kennung zählt
/// ausschließlich die Zeile dieser Kennung (und Medienart), ohne Kennung die neueste Zeile unter
/// dem Namen — Haupt- **oder** Zweitname. Es gibt dafür genau einen Lesepfad (`row(for:)`).
///
/// **Was sich gegenüber dem früheren TheTVDB-Speicher vereinfacht:** Die Anbieter-Kennung *ist* die TMDB-Nummer. Die
/// Zeile einer Kennung ist deshalb die Zeile mit dieser `tmdbID` — es gibt keine Spalte, die
/// wandern, und keine Zuordnung, die einer anderen Zeile entzogen werden müsste.
///
/// **Die Güte der Zuordnung steht nicht in der Zeile** (Plan 5.2): Jede Lesestelle bekommt mit
/// `cachedMatch` die Zeile **und** die beim Lesen berechnete Güte.
@ModelActor
public actor TMDBTitleStore {
    public static func make(modelContainer: ModelContainer) -> TMDBTitleStore {
        TMDBTitleStore(modelContainer: modelContainer)
    }

    /// Standard-Haltbarkeit: 30 Tage, wie die übrige Anreicherung.
    public static let defaultMaxAge: TimeInterval = 30 * 24 * 60 * 60

    /// Fassung der Bildwahl. 1 = Poster und Szenenbild, wie TMDB sie für die Inhaltssprache liefert.
    public static let artworkVersion = 1
    /// Seit dieser Fassung ist `matchedTitle` leer, wenn TMDB keine Übersetzung kennt (B-975). Die Bilder älterer
    /// Zeilen gelten weiter; ein unbelegter Titel (gleich dem Original) wird nicht gelesen und verlangt einen neuen Vollabruf.
    static let titleRuleVersion = 2

    /// **Die eine Lesestelle für eine Katalogzeile.** `nil`, wenn keine Zeile passt oder sie
    /// abgelaufen ist. Die Zeile kann eine Teil-Zeile sein; wer Volldetails braucht, prüft
    /// `hasFullDetails` und holt über die bekannte `tmdbID` nach, ohne erneut zu suchen.
    public func cached(
        _ identity: EnrichmentIdentity,
        nameKey: String? = nil,
        maxAge: TimeInterval = TMDBTitleStore.defaultMaxAge,
        now: Date = Date(),
        contentLanguage: MetadataContentLanguage = .current
    ) throws -> TMDBTitleDetails? {
        guard let row = try row(for: identity, nameKey: nameKey ?? identity.searchKey),
              now.timeIntervalSince(row.fetchedAt) <= maxAge else { return nil }
        return details(from: row, contentLanguage: contentLanguage)
    }

    /// Die gültige Zeile **dieser Werknummer und Medienart** — unabhängig davon, unter welchem Namen oder welcher
    /// Kennung sie gefunden wurde. Für das Nachlesen nach einem Ergänzungsabruf: Es zählt die aufgelöste
    /// Nummer, nicht die Identität, mit der gesucht wurde (B-902 PR 5a).
    public func cachedWork(
        tmdbID: Int,
        mediaType: TitleMediaType,
        maxAge: TimeInterval = TMDBTitleStore.defaultMaxAge,
        now: Date = Date(),
        contentLanguage: MetadataContentLanguage = .current
    ) throws -> TMDBTitleDetails? {
        guard let row = try existingRow(tmdbID: tmdbID, mediaType: mediaType),
              now.timeIntervalSince(row.fetchedAt) <= maxAge else { return nil }
        return details(from: row, contentLanguage: contentLanguage)
    }

    /// Wie `cached`, dazu die Güte der Verbindung zwischen **diesem** Katalogeintrag und der Zeile.
    /// `catalogYear` ist das Jahr des Katalogeintrags (Panel-Jahr oder Jahr im Titel).
    public func cachedMatch(
        _ identity: EnrichmentIdentity,
        catalogYear: Int?,
        nameKey: String? = nil,
        maxAge: TimeInterval = TMDBTitleStore.defaultMaxAge,
        now: Date = Date(),
        contentLanguage: MetadataContentLanguage = .current
    ) throws -> TMDBMatch? {
        guard let details = try cached(
            identity, nameKey: nameKey, maxAge: maxAge, now: now, contentLanguage: contentLanguage
        ) else { return nil }
        return TMDBMatch(
            details: details,
            quality: TMDBMatchQuality.evaluate(identity: identity, catalogYear: catalogYear, details: details)
        )
    }

    /// `cachedMatch` für viele Katalogeinträge in einem Aktor-Hop (B-972): Ein Raster liest den Bestand einer ganzen
    /// Seite, bevor es sie zeigt. Dieselbe Leseregel je Eintrag; ohne Treffer fehlt der Schlüssel.
    /// Scheitert das Lesen eines Eintrags, fehlt nur dieser; die Karte schlägt ihn beim Erscheinen selbst nach.
    public func cachedMatches(
        _ entries: [(identity: EnrichmentIdentity, catalogYear: Int?)], now: Date = Date()
    ) -> [EnrichmentIdentity: TMDBMatch] {
        var found: [EnrichmentIdentity: TMDBMatch] = [:]
        for entry in entries where found[entry.identity] == nil {
            found[entry.identity] = try? cachedMatch(entry.identity, catalogYear: entry.catalogYear, now: now)
        }
        return found
    }

    /// Welche dieser Identitäten haben ein Szenenbild? Gebündelt in einem Aktor-Hop; beantwortet
    /// mit derselben Zeile, die `cached(_:)` läse.
    public func identitiesWithBackdrop(
        _ identities: [EnrichmentIdentity],
        maxAge: TimeInterval = TMDBTitleStore.defaultMaxAge,
        now: Date = Date(),
        contentLanguage: MetadataContentLanguage = .current
    ) throws -> Set<EnrichmentIdentity> {
        var found = Set<EnrichmentIdentity>()
        for identity in Set(identities) {
            guard let row = try row(for: identity, nameKey: identity.searchKey),
                  !row.isStaleArtwork(for: contentLanguage),
                  let backdrop = row.backdropURL, !backdrop.isEmpty,
                  now.timeIntervalSince(row.fetchedAt) <= maxAge else { continue }
            found.insert(identity)
        }
        return found
    }

    /// Upsert je (`tmdbID`, Medienart). Namen werden an der Zeile hinterlegt, ohne einen
    /// vorhandenen Wert zu löschen, wenn keiner mitkommt.
    ///
    /// Eine **Volldetail-Zeile wird nicht mit Teil-Daten überschrieben** — es sei denn, sie ist
    /// abgelaufen oder ihre Bilder stammen aus einer anderen Sprache beziehungsweise älteren Regel:
    /// Sonst käme ein Teil-Treffer nie an der veralteten Zeile vorbei.
    ///
    /// Eine IMDb-Nummer geht nie verloren: Teil-Daten ohne Nummer lassen die vorhandene stehen.
    public func store(
        _ details: TMDBTitleDetails,
        searchKey: String? = nil,
        alternateSearchKey: String? = nil,
        maxAge: TimeInterval = TMDBTitleStore.defaultMaxAge,
        fetchedAt: Date = Date()
    ) throws {
        guard details.tmdbID > 0 else { return }
        if let row = try existingRow(tmdbID: details.tmdbID, mediaType: details.mediaType) {
            let isExpired = fetchedAt.timeIntervalSince(row.fetchedAt) > maxAge
            let language = details.artworkLanguage.flatMap(MetadataContentLanguage.init(rawValue:)) ?? .current
            if details.hasFullDetails || !row.hasFullDetails || isExpired || row.isStaleArtwork(for: language) {
                apply(details, to: row, fetchedAt: fetchedAt)
            }
            // Wie beim `TitleEnrichmentStore`: Der zuletzt bestätigte Name gewinnt. Ein
            // verdrängter Name findet die Zeile nicht mehr und löst neu auf — das kostet einen
            // Abruf, zeigt aber nie einen falschen Titel.
            if let searchKey { row.searchKey = searchKey }
            if let alternateSearchKey, alternateSearchKey != row.searchKey { row.alternateSearchKey = alternateSearchKey }
        } else {
            let row = CachedTMDBTitle(
                tmdbID: details.tmdbID, mediaTypeRawValue: details.mediaType.rawValue,
                searchKey: searchKey, alternateSearchKey: alternateSearchKey == searchKey ? nil : alternateSearchKey
            )
            apply(details, to: row, fetchedAt: fetchedAt)
            modelContext.insert(row)
        }
        try modelContext.saveUnlessResetting()
        // Eine neue oder aufgefrischte Werkzeile kann ein früheres „kein Standbild" überholen (B-902 PR 5b).
        TMDBStoreEpoch.bump()
    }

    /// Trägt Suchschlüssel an der Zeile einer TMDB-Nummer nach — für Treffer über die Kennung,
    /// deren Zeile unter dem Namen dieser Katalogzeile noch nicht auffindbar ist. First-wins je
    /// Feld: Ein vorhandener Name wird nie überschrieben.
    public func attachSearchKey(
        tmdbID: Int, mediaType: TitleMediaType, searchKey: String, alternateSearchKey: String? = nil
    ) throws {
        guard let row = try existingRow(tmdbID: tmdbID, mediaType: mediaType) else { return }
        var changed = false
        if row.searchKey == nil {
            row.searchKey = searchKey
            changed = true
        }
        if let alternateSearchKey, alternateSearchKey != row.searchKey, row.alternateSearchKey == nil {
            row.alternateSearchKey = alternateSearchKey
            changed = true
        }
        guard changed else { return }
        try modelContext.saveUnlessResetting()
    }

    // MARK: - Intern

    private func row(for identity: EnrichmentIdentity, nameKey: String) throws -> CachedTMDBTitle? {
        guard let providerID = identity.providerTMDBID else {
            return try newestNameRow(searchKey: nameKey)
        }
        return try existingRow(tmdbID: providerID, mediaType: identity.mediaType)
    }

    /// Die neueste Zeile, die diesen Namen als Haupt- oder Zweitnamen trägt. Bei Gleichstand der
    /// Zeit die kleinste TMDB-Nummer — deterministisch. Die Medienart steckt im Schlüssel selbst.
    private func newestNameRow(searchKey: String) throws -> CachedTMDBTitle? {
        var descriptor = FetchDescriptor<CachedTMDBTitle>(
            predicate: #Predicate { $0.searchKey == searchKey || $0.alternateSearchKey == searchKey },
            sortBy: [SortDescriptor(\.fetchedAt, order: .reverse), SortDescriptor(\.tmdbID)]
        )
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    func existingRow(tmdbID: Int, mediaType: TitleMediaType) throws -> CachedTMDBTitle? {
        let mediaTypeRawValue = mediaType.rawValue
        var descriptor = FetchDescriptor<CachedTMDBTitle>(
            predicate: #Predicate { $0.tmdbID == tmdbID && $0.mediaTypeRawValue == mediaTypeRawValue }
        )
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    private func apply(_ details: TMDBTitleDetails, to row: CachedTMDBTitle, fetchedAt: Date) {
        if let imdbID = details.imdbID { row.imdbID = imdbID }
        row.posterURL = details.posterURL
        row.backdropURL = details.backdropURL
        row.plotDeu = details.plotDeu
        row.plotEng = details.plotEng
        row.genre = details.genre
        row.year = details.year
        row.rating = details.rating
        row.voteCount = details.voteCount
        row.matchedTitle = details.matchedTitle
        row.matchedOriginalTitle = details.matchedOriginalTitle
        row.hasFullDetails = details.hasFullDetails
        row.artworkVersion = Self.titleRuleVersion
        row.artworkLanguage = details.artworkLanguage ?? MetadataContentLanguage.current.rawValue
        row.fetchedAt = fetchedAt
    }

    private func details(from row: CachedTMDBTitle, contentLanguage: MetadataContentLanguage) -> TMDBTitleDetails? {
        guard let mediaType = TitleMediaType(rawValue: row.mediaTypeRawValue) else { return nil }
        return TMDBTitleDetails(
            tmdbID: row.tmdbID, mediaType: mediaType, imdbID: row.imdbID,
            posterURL: row.posterURL, backdropURL: row.backdropURL,
            plotDeu: row.plotDeu, plotEng: row.plotEng, genre: row.genre, year: row.year,
            rating: row.rating, voteCount: row.voteCount,
            matchedTitle: row.hasUnprovenTitle ? nil : row.matchedTitle, matchedOriginalTitle: row.matchedOriginalTitle,
            // Bilder aus einer anderen Sprache oder älteren Regel machen die Zeile zur Teil-Zeile:
            // Der Vollabruf holt sie über die bekannte `tmdbID` neu, ohne erneut zu suchen.
            hasFullDetails: row.hasFullDetails && !row.isStaleArtwork(for: contentLanguage) && !row.hasUnprovenTitle,
            artworkLanguage: row.artworkLanguage.isEmpty ? nil : row.artworkLanguage
        )
    }
}

private extension CachedTMDBTitle {
    /// Bilder nach älterer Regel oder in einer anderen Inhaltssprache als der aktuellen.
    func isStaleArtwork(for language: MetadataContentLanguage) -> Bool {
        artworkVersion < TMDBTitleStore.artworkVersion || artworkLanguage != language.rawValue
    }

    /// Zeile von vor B-975, deren Titel der bloße Originaltitel sein könnte.
    var hasUnprovenTitle: Bool {
        artworkVersion < TMDBTitleStore.titleRuleVersion && matchedTitle != nil && matchedTitle == matchedOriginalTitle
    }
}
