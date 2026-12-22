import Foundation
import IPTVModels

extension DownloadCoordinator {

    /// Entfernt eine Download-Zeile nur dann, wenn sie beim atomaren Registry-Aufruf noch ruht.
    /// Aktive Zeilen werden weder in `.removing` überführt noch am Transport abgebrochen.
    public func removeIfIdle(id: UUID) async -> DownloadActionOutcome {
        guard !hasPlaybackLease(id: id), !hasPendingPlaybackLease(id: id) else {
            return .rejectedPlaybackActive
        }
        guard removingIDs.insert(id).inserted else { return .notApplicable }
        defer { removingIDs.remove(id) }

        guard let result = try? await registry.removeIfIdle(id: id), result.accepted else {
            return .notApplicable
        }
        await settle(result)
        await schedulePass()
        return .done
    }
}
