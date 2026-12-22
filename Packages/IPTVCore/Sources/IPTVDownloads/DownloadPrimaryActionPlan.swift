import Foundation
import IPTVModels

/// Die technische Primäraktion eines Download-Status. Texte und Symbole bleiben App-Aufgabe.
///
/// `allowsNewAttempt` kommt aus dem aktuellen UI-Kontext: Fehlt die Quelle, bleiben Verwaltung
/// und Abbruch möglich, aber ein gespeicherter Retry-Zustand wird nicht erneut gestartet.
public enum DownloadPrimaryActionPlan {
    public enum Action: Sendable, Equatable {
        case start
        case cancel
        case retry
        case remove
    }

    public static func action(
        status: DownloadStatus?,
        failureReason: DownloadFailureReason?,
        suspensionReason: DownloadSuspensionReason? = nil,
        allowsNewAttempt: Bool = true
    ) -> Action {
        switch status {
        case nil:
            return .start
        case .cancelled:
            return allowsNewAttempt ? .retry : .remove
        case .queued, .preparing, .downloading, .finishing, .preempting, .cancelling, .removing:
            return .cancel
        case .suspended where suspensionReason == .ownPlayback || suspensionReason == .remoteDevice:
            // Die Wiedergabe hat Vorfahrt (B-859 PR 2): Die Zeile setzt von selbst fort, sobald sie
            // endet. Ein „Jetzt fortsetzen" liefe ins Leere — die Quelle bleibt gesperrt —, also
            // bleibt nur der Abbruch wie bei jeder wartenden Zeile. Dasselbe gilt für ein anderes
            // Gerät, das den Zugang nutzt (B-860).
            return .cancel
        case .suspended:
            // „Jetzt fortsetzen" (B-859) läuft über dieselbe Absicht wie die Wiederholung: Sie
            // gibt die wartende Zeile frei, ohne ihren Versuch zu ersetzen.
            return allowsNewAttempt ? .retry : .remove
        case .interrupted, .failed:
            switch failureReason {
            case .unsupportedFormat, .sourceUnavailable:
                return .remove
            default:
                return allowsNewAttempt ? .retry : .remove
            }
        case .completed:
            return .remove
        }
    }
}

/// Trennt eine gespeicherte Quellen-Zuordnung von der Fähigkeit, einen neuen Download zu starten.
///
/// Eine bestehende Download-Zeile bleibt auch dann bedienbar, wenn ihre Quelle inzwischen entfernt
/// wurde. Für einen neuen Download muss dagegen genau diese Quelle noch verfügbar sein.
public enum DownloadControlAvailabilityPlan {
    public static func canStart(
        expectedSourceID: UUID?, availableSourceID: UUID?
    ) -> Bool {
        guard let expectedSourceID, let availableSourceID else { return false }
        return expectedSourceID == availableSourceID
    }

    public static func showsControl(
        hasExistingDownload: Bool, canStart: Bool
    ) -> Bool {
        hasExistingDownload || canStart
    }
}

/// Welche Rolle eine Zeile in der Download-Liste hat.
///
/// Nur eine fertige Datei ist ein Abspielziel. Jede andere Zeile bleibt dennoch bedienbar, weil
/// ihre Wischaktionen den Download abbrechen, wiederholen oder entfernen. Die Zeile selbst zu
/// deaktivieren würde diese Aktionen zusammen mit dem Abspielen sperren.
public enum DownloadRowInteractionPlan {
    public enum Mode: Sendable, Equatable {
        case playable
        case actionsOnly
    }

    public static func mode(for status: DownloadStatus) -> Mode {
        status == .completed ? .playable : .actionsOnly
    }
}
