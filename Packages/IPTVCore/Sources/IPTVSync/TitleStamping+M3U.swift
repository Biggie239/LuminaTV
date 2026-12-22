import Foundation
import SwiftData
import IPTVModels

/// **M3U-Klassen des Nachstempelns** (B-908 P7-3a-2): Folge und Serien-Favorit. Der Beleg ist ausschließlich `TitleProof`
/// (Katalogzeilen und Serienverzeichnis); eine leere Verzeichniskennung belegt nichts. Dieselben Regeln, Tore, Stapel und
/// derselbe Stapelabschluss (Katalogklammer per Sofortversuch, Revision) wie in `TitleStamping`; hier stehen nur Kandidaten,
/// Identität und Belege der beiden Klassen.
///
/// **Belege vor den Toren, nur die Revision in der Klammer:** Das Verzeichnis (alle Zeilen der Quelle und Generation, ohne
/// Schlüsselprädikat, in Swift nach Identität geordnet) und die Katalogzeilen der Folgen eines Stapels werden **vor** dem
/// Nutzerdaten-Tor gelesen (`prepareEvidence`), unter einer Katalog-Revision, die vor und nach der Lesung gleich und gerade ist.
/// Im Tor wird nichts gelesen; an der Schreibstelle bestätigt `writeUnit` dieselbe Revision, in der Klammer kann niemand zählen.
extension TitleStamping {
    // MARK: - Planen

    /// M3U-Folgen: Fortschritt der Art `.series` dieser Quelle, dem Kennung, Staffel oder Folge fehlt (`TitleProof.isComplete`
    /// ohne Elternserie: die gibt es nur auf Xtream).
    static func m3uEpisodePredicate(sourceID: UUID) -> Predicate<WatchProgress> {
        let series = ChannelKind.series.rawValue
        let scope: Predicate<WatchProgress> = #Predicate { $0.sourceID == sourceID && $0.kindRawValue == series }
        let keyEmpty: Predicate<WatchProgress> = #Predicate { $0.titleKey == nil || $0.titleKey == "" }
        let pairEmpty: Predicate<WatchProgress> = #Predicate { $0.seasonNumber == nil || $0.episodeNumber == nil }
        return #Predicate { scope.evaluate($0) && (keyEmpty.evaluate($0) || pairEmpty.evaluate($0)) }
    }

    /// M3U-Serien-Favoriten: Zeilen mit Serienschlüssel (kein Kanal-Datensatz), auch die mit gesetzter Kennung (Duplikate).
    static func seriesFavoriteScope(sourceID: UUID) -> Predicate<FavoriteChannel> {
        let series = ChannelKind.series.rawValue
        return #Predicate { $0.sourceID == sourceID && $0.kindRawValue == series && $0.seriesKey != nil }
    }

