import Foundation
import SwiftData
import IPTVModels

/// **Eine Belegregel für zwei Schreiber** (B-908 P7-3a-0, Plan §31.2 Grundsatz 4 und C): Die Nachweis-Regeln des
/// Abspiel-Stempels (P5a, Korrekturen A2 und A7) als eigener Baustein. Der Abspiel-Stempel
/// (`WatchProgressRepository.stampTitle`) delegiert hierher; das Nachstempeln (P7-3a-1 ff.) ruft dieselben Funktionen.
///
/// Die Regeln sind **wörtlich** aus `WatchProgressRepository+TitleStamp.swift` übernommen — reine Herauslösung ohne
/// Verhaltensdiff. Der Baustein **liefert die Kennung**, die der Anker eindeutig trägt; ob sie zur Behauptung eines
/// Schreibers passt, vergleicht der Aufrufer. Jeder Zweifel heißt `nil`, `false` oder `.contradicts`, nie ein Beleg.
enum TitleProof {
    /// Prüfnähte (nur Tests; Produktionscode bindet sie nie): Marker-Lesung der Klammer und Haken mitten in der Lesung.
    struct Hooks: Sendable {
        /// Ersetzt die Lesung des Generationsmarkers der Klammer.
        var generationReader: ChannelFetch.GenerationReader?
        /// Haken nach der Ankerlesung, vor der zweiten Stempel-Lesung.
        var afterAnchor: (@Sendable () -> Void)?
        /// Haken unmittelbar nach der Lesung der Folgenliste.
        var afterList: (@Sendable () -> Void)?
        /// Haken unmittelbar nach der Lesung des Verzeichnisses vor dem Tor (`readDirectory`), vor der zweiten Stempel-Lesung.
        var afterDirectoryRead: (@Sendable () -> Void)?

        init(
            generationReader: ChannelFetch.GenerationReader? = nil,
            afterAnchor: (@Sendable () -> Void)? = nil, afterList: (@Sendable () -> Void)? = nil,
            afterDirectoryRead: (@Sendable () -> Void)? = nil
        ) {
            self.generationReader = generationReader
            self.afterAnchor = afterAnchor
            self.afterList = afterList
            self.afterDirectoryRead = afterDirectoryRead
        }
    }

    // MARK: - Vollständigkeit und Widerspruch

    /// Alle Felder, die diese Inhaltsart braucht, sind gesetzt (ein Film braucht weder Staffel noch Folge, A14).
    static func isComplete(_ row: WatchProgress, claim: ProgressTitleClaim) -> Bool {
        isComplete(row, episode: claim.episode != nil, parent: claim.parentSeriesStreamID != nil)
    }

    /// Dieselbe Regel nach Feldform: `episode` verlangt das Paar, `parent` zusätzlich die Elternserie (Nachstempeln, M3U-Folge).
    static func isComplete(_ row: WatchProgress, episode: Bool, parent: Bool) -> Bool {
        guard !(row.titleKey?.isEmpty ?? true) else { return false }
        guard episode else { return true }
        guard row.seasonNumber != nil, row.episodeNumber != nil else { return false }
        return !parent || !(row.parentSeriesStreamID?.isEmpty ?? true)
    }

    /// A2: Die bereits gesetzte Identität der Zeile widerspricht der Behauptung an keiner Stelle.
    static func agrees(_ row: WatchProgress, with claim: ProgressTitleClaim) -> Bool {
        if let key = row.titleKey, !key.isEmpty, key != claim.titleKey { return false }
        // Staffel und Folge gelten nur als Paar: ein halbes Paar ist ein Widerspruch.
        guard (row.seasonNumber == nil) == (row.episodeNumber == nil) else { return false }
        if let season = row.seasonNumber, let episode = row.episodeNumber {
            guard let numbering = claim.episode, numbering.season == season, numbering.episode == episode else {
                return false
            }
        }
        if let parent = row.parentSeriesStreamID, !parent.isEmpty, parent != claim.parentSeriesStreamID { return false }
        return true
    }

    // MARK: - Anker

