import Foundation
import SwiftData
import IPTVModels

/// Die Form des Einstiegs: eine Xtream-Serie (Elternserie je Folge) oder eine M3U-Verzeichnisidentität (keine Elternserie).
enum EpisodeStandForm {
    case xtream(TitleEntryRef)
    case m3u(SeriesDirectoryRef, titleKey: String)

    /// `nil` heißt: Der Einstieg hat keinen Folgenstand (Film, oder ein Verzeichnis-Einstieg ohne Suchkennung).
    init?(entry: TitleEntryRef, directoryTitleKey: String?) {
        switch entry {
        case .film:
            return nil
        case .series:
            self = .xtream(entry)
        case .directory(let ref):
            guard let titleKey = directoryTitleKey, !titleKey.isEmpty else { return nil }
            self = .m3u(ref, titleKey: titleKey)
        }
    }
}

/// Was das Deck des Einstiegs für die Zurechnung hergibt: die Kennung des Titels und die freien Fassungen.
struct EpisodeStandDeck {
    let titleKey: String
    /// Xtream: die Serien-Kennungen der Fassungen.
    let versionStreamIDs: Set<String>
    /// M3U: die Verzeichnisidentitäten der Fassungen.
    let identities: Set<SeriesDirectoryRef>
}

/// Alles, was die Zurechnung eines Versuchs braucht.
struct EpisodeStandPlan {
    let sourceID: UUID
    let form: EpisodeStandForm
    let deck: EpisodeStandDeck
    let bracket: ChannelCacheRepository.Bracket
    let enforcing: Bool
    /// Die einzeln gesperrten Folgen-Kennungen der Quelle (Art `.series`); leer ohne greifende Sperrliste.
    let lockedIDs: Set<String>
}

/// **Zurechnung der Folgenstände** (B-908 P5d-2, Plan §29.29.2 B Schritte 4 und 5): welche Fortschrittszeilen einer anderen
/// Fassung des Titels gehören — nur über `TitleMembership`, `TitleLedger` und `EpisodeListEvidence`, keine zweite Regel.
extension ChannelCacheRepository {
    /// Das Deck des Einstiegs in der Klammer des Versuchs; `nil` heißt „keine zweite Fassung, nichts zu lesen“.
    static func episodeStandDeck(
        _ form: EpisodeStandForm, bracket: Bracket, probe: DeckReadProbe, context: ModelContext
    ) throws -> EpisodeStandDeck? {
        switch form {
        case .xtream(let entry):
            guard case .deck(let deck) = try readDeck(entry: entry, in: bracket, probe: probe, context: context),
                  deck.versions.count > 1 else { return nil }
            return EpisodeStandDeck(
                titleKey: deck.scope.titleKey, versionStreamIDs: Set(deck.versions.map(\.streamID)), identities: []
            )
        case .m3u(let ref, let titleKey):
            guard case .deck(let deck) = try readDirectoryDeck(
                entry: ref, titleKey: titleKey, in: bracket, probe: probe, context: context
            ), deck.versions.count > 1 else { return nil }
            return EpisodeStandDeck(
                titleKey: titleKey, versionStreamIDs: [], identities: Set(deck.versions.compactMap(SeriesDirectoryRef.init))
            )
        }
    }

    /// Schritt 4: die Kandidaten. Offene Kennung oder Elternserie, kein oder ein ungültiges Paar fallen heraus.
    static func episodeCandidates(_ streams: [TitleLedgerStream], plan: EpisodeStandPlan) -> [TitleLedgerStream] {
        streams.filter { stream in
            guard !stream.titleKey.isOpen, !stream.parentSeriesStreamID.isOpen, let pair = stream.episode.resolved,
                  EpisodeNumbering(season: pair.season, episode: pair.number) != nil else { return false }
            guard winnerCarriesIdentity(stream, pair: pair, form: plan.form) else { return false }
            switch plan.form {
            case .xtream(let entry):
                guard let parent = stream.parentSeriesStreamID.resolved else { return false }
                // Invariante: Eine Xtream-Folge braucht eine **gesetzte** Titelkennung. Der Schreiber stempelt die Elternserie nur
                // zusammen mit einer Kennung; eine Zeile mit Elternserie ohne Kennung ließe sich bei wiederverwendeter
                // Serien-Kennung (anderer Katalog) einem fremden Titel zurechnen.
                guard case .value = stream.titleKey else { return false }
                return parent != entry.channelStreamID && plan.deck.versionStreamIDs.contains(parent)
            case .m3u:
                guard stream.parentSeriesStreamID == .unset else { return false }
                switch stream.titleKey {
                case .unset: return true
                case .value(let key): return key == plan.deck.titleKey
                case .open: return false
                }
            }
        }
    }

