import Foundation
import SwiftData
import IPTVModels

/// **Xtream-Folgen des Nachstempelns** (B-908 P7-3b-1, Plan §31.2 C, Schritte 4 und 5c): Eine alte Fortschrittszeile einer
/// Xtream-Folge trägt weder Kennung noch Staffel und Folge noch Elternserie. Alle vier Felder kommen aus **einem** Beleg, der
/// gespeicherten Folgenliste der Elternserie (`TitleProof.episodeListVerdict`, V2 b: eine Liste muss die Folge bestätigen; ohne
/// Liste gibt es nichts). Es wird nie ein Netzabruf gemacht und keine Liste geholt (K5).
///
/// Der Index wird vor beiden Toren gelesen. Seine Revision gilt bis zum gemeinsamen Stapelabschluss.
extension TitleStamping {
    // MARK: - Planen

    /// Xtream-Folgen: Fortschritt der Art `.series` dieser Quelle, dem Kennung, Staffel, Folge oder Elternserie fehlt
    /// (`TitleProof.isComplete` mit Elternserie).
    static func xtreamEpisodePredicate(sourceID: UUID) -> Predicate<WatchProgress> {
        let series = ChannelKind.series.rawValue
        let scope: Predicate<WatchProgress> = #Predicate { $0.sourceID == sourceID && $0.kindRawValue == series }
        let keyEmpty: Predicate<WatchProgress> = #Predicate { $0.titleKey == nil || $0.titleKey == "" }
        let pairEmpty: Predicate<WatchProgress> = #Predicate { $0.seasonNumber == nil || $0.episodeNumber == nil }
        let parentEmpty: Predicate<WatchProgress> = #Predicate {
            $0.parentSeriesStreamID == nil || $0.parentSeriesStreamID == ""
        }
        return #Predicate {
            scope.evaluate($0) && (keyEmpty.evaluate($0) || pairEmpty.evaluate($0) || parentEmpty.evaluate($0))
        }
    }

    // MARK: - Index (außerhalb des Tors)

    struct EpisodeIndex: Sendable {
        let revision: UInt64
        /// Folgen-Kennung → Elternserie, nur eindeutige.
        var parents: [String: String] = [:]
        /// Kennungen, die in den jüngsten Listen zweier Serien stehen (kein Eintrag).
        var collisions: Set<String> = []
        /// Es gab mehr Serien mit Liste als `listDecodeCap`; was nicht im Index steht, ist unbearbeitet, nicht „ohne Liste“.
        var capped = false
    }

    private static let indexPageSize = 25

    /// Baut den Index aus den jüngsten Listen (jüngste Serie zuerst) für die gesuchten Folgen-Kennungen. Eine alte Fassung oder
    /// eine nicht lesbare Liste trägt nichts bei und wird nie durch eine ältere Liste derselben Serie ersetzt.
    func buildEpisodeIndex(run: Run, revision: UInt64, ids: [PersistentIdentifier]) throws -> EpisodeIndex {
        var index = EpisodeIndex(revision: revision)
        Self.seam(.index)
        let sourceID = run.sourceID
        let context = ModelContext(modelContainer)
        context.autosaveEnabled = false
        var wanted = Set<String>()
        for start in stride(from: 0, to: ids.count, by: run.limits.pageSize) {
            try Task.checkCancellation()
            let page = Array(ids[start..<min(start + run.limits.pageSize, ids.count)])
            wanted.formUnion(try Self.streamIDs(of: page, in: context))
        }
        var seen = Set<String>()
        var decoded = 0
        var offset = 0
        while true {
            try Task.checkCancellation()
            var query = FetchDescriptor<CachedSeriesEpisodeList>(
                predicate: #Predicate { $0.sourceID == sourceID }, sortBy: [SortDescriptor(\.fetchedAt, order: .reverse)]
            )
            query.fetchLimit = Self.indexPageSize
            query.fetchOffset = offset
            let page = try context.fetch(query)
            offset += page.count
            for row in page where seen.insert(row.seriesID).inserted {
                guard decoded < run.limits.listDecodeCap else { index.capped = true; return index.withoutCollisions }
                decoded += 1
                guard row.payloadVersion == CachedSeriesEpisodeList.currentPayloadVersion,
                      let list = try? JSONDecoder().decode(SeriesEpisodeListPayload.self, from: row.payload) else { continue }
                for season in list.seasons {
                    for episode in season.episodes {
                        guard let id = episode.id.map(String.init), wanted.contains(id), !index.collisions.contains(id)
                        else { continue }
                        if let known = index.parents[id], known != row.seriesID {
                            index.collisions.insert(id)
                        } else {
                            index.parents[id] = row.seriesID
                        }
                    }
                }
            }
            if page.count < Self.indexPageSize { return index.withoutCollisions }
        }
    }

    // MARK: - Beleg (im Tor)

    private final class ProofState {
        var lists: [String: TitleProof.EpisodeList] = [:]
        var verdict = TitleProof.ListVerdict.noList
    }

    func proveXtreamEpisodes(
        _ ids: [PersistentIdentifier], run: Run, context: ModelContext, index: EpisodeIndex
    ) throws -> [ProvedGroup] {
        let sourceID = run.sourceID
        let (streams, identities) = try progressIdentities(ids, kind: .series, sourceID: sourceID, context: context)
        let state = ProofState()
        var proved: [ProvedGroup] = []
        for streamID in streams {
            let rows = identities[streamID] ?? []
            let incomplete = rows.filter { !TitleProof.isComplete($0, episode: true, parent: true) }
            guard !incomplete.isEmpty, let parent = index.parents[streamID] else { continue }
            let claimed = rows.compactMap { row in
                row.seasonNumber.flatMap { season in row.episodeNumber.flatMap { EpisodeNumbering(season: season, episode: $0) } }
            }.first
            state.verdict = .noList
            let outcome = try anchor(kind: .series, streamID: parent, run: run, context: context) {
                let verdict = TitleProof.episodeListVerdict(
                    streamID: streamID, in: try Self.listMemo(parent, state: state, sourceID: sourceID, context: context),
                    hooks: Self.proofHooks
                )
                state.verdict = verdict
                return TitleProof.episodeListAllows(verdict, claimed: claimed, requireList: true)
            }
            guard case .key(let key) = outcome, case .confirms(let numbering) = state.verdict,
                  let claim = Self.progressClaim(
                    key: key, numbering: numbering, streamID: streamID, kind: .series, sourceID: sourceID, parent: parent
                  ),
                  rows.allSatisfy({ TitleProof.agrees($0, with: claim) }) else { continue }
            proved.append(ProvedGroup(count: incomplete.count) {
                incomplete.filter {
                    SyncedTitleFields.fill(
                        $0, titleKey: key, seasonNumber: numbering.season, episodeNumber: numbering.episode,
                        parentSeriesStreamID: parent
                    )
                }.count
            })
        }
        return proved
    }

    /// Je Elternserie einmal gelesen und dekodiert, auch wenn der Stapel viele ihrer Folgen trägt (NX7).
    private static func listMemo(_ parent: String, state: ProofState, sourceID: UUID, context: ModelContext) throws -> TitleProof.EpisodeList {
        if let known = state.lists[parent] { return known }
        Self.seam(.list)
        let read = try TitleProof.episodeList(parent: parent, sourceID: sourceID, in: context)
        state.lists[parent] = read
        return read
    }
}

private extension TitleStamping.EpisodeIndex {
    /// Kollisionen heißen kein Eintrag.
    var withoutCollisions: Self {
        var copy = self
        for id in collisions { copy.parents[id] = nil }
        return copy
    }
}