    /// Film (Zeilen des Streams) und Xtream-Elternserie: die Kennung, die der Anker trägt, gelesen in einer Klammer — der
    /// Kennungs-Stempel der Art ist davor und danach aktuell, der Generationsmarker bleibt über die Lesung stabil.
    /// `alsoInBracket` (Xtream: die gespeicherte Folgenliste) läuft nach der Ankerlesung und **vor** der zweiten
    /// Stempel-Lesung; liefert es `false`, gibt es keinen Beleg. `nil` = kein Beleg (auch ohne aktuellen Stempel).
    static func anchorKey(
        sourceID: UUID, kind: ChannelKind, anchorStreamID: String, in modelContext: ModelContext,
        hooks: Hooks? = nil, alsoInBracket: (() throws -> Bool)? = nil
    ) throws -> String? {
        let verdict = try anchorVerdict(
            sourceID: sourceID, kind: kind, anchorStreamID: anchorStreamID, in: modelContext,
            hooks: hooks, alsoInBracket: alsoInBracket
        )
        guard case .proven(let key) = verdict else { return nil }
        return key
    }

    enum AnchorVerdict { case proven(String), permanent, transient }

    /// Nur eine aktuelle Kennung kann einen Widerspruch belegen. Während der Heilung bleibt der Ausgang offen.
    static func anchorVerdict(
        sourceID: UUID, kind: ChannelKind, anchorStreamID: String, in modelContext: ModelContext,
        hooks: Hooks? = nil, alsoInBracket: (() throws -> Bool)? = nil
    ) throws -> AnchorVerdict {
        try ChannelFetch.readConsistently(
            sourceID: sourceID, kind: kind, in: modelContext, generationReader: hooks?.generationReader
        ) { generation in
            // Die Folgenliste ist unabhängig von der Kennungs-Heilung. Ihr Widerspruch bleibt endgültig.
            guard try ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: kind, in: modelContext) else {
                return try alsoInBracket?() == false ? .permanent : .transient
            }
            let anchors = try TitleAnchorCatalog.resolve(
                streamIDs: [anchorStreamID],
                scope: ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: generation),
                filter: .open(sourceID: sourceID, kind: kind), in: modelContext
            )
            let listHolds = try alsoInBracket?() ?? true
            hooks?.afterAnchor?()
            guard listHolds else { return .permanent }
            // Stempel erneut: Wich er ab, war die Kennung mitten in der Lesung nicht stabil.
            guard try ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: kind, in: modelContext) else { return .transient }
            guard let key = anchors[anchorStreamID]?.titleKey else { return .permanent }
            return .proven(key)
        }
    }

    /// **Ausgang des Belegs einer M3U-Folge**: Nur ein **vorübergehendes** Scheitern (Stempel nicht aktuell, vorgelesenes
    /// Verzeichnis nicht verwendbar, nicht stabile Lesung) darf der Ausfall-Zähler melden; ein fachlicher Widerspruch (Zeilen,
    /// Nummern, Verzeichnis) bleibt es auch bei einem späteren Versuch.
    enum M3UVerdict {
        case proven(titleKey: String, numbering: EpisodeNumbering)
        /// Gilt auch beim nächsten Versuch: Der Katalog widerspricht oder belegt nicht.
        case permanent
        /// Hängt vom Zeitpunkt ab: Der Beleg kann später gelingen.
        case transient
    }

    /// M3U-Folge: Die Katalogzeilen des Streams gehören eindeutig zu einer Serie und Gruppe und tragen dieselben
    /// Nummern (`expected`, falls gegeben; sonst müssen sie ein gültiges, gemeinsames Paar tragen); die Verzeichniszeilen
    /// dieser Serie tragen alle dieselbe Kennung. Gelesen in derselben Klammer wie `anchorKey`. `nil` = kein Beleg.
    static func m3uEpisode(
        sourceID: UUID, streamID: String, expected: EpisodeNumbering?, in modelContext: ModelContext, hooks: Hooks? = nil,
        directory: DirectoryRead = .inline
    ) throws -> (titleKey: String, numbering: EpisodeNumbering)? {
        let verdict = try m3uEpisodeVerdict(
            sourceID: sourceID, streamID: streamID, expected: expected, in: modelContext, hooks: hooks, directory: directory
        )
        guard case .proven(let titleKey, let numbering) = verdict else { return nil }
        return (titleKey, numbering)
    }

    /// Stream und Nummern sind unabhängig vom Verzeichnis. Ein fester Widerspruch hat Vorrang vor dessen Heilung.
    static func m3uEpisodeVerdict(
        sourceID: UUID, streamID: String, expected: EpisodeNumbering?, in modelContext: ModelContext, hooks: Hooks? = nil,
        directory: DirectoryRead = .inline
    ) throws -> M3UVerdict {
        try ChannelFetch.readConsistently(
            sourceID: sourceID, kind: .series, in: modelContext, generationReader: hooks?.generationReader
        ) { generation in
            let rows = try ChannelFetch.rowsByStreamIDs(
                chunk: [streamID], scope: ChannelFetch.Scope(sourceID: sourceID, kind: .series, activeGeneration: generation),
                fetch: { try modelContext.fetch($0) }
            )
            guard let shape = episodeShape(rows.map(CatalogRow.init), expected: expected) else { return .permanent }
            let (seriesKey, group, numbering) = (shape.identity.seriesKey, shape.identity.group, shape.numbering)
            guard try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: modelContext) else {
                return .transient
            }
            let lines: [String]
            switch directory {
            case .inline:
                lines = try directoryLines(
                    scope: SeriesFetch.Scope(sourceID: sourceID, activeGeneration: generation),
                    seriesKey: seriesKey, group: group, in: modelContext
                )
            case .prepared(let prepared):
                // Im Tor wird nicht gelesen: ein Verzeichnis fremder Generation oder gar keines heißt kein Beleg (vorübergehend).
                // Zusätzlich: Die Katalog-Revision ist unverändert und gerade (Änderungen unter derselben Generation, Schreiber im Tor).
                let revision = CatalogRevision.shared.value(sourceID: sourceID)
                guard let prepared, prepared.generation == generation, CatalogRevision.isQuiet(revision),
                      prepared.catalogRevision == revision
                else { return .transient }
                lines = prepared.titleKeys(seriesKey: seriesKey, group: group)
            }
            hooks?.afterAnchor?()
            guard try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: modelContext) else {
                return .transient
            }
            // Eine nicht leere Kennung, die alle Verzeichniszeilen gemeinsam tragen (`CachedSeries.titleKey` ist bei fehlender
            // Kennung leer: das ist kein Beleg); fehlt eine Zeile oder weicht eine ab, gibt es keinen Beleg. Sonst gilt
            // wörtlich die alte Regel („alle Zeilen tragen die behauptete Kennung“), der Vergleich bleibt beim Aufrufer.
            guard let titleKey = uniformKey(lines) else { return .permanent }
            return .proven(titleKey: titleKey, numbering: numbering)
        }
    }

    /// Die Verzeichniszeilen **einer Serien-Identität** (Serienschlüssel, gefaltete Gruppe) einer Generation. **Ohne Text im
    /// Prädikat:** SQLite vergleicht Strings bytegleich, Swift kanonisch; ein Vorfilter per Gleichheit ließe eine
    /// widersprechende Zeile in anderer Kodierung (NFC/NFD) aus, und ein Stempel entstünde trotz Widerspruch. Das Prädikat
    /// trägt nur Quelle und Generation (Index `[sourceID, generation]`), die Zuordnung passiert in Swift; gelesen werden nur
    /// die drei Spalten, die die Zuordnung braucht.
    static func directoryLines(
        scope: SeriesFetch.Scope, seriesKey: String, group: String?, in modelContext: ModelContext
    ) throws -> [String] {
        let sourceID = scope.sourceID
        let generation: UUID? = scope.activeGeneration
        var descriptor = FetchDescriptor<CachedSeries>(predicate: #Predicate {
            $0.sourceID == sourceID && $0.generation == generation
        })
        descriptor.propertiesToFetch = [\.seriesKey, \.groupTitle, \.titleKey]
        return try modelContext.fetch(descriptor)
            .filter { $0.seriesKey == seriesKey && folded($0.groupTitle) == group }
            .map(\.titleKey)
    }

    // MARK: - Verzeichnis vor dem Tor

    /// Woher `m3uEpisode` die Verzeichniszeilen nimmt: `inline` liest selbst (Baustein-Tests, kein Tor); `prepared` ist der
    /// Abspiel-Stempel im Nutzerdaten-Tor, der **nie liest** und nur ein vorher gelesenes Verzeichnis nutzt (`nil` heißt kein Beleg).
    enum DirectoryRead {
        case inline
        case prepared(StampDirectory?)
    }

    /// **Das Serienverzeichnis einer Quelle, vor dem Tor gelesen:** Kennungen je Serien-Identität (Serienschlüssel, gefaltete
    /// Gruppe; gleich nach Swift-Gleichheit, ohne Text im Store-Prädikat). Gilt nur für die Generation, unter der es gelesen
    /// wurde; wer es nutzt, prüft Generation und Verzeichnisstempel an der Schreibstelle frisch.
    struct StampDirectory: Sendable {
        let generation: UUID?
        /// Katalog-Revision der Quelle (`CatalogRevision`) vor und nach der Lesung: gleich und gerade (kein Schreiber im Katalog-Tor).
        let catalogRevision: UInt64
        /// Zahl der gelesenen Verzeichniszeilen.
        let rowCount: Int
        private let keysByIdentity: [StampDirectoryIdentity: [String]]

        fileprivate init(generation: UUID?, catalogRevision: UInt64, rows: [CachedSeries]) {
            self.generation = generation
            self.catalogRevision = catalogRevision
            rowCount = rows.count
            var map: [StampDirectoryIdentity: [String]] = [:]
            for row in rows {
                let identity = StampDirectoryIdentity(seriesKey: row.seriesKey, group: TitleProof.folded(row.groupTitle))
                map[identity, default: []].append(row.titleKey)
            }
            keysByIdentity = map
        }

        func titleKeys(seriesKey: String, group: String?) -> [String] {
            keysByIdentity[StampDirectoryIdentity(seriesKey: seriesKey, group: group)] ?? []
        }
    }

    /// Das Verzeichnis für den Abspiel-Stempel: genau eines je zuletzt genutzter Quelle im Speicher (`StampDirectoryCache`), nur bei
    /// frisch gleicher Generation, aktuellem Verzeichnisstempel und unveränderter Reset-Epoche wiederverwendet, sonst neu gelesen
    /// (`readDirectory`) und ersetzt. Ein nicht mehr aktueller Stempel oder eine fehlgeschlagene Lesung verwirft den Eintrag.
    static func cachedDirectory(sourceID: UUID, in modelContext: ModelContext, hooks: Hooks? = nil) throws -> StampDirectory? {
        let cache = StampDirectoryCache.current
        let epoch = ActivityQuiesce.current.epoch
        let generation = try ChannelFetch.activeGeneration(sourceID: sourceID, kind: .series, in: modelContext)
        guard try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: modelContext) else {
            cache.invalidate(sourceID: sourceID)
            return nil
        }
        let revision = CatalogRevision.shared.value(sourceID: sourceID)
        guard CatalogRevision.isQuiet(revision) else {
            cache.invalidate(sourceID: sourceID)
            return nil
        }
        if let cached = cache.lookup(
            sourceID: sourceID, generation: generation, epoch: epoch, catalogRevision: revision
        ) { return cached }
        let fresh = try readDirectory(sourceID: sourceID, in: modelContext, hooks: hooks)
        if let fresh { cache.store(fresh, sourceID: sourceID, epoch: epoch) } else { cache.invalidate(sourceID: sourceID) }
        return fresh
    }

    /// Liest das Verzeichnis **vor** dem Nutzerdaten-Tor und außerhalb jeder Katalogklammer. Generation (`readConsistently`) und
    /// Verzeichnisstempel müssen vor und nach der Lesung gleich und aktuell sein, sonst `nil` (kein Beleg).
    static func readDirectory(sourceID: UUID, in modelContext: ModelContext, hooks: Hooks? = nil) throws -> StampDirectory? {
        try ChannelFetch.readConsistently(
            sourceID: sourceID, kind: .series, in: modelContext, generationReader: hooks?.generationReader
        ) { generation in
            guard try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: modelContext) else { return nil }
            // Ein Schreiber im Katalog-Tor (ungerade Revision): die Zeilen sind im Umbau, kein Beleg.
            let revisionBefore = CatalogRevision.shared.value(sourceID: sourceID)
            guard CatalogRevision.isQuiet(revisionBefore) else { return nil }
            let wanted: UUID? = generation
            var descriptor = FetchDescriptor<CachedSeries>(predicate: #Predicate {
                $0.sourceID == sourceID && $0.generation == wanted
            })
            descriptor.propertiesToFetch = [\.seriesKey, \.groupTitle, \.titleKey]
            let rows = try modelContext.fetch(descriptor)
            let directory = StampDirectory(generation: generation, catalogRevision: revisionBefore, rows: rows)
            hooks?.afterDirectoryRead?()
            guard try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: modelContext) else { return nil }
            // Revision nach der Lesung unverändert, sonst war die Lesung nicht stabil.
            guard CatalogRevision.shared.value(sourceID: sourceID) == revisionBefore else { return nil }
            return directory
        }
    }

    /// Ein leerer Gruppentitel ist derselbe Eimer wie `nil`.
    static func folded(_ groupTitle: String?) -> String? {
        groupTitle.flatMap { $0.isEmpty ? nil : $0 }
    }

}