    static func fetchEpisodePage(
        xtream: Bool, run: Run, limit: Int, offset: Int, context: ModelContext
    ) throws -> [PersistentIdentifier] {
        var query = FetchDescriptor<WatchProgress>(
            predicate: xtream ? xtreamEpisodePredicate(sourceID: run.sourceID) : m3uEpisodePredicate(sourceID: run.sourceID),
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse), SortDescriptor(\.streamID)]
        )
        query.fetchLimit = limit
        query.fetchOffset = offset
        query.propertiesToFetch = [\.updatedAt, \.streamID]
        return try context.fetch(query).map(\.persistentModelID)
    }

    /// Die Kandidaten der Planphase: Serien-Favoriten mit leerer Kennung.
    static func fetchSeriesFavoritePage(
        run: Run, limit: Int, offset: Int, context: ModelContext
    ) throws -> [PersistentIdentifier] {
        let scope = seriesFavoriteScope(sourceID: run.sourceID)
        let empty: Predicate<FavoriteChannel> = #Predicate { $0.titleKey == nil || $0.titleKey == "" }
        var query = FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate { scope.evaluate($0) && empty.evaluate($0) },
            sortBy: [SortDescriptor(\.addedAt, order: .reverse), SortDescriptor(\.seriesKey)]
        )
        query.fetchLimit = limit
        query.fetchOffset = offset
        query.propertiesToFetch = [\.addedAt, \.seriesKey]
        return try context.fetch(query).map(\.persistentModelID)
    }

    // MARK: - Belege vor den Toren

    /// Die Momentaufnahmen eines M3U-Stapels (Wert): das Verzeichnis und, für Folgen, die Katalogzeilen des Stapels, beide unter
    /// derselben gelesenen, geraden Revision. `directory == nil` heißt: kein Beleg (Verzeichnis-Stempel nicht aktuell).
    struct M3UEvidence: Sendable {
        var directory: TitleProof.StampDirectory?
        var episodes: TitleProof.EpisodeCatalog?
        var ended: EndReason?
    }

    /// Liest die Belege eines M3U-Stapels, **außerhalb** des Nutzerdaten-Tors und der Katalogklammer (die Lesung über alle
    /// Verzeichniszeilen dauert zu lang für deren Haltezeit). Die Revision ist vorher gerade und nach jeder Lesung gleich; sonst
    /// war ein Katalogschreiber dazwischen: `.catalog`. Ein vorhandenes Verzeichnis (`cached`) wird nur bei gleicher Revision
    /// weiterverwendet; eigene Stempel-Einheiten zählen nicht, es überlebt sie.
    func prepareEvidence(
        run: Run, cached: inout TitleProof.StampDirectory?, episodes: [PersistentIdentifier]?
    ) throws -> M3UEvidence {
        try Task.checkCancellation()
        let sourceID = run.sourceID
        let revision = CatalogRevision.shared.value(sourceID: sourceID)
        guard CatalogRevision.isQuiet(revision) else { return M3UEvidence(ended: .catalog) }
        let context = ModelContext(modelContainer)
        context.autosaveEnabled = false
        var directory = cached.flatMap { $0.catalogRevision == revision ? $0 : nil }
        if directory == nil {
            directory = try TitleProof.readDirectory(sourceID: sourceID, in: context, hooks: Self.proofHooks)
            Self.seam(.directoryRead(directory?.rowCount ?? 0))
        }
        cached = directory
        // Nil: Stempel nicht aktuell (kein Beleg) oder ein Schreiber während der Lesung (Revision bewegt).
        guard let directory else {
            return CatalogRevision.shared.value(sourceID: sourceID) == revision ? M3UEvidence() : M3UEvidence(ended: .catalog)
        }
        var catalog: TitleProof.EpisodeCatalog?
        if let episodes {
            catalog = try TitleProof.EpisodeCatalog(
                generation: directory.generation, catalogRevision: revision, sourceID: sourceID,
                streamIDs: try Self.streamIDs(of: episodes, in: context), in: context
            )
        }
        Self.seam(.prepared)
        guard CatalogRevision.shared.value(sourceID: sourceID) == revision else {
            cached = nil
            return M3UEvidence(ended: .catalog)
        }
        return M3UEvidence(directory: directory, episodes: catalog)
    }

    /// Die Kennungen der Streams der Kandidaten eines Stapels (unveränderlich je Zeile).
    static func streamIDs(of ids: [PersistentIdentifier], in context: ModelContext) throws -> [String] {
        var query = FetchDescriptor<WatchProgress>(predicate: #Predicate { ids.contains($0.persistentModelID) })
        query.propertiesToFetch = [\.streamID]
        return unique(try context.fetch(query).map(\.streamID))
    }

    // MARK: - Serien-Favorit (im Tor)

    /// M3U-Serien-Favoriten (kein Kanal-Datensatz): Identität ist Serienschlüssel und gefaltete Gruppe; der Beleg ist die
    /// Kennung des Verzeichnisses, nie die Stream-Form.
    func proveSeriesFavorites(
        _ ids: [PersistentIdentifier], run: Run, context: ModelContext, evidence: M3UEvidence?
    ) throws -> [ProvedGroup] {
        guard let directory = evidence?.directory else { return [] }
        let sourceID = run.sourceID
        let candidates = try context.fetch(FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate { ids.contains($0.persistentModelID) }
        )).filter { $0.sourceID == sourceID && $0.kind == .series && $0.seriesKey != nil }
        Self.seam(.rows)
        var order: [StampDirectoryIdentity] = []
        for row in candidates {
            let identity = Self.identity(row)
            if !order.contains(identity) { order.append(identity) }
        }
        // Alle Serien-Favoriten der Quelle, **ohne Schlüsselprädikat** und je Stapel frisch (Nutzerentscheid):
        // Der Store vergleicht Strings bytegleich, die Zuordnung nach Identität passiert mit Swift-Gleichheit; ein Vorfilter
        // könnte ein widersprechendes Duplikat (auch gemischt kodiert) auslassen. Neue Favoriten entstehen zwischen den Stapeln.
        var identities: [StampDirectoryIdentity: [FavoriteChannel]] = [:]
        let wanted = Set(order)
        Self.seam(.rows)
        let all = try context.fetch(FetchDescriptor<FavoriteChannel>(predicate: Self.seriesFavoriteScope(sourceID: sourceID)))
        Self.seam(.loaded(all.count))
        for row in all {
            let identity = Self.identity(row)
            if wanted.contains(identity) { identities[identity, default: []].append(row) }
        }
        var proved: [ProvedGroup] = []
        for identity in order {
            let rows = identities[identity] ?? []
            let incomplete = rows.filter { Self.isEmpty($0.titleKey) }
            guard !incomplete.isEmpty else { continue }
            guard let key = TitleProof.m3uSeriesDirectoryKey(
                directory: directory, seriesKey: identity.seriesKey, group: identity.group, hooks: Self.proofHooks
            ), rows.allSatisfy({ Self.isEmpty($0.titleKey) || $0.titleKey == key }) else { continue }
            proved.append(ProvedGroup(count: incomplete.count) {
                incomplete.filter { SyncedTitleFields.fill($0, titleKey: key) }.count
            })
        }
        return proved
    }

    /// Serienschlüssel und Gruppe, leere Gruppe gleich `nil` (derselbe Eimer wie im Verzeichnis).
    private static func identity(_ row: FavoriteChannel) -> StampDirectoryIdentity {
        StampDirectoryIdentity(seriesKey: row.seriesKey ?? "", group: TitleProof.folded(row.seriesGroupTitle))
    }
}
