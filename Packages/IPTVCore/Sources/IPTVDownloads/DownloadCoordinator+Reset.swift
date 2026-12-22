import Foundation
import IPTVModels
import IPTVSync

extension DownloadCoordinator {
    /// Bricht den aktiven Transfer ab. Das Terminalereignis darf während der Sperre
    /// nicht speichern — deshalb fällt `activeAttempt` hier, nicht erst nach einem
    /// erfolgreichen Registry-Schreiben.
    public func cancelInFlightWork() async {
        guard let active = activeAttempt else { return }
        let attemptID = active.id
        await transport.cancel(attemptID: attemptID)
        clearActiveAttempt(attemptID)
    }
}

extension DownloadCoordinator: AppResetQuiesceParticipating {}
