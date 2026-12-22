import Foundation
import SwiftData
import IPTVModels

extension TitleStamping {
    /// Wie oft der Index der Folgenlisten in einem Lauf neu gebaut wird, bevor der Lauf endet.
    static let maxIndexRebuilds = 2

    struct EvidenceCache {
        var directory: TitleProof.StampDirectory?
        var index: EpisodeIndex?
    }

    struct BatchInputs: Sendable {
        let m3u: M3UEvidence?
        let index: EpisodeIndex?
    }

    func runClass(
        _ cls: StampClass, _ ids: [PersistentIdentifier], run: Run, cache: inout EvidenceCache, report: inout Report
    ) async throws -> Bool {
        var rebuilds = 0
        var offset = 0
        while offset < ids.count {
            try Task.checkCancellation()
            let stamped = report.progressStamped + report.favoritesStamped
            guard stamped < run.limits.stampCap else { report.cappedEarly = true; return true }
            if cls == .xtreamEpisode, cache.index == nil {
                let revision = CatalogRevision.shared.value(sourceID: run.sourceID)
                guard CatalogRevision.isQuiet(revision) else { report.ended = .catalog; return true }
                let index = try buildEpisodeIndex(run: run, revision: revision, ids: ids)
                Self.seam(.afterIndex)
                report.cappedEarly = report.cappedEarly || index.capped
                cache.index = index
            }
            let batch = Array(ids[offset..<min(offset + run.limits.batchSize, ids.count)])
            let result = try await runPrepared(cls, batch, run: run, remaining: run.limits.stampCap - stamped, cache: &cache)
            try Task.checkCancellation()
            report.add(result.stamped, to: cls)
            report.cappedEarly = report.cappedEarly || result.capped
            if result.ended == .lists, rebuilds < Self.maxIndexRebuilds {
                rebuilds += 1
                cache.index = nil
                continue
            }
            if let reason = result.ended { report.ended = reason; return true }
            offset += batch.count
            await Task.yield()
        }
        return false
    }

    private func runPrepared(
        _ cls: StampClass, _ batch: [PersistentIdentifier], run: Run, remaining: Int, cache: inout EvidenceCache
    ) async throws -> BatchResult {
        for _ in 0..<2 {
            let evidence = try Self.isM3U(cls)
                ? prepareEvidence(run: run, cached: &cache.directory, episodes: cls == .m3uEpisode ? batch : nil)
                : nil
            if let reason = evidence?.ended { return BatchResult(ended: reason) }
            let inputs = BatchInputs(m3u: evidence, index: cache.index)
            if let index = inputs.index, CatalogRevision.shared.value(sourceID: run.sourceID) != index.revision {
                return BatchResult(ended: .lists)
            }
            let result = try await SourceWriteGate.withExclusiveAccess(sourceID: run.sourceID, on: .syncedUserData) {
                () throws -> BatchResult in
                let entered = Self.gateEntered()
                defer { Self.gateLeft(since: entered) }
                return try await runBatch(cls, batch, run: run, remaining: remaining, inputs: inputs)
            }
            if !result.stale { return result }
        }
        return BatchResult(ended: .catalog)
    }

}
