import Foundation

/// Rennt `operation` gegen ein Zeitlimit (B-520, Task 8 — ursprünglich um den `connect`-Schritt der
/// iOS-Sender-Kopplung in `CredentialPairingScanView`; seit dem W2-Fix auch für das kurze
/// Pro-Verbindung-Zeitlimit in `ReceiverCoordinator`, später auch für das
/// kurze Zeitlimit auf die ERSTE `.need`-Nachricht in `SenderCoordinator.run`). Jeder Aufrufer bindet
/// bewusst nur EINEN kurzen Teilschritt ein — die jeweils anschließende, potenziell beliebig lange
/// Nutzer-Interaktion (Bestätigungsdialog) läuft NIE durch diese Funktion.
///
/// **Structured Concurrency:** läuft als `withThrowingTaskGroup`-Race zwischen
/// `operation` und einem Sleep-Timer — das war ursprünglich NICHT möglich, weil
/// `NetworkPairingTransport.connect(to:)` an einem simplen `withCheckedThrowingContinuation` OHNE
/// `withTaskCancellationHandler` hing: `group.cancelAll()` hätte den Operation-Kind-Task zwar als
/// abgebrochen markiert, die hängende Continuation aber nie bedient — und eine `TaskGroup` wartet
/// beim Verlassen ihres Scopes IMMER auf alle Kind-Tasks, auch abgebrochene, solange sie kooperativ
/// nie auf die Cancellation reagieren. `connect(to:)` ist jetzt selbst über
/// `withTaskCancellationHandler` (`ConnectCancellation`) cancellation-fähig: eine Cancellation baut
/// den `NWBrowser` sofort ab und bedient die eigene Continuation mit `CancellationError`, der
/// Operation-Kind-Task kehrt also zeitnah zurück — der TaskGroup-Ansatz ist damit sicher und ersetzt
/// die vorherigen zwei UNSTRUKTURIERTEN `Task`s (Verstoß gegen die Structured-Concurrency-Regel).
public enum PairingTimeout {
    public static func run<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                throw PairingTransportError.timedOut
            }
            defer { group.cancelAll() }
            // Der zuerst fertige Kind-Task entscheidet: `operation`s Erfolg/Fehler ODER der
            // Timeout-Fehler des Sleep-Tasks. `cancelAll()` (im `defer`) bricht danach den jeweils
            // anderen, noch laufenden Kind-Task ab — bei `operation` propagiert das dank
            // `withTaskCancellationHandler` bis in `NetworkPairingTransport.connect(to:)` hinein.
            // `next()` liefert `nil` nur, wenn BEIDE Kind-Tasks bereits konsumiert wurden — bei genau
            // zwei frisch gestarteten Tasks beim ersten Aufruf praktisch unerreichbar; kein
            // ungeprüfter Force-Unwrap, stattdessen ein wohldefinierter Fallback-Fehler.
            guard let result = try await group.next() else {
                throw PairingTransportError.timedOut
            }
            return result
        }
    }
}