    /// **Der ausgegebene Wert trägt seine Identität selbst** (streng: ganze Folge raus). Der Gewinner
    /// eines Streams ist die jüngste Zeile über alle Duplikate (`TitleLedger.streams`), Kennung, Elternserie und Paar sind
    /// dagegen über **alle** Duplikate gefaltet. Trägt der Gewinner diese Werte nicht selbst (ein älteres, gestempeltes
    /// Duplikat liefert sie einer jüngeren, ungestempelten Zeile), fällt der ganze Stream heraus: Der Stand, der ausgegeben
    /// würde, gehört dem Titel nicht nachweislich. Verlangt ist Gleichheit mit den gefalteten Werten — Kennung und Paar,
    /// bei Xtream die Elternserie, bei M3U **keine** Elternserie (eine leere Kennung bleibt dort erlaubt, solange auch der
    /// Gewinner keine trägt).
    static func winnerCarriesIdentity(
        _ stream: TitleLedgerStream, pair: TitleEpisode, form: EpisodeStandForm
    ) -> Bool {
        let winner = stream.winner
        func normalized(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
        guard normalized(winner.titleKey) == stream.titleKey.resolved,
              winner.seasonNumber == pair.season, winner.episodeNumber == pair.number else { return false }
        return normalized(winner.parentSeriesStreamID) == stream.parentSeriesStreamID.resolved
    }

    /// Die fremden Stände je (Staffel, Folge); `nil` heißt: Das Ergebnis ist `.own`.
    static func episodeForeignStands(
        _ streams: [TitleLedgerStream], plan: EpisodeStandPlan, probe: EpisodeStandProbe, context: ModelContext
    ) throws -> [EpisodeNumbering: TitleEpisodeStand]? {
        // Einzelsperre zuerst (F1, F-24): Der exakte Schlüssel der Folge entscheidet, ohne Katalogabfrage.
        let defined = episodeCandidates(streams, plan: plan)
        // Deckel (F10): vor jeder Listen- und Kataloglesung.
        guard defined.count <= episodeCandidateCap else { return nil }
        let candidates = defined.filter { !plan.lockedIDs.contains($0.streamID) }
        let members: [TitleLedgerStream]
        var lists: [String: EpisodeListEvidence.Stored] = [:]
        switch plan.form {
        case .xtream:
            members = candidates.filter { stream in
                TitleMembership.titleKey(
                    rowKey: stream.titleKey.resolved, anchor: .present(key: plan.deck.titleKey, free: true),
                    enforcing: plan.enforcing
                ) == plan.deck.titleKey
            }
            // N6: Je fremder Elternserie mit zugerechneten Kandidaten die Liste einmal lesen und einmal dekodieren.
            for parent in Set(members.compactMap { $0.parentSeriesStreamID.resolved }).sorted() {
                lists[parent] = try episodeListStored(parent: parent, sourceID: plan.sourceID, probe: probe, context: context)
            }
        case .m3u(let entryRef, _):
            // Der Einstieg selbst fällt als Ergebnis `.own` aus, wenn seine Identität nicht eindeutig ist (F8).
            guard let attributed = try m3uMembers(candidates, entry: entryRef, plan: plan, probe: probe, context: context)
            else { return nil }
            members = attributed
        }
        let evaluated = TitleLedger.evaluateEpisodes(streams: members) { stream, pair in
            probe.memberAsked?()
            guard case .xtream = plan.form else { return true }
            guard let parent = stream.parentSeriesStreamID.resolved, let stored = lists[parent] else { return false }
            let verdict = EpisodeListEvidence.verdict(stored, episodeStreamID: stream.streamID, episode: pair)
            return EpisodeListEvidence.allows(verdict, policy: EpisodeListEvidence.readPolicy)
        }
        var foreign: [EpisodeNumbering: TitleEpisodeStand] = [:]
        for (pair, row) in evaluated {
            guard let numbering = EpisodeNumbering(season: pair.season, episode: pair.number) else { continue }
            foreign[numbering] = TitleEpisodeStand(
                streamID: row.streamID, positionSeconds: row.positionSeconds, durationSeconds: row.durationSeconds,
                updatedAt: row.updatedAt, finished: row.finished
            )
        }
        return foreign
    }

    /// Die jüngste gespeicherte Folgenliste der Elternserie, einmal vollständig dekodiert (`EpisodeListEvidence.stored`).
    private static func episodeListStored(
        parent: String, sourceID: UUID, probe: EpisodeStandProbe, context: ModelContext
    ) throws -> EpisodeListEvidence.Stored {
        try Task.checkCancellation()
        var descriptor = FetchDescriptor<CachedSeriesEpisodeList>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.seriesID == parent }
        )
        descriptor.includePendingChanges = false
        let rows = try context.fetch(descriptor)
        probe.listRead?(parent)
        return EpisodeListEvidence.stored(EpisodeListEvidence.newest(rows.map(EpisodeListEvidence.Row.init)))
    }

    // MARK: - M3U

    /// **M3U-Zurechnung** (Plan §29.29.2 B Schritt 5): Eine Folge gehört zu einer fremden Fassung, wenn ihre Katalogzeilen
    /// (in Bündeln zu 50, aus Generation und Filter der Klammer) **eindeutig** zu einer Verzeichnisidentität gehören, die
    /// eine Fassung des Decks und nicht der Einstieg ist, alle Zeilen des Streams frei sind und die Katalognummern dem
    /// gespeicherten Paar gleichen. **F8:** Je fremder Identität mit Kandidaten und für den Einstieg werden **alle**
    /// Verzeichniszeilen der Identität gelesen; tragen nicht alle die Kennung des Decks, zählt die Fassung nicht — beim
    /// Einstieg ist das Ergebnis `nil` (`.own`). Eine Folgenliste gibt es hier nie.
    private static func m3uMembers(
        _ candidates: [TitleLedgerStream], entry: SeriesDirectoryRef, plan: EpisodeStandPlan,
        probe: EpisodeStandProbe, context: ModelContext
    ) throws -> [TitleLedgerStream]? {
        guard !candidates.isEmpty else { return [] }
        let scope = ChannelFetch.Scope(sourceID: plan.sourceID, kind: .series, activeGeneration: plan.bracket.generation)
        var rowsByStream: [String: [CachedChannel]] = [:]
        let ids = candidates.map(\.streamID)
        var index = 0
        while index < ids.count {
            try Task.checkCancellation()
            let chunk = Array(ids[index..<min(index + TitleAnchorCatalog.chunkSize, ids.count)])
            probe.catalogChunkRead?(chunk.count)
            for row in try ChannelFetch.rowsByStreamIDs(chunk: chunk, scope: scope, fetch: { try context.fetch($0) }) {
                rowsByStream[row.streamID, default: []].append(row)
            }
            index += TitleAnchorCatalog.chunkSize
        }
        var attributed: [(stream: TitleLedgerStream, identity: SeriesDirectoryRef)] = []
        for stream in candidates {
            guard let identity = m3uIdentity(of: stream, rows: rowsByStream[stream.streamID] ?? [], plan: plan),
                  identity != entry else { continue }
            attributed.append((stream, identity))
        }
        guard !attributed.isEmpty else { return [] }
        // F8: alle Zeilen der Identität, nicht nur die des Decks.
        guard try identityHolds(entry, plan: plan, probe: probe, context: context) else { return nil }
        var holds: [SeriesDirectoryRef: Bool] = [:]
        for identity in Set(attributed.map(\.identity)) {
            holds[identity] = try identityHolds(identity, plan: plan, probe: probe, context: context)
        }
        return attributed.filter { holds[$0.identity] == true }.map(\.stream)
    }

    /// Die Verzeichnisidentität einer M3U-Folge, oder `nil`, wenn sie nicht zählt (keine Zeile, mehrere Serienschlüssel oder
    /// Gruppen, ungleiche Nummern, eine nicht freie Zeile, keine Fassung des Decks).
    private static func m3uIdentity(
        of stream: TitleLedgerStream, rows: [CachedChannel], plan: EpisodeStandPlan
    ) -> SeriesDirectoryRef? {
        guard !rows.isEmpty, let pair = stream.episode.resolved else { return nil }
        let seriesKeys = Set(rows.map { $0.seriesKey ?? "" })
        let groups = Set(rows.map { foldedGroup($0.groupTitle) })
        guard seriesKeys.count == 1, let seriesKey = seriesKeys.first, !seriesKey.isEmpty,
              groups.count == 1, let group = groups.first,
              rows.allSatisfy({ $0.seasonNumber == pair.season && $0.episodeNumber == pair.number }),
              rows.allSatisfy({ plan.bracket.filter.allows(streamID: $0.streamID, groupTitle: foldedGroup($0.groupTitle)) })
        else { return nil }
        let identity = SeriesDirectoryRef(sourceID: plan.sourceID, groupTitle: group, seriesKey: seriesKey)
        return plan.deck.identities.contains(identity) ? identity : nil
    }

    /// Alle Verzeichniszeilen der Identität (ohne Deckel) tragen die Kennung des Decks.
    private static func identityHolds(
        _ identity: SeriesDirectoryRef, plan: EpisodeStandPlan, probe: EpisodeStandProbe, context: ModelContext
    ) throws -> Bool {
        try Task.checkCancellation()
        var descriptor = SeriesFetch.byIdentity(
            scope: SeriesFetch.Scope(sourceID: plan.sourceID, activeGeneration: plan.bracket.generation),
            seriesKey: identity.seriesKey, groupTitle: identity.groupTitle
        )
        descriptor.fetchLimit = nil
        probe.directoryIdentityRead?()
        let lines = try context.fetch(descriptor)
        return !lines.isEmpty && lines.allSatisfy { $0.titleKey == plan.deck.titleKey }
    }

    /// Ein leerer Gruppentitel ist derselbe Eimer wie `nil`.
    private static func foldedGroup(_ groupTitle: String?) -> String? {
        groupTitle.flatMap { $0.isEmpty ? nil : $0 }
    }
}