extension TitleProof {
    // MARK: - Folgenliste

    /// Urteil der gespeicherten Folgenliste über eine Folge.
    enum ListVerdict: Equatable {
        /// Keine Liste gespeichert: kein Widerspruch (die Serienseite hat die Folge eben aus einer geladenen Liste gebaut).
        case noList
        /// Nicht lesbar, alte Fassung, ohne die Folge, mit mehrdeutiger Folgen-Kennung oder mit ungültigen Nummern.
        case contradicts
        /// Die Liste nennt die Folge genau einmal, mit diesen Nummern.
        case confirms(EpisodeNumbering)
    }

    /// Die gespeicherte Folgenliste einer Elternserie, **einmal gelesen und dekodiert** (das Nachstempeln urteilt über viele
    /// Folgen derselben Serie und dekodiert sie nicht je Folge).
    enum EpisodeList {
        /// Keine Liste gespeichert.
        case none
        /// Die jüngste Liste hat eine alte Nutzlastfassung oder ist nicht lesbar.
        case unreadable
        case readable(SeriesEpisodeListPayload)
    }

    /// Die jüngste gespeicherte Liste der Elternserie (**nur sie**: das Alter der übrigen spielt keine Rolle).
    static func episodeList(parent: String, sourceID: UUID, in modelContext: ModelContext) throws -> EpisodeList {
        let rows = try modelContext.fetch(FetchDescriptor<CachedSeriesEpisodeList>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.seriesID == parent }
        ))
        guard let newest = rows.max(by: { $0.fetchedAt < $1.fetchedAt }) else { return .none }
        guard newest.payloadVersion == CachedSeriesEpisodeList.currentPayloadVersion,
              let list = try? JSONDecoder().decode(SeriesEpisodeListPayload.self, from: newest.payload)
        else { return .unreadable }
        return .readable(list)
    }

    /// A7: jüngste gespeicherte Liste der Elternserie; beschädigt, alte Fassung, mehrdeutig, Folge fehlt → `.contradicts`.
    /// **Das Alter spielt keine Rolle:** Auch eine ältere Liste, die widerspricht, zählt.
    static func episodeListVerdict(
        streamID: String, parent: String, sourceID: UUID, in modelContext: ModelContext, hooks: Hooks? = nil
    ) throws -> ListVerdict {
        episodeListVerdict(
            streamID: streamID, in: try episodeList(parent: parent, sourceID: sourceID, in: modelContext), hooks: hooks
        )
    }

    /// Das Urteil einer bereits gelesenen Liste über eine Folge (dieselbe Regel, ohne erneutes Lesen).
    static func episodeListVerdict(streamID: String, in stored: EpisodeList, hooks: Hooks? = nil) -> ListVerdict {
        switch stored {
        case .none: return .noList
        case .unreadable: return .contradicts
        case .readable(let list):
            guard let episodeID = Int(streamID) else { return .contradicts }
            var hits: [(season: Int?, number: Int?)] = []
            for season in list.seasons {
                for item in season.episodes where item.id == episodeID {
                    hits.append((item.season ?? season.number, item.episodeNum))
                }
            }
            hooks?.afterList?()
            guard hits.count == 1, let hit = hits.first, let season = hit.season, let number = hit.number,
                  let numbering = EpisodeNumbering(season: season, episode: number)
            else { return .contradicts }
            return .confirms(numbering)
        }
    }

    /// V2 b: Darf der Schreiber mit diesem Listenurteil belegen? Ohne Liste nur, wenn er keine verlangt (`requireList: false`,
    /// der Abspiel-Stempel); mit `requireList: true` verlangt die Regel `.confirms`. Ein Widerspruch erlaubt nie; eine
    /// bestätigende Liste muss zu den behaupteten Nummern passen, sofern der Schreiber welche behauptet.
    static func episodeListAllows(_ verdict: ListVerdict, claimed: EpisodeNumbering?, requireList: Bool) -> Bool {
        switch verdict {
        case .noList: return !requireList
        case .contradicts: return false
        case .confirms(let numbering): return claimed.map { $0 == numbering } ?? true
        }
    }
}

/// Serienschlüssel und gefaltete Gruppe einer Verzeichniszeile; gleich nach Swift-Gleichheit (`TitleProof.StampDirectory`).
struct StampDirectoryIdentity: Hashable, Sendable {
    let seriesKey: String
    let group: String?
}
