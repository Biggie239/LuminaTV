import Foundation

/// Ergebnis einer iOS-Bestätigungs-Continuation (`ConfirmationCancellation`) — drei Ausgänge statt
/// eines einzigen `Bool`.
///
/// B-520/B-531: vorher lieferte `cancel()` (Task-Cancellation, z. B.
/// Zurück-navigieren am iPhone während der Dialog offen ist) DASSELBE `false` wie ein expliziter
/// Ablehnen-Tap. `SenderCoordinator.run` konnte beide Fälle nicht unterscheiden und versuchte in
/// BEIDEN ein `.declined`-Frame zu senden — bei einer Task-Cancellation lief dieses `channel.send`
/// aber in einer bereits abgebrochenen Task, worauf `NWConnection` (via seinen eigenen
/// Cancellation-Handler) die Verbindung abbrechen kann, BEVOR das Frame das Netz erreicht. Die
/// Apple TV wartete dann bis zur Gesamt-Deadline statt sofort „Am iPhone abgebrochen" zu zeigen.
/// `.cancelled` macht diesen dritten Ausgang jetzt explizit — `confirmTransfer` übersetzt ihn in
/// einen geworfenen `CancellationError`, der durch `SenderCoordinator.run` propagiert (statt ein
/// zum Scheitern verurteiltes `.declined` zu senden).
public enum ConfirmationResolution: Sendable, Equatable {
    /// Nutzerin hat „Senden" bestätigt.
    case confirmed
    /// Nutzerin hat EXPLIZIT abgelehnt (Dialog-Button „Abbrechen", Dialog-System-Dismiss, oder der
    /// sichtbare „Abbrechen"-Button im Bestätigungsschritt, B-531) — die umgebende Task lebt dabei
    /// noch, ein `.declined`-Frame darf/soll gesendet werden.
    case declined
    /// Die Bestätigung wurde NICHT durch eine Nutzer-Aktion aufgelöst, sondern durch eine
    /// Task-Cancellation (View verlassen, erneuter Scan) — der Aufrufer darf dies NICHT wie
    /// `.declined` behandeln, s. Typ-Doku oben.
    case cancelled
}

/// Cancellation-sicherer Halter für eine nicht-werfende Bestätigungs-Continuation
/// (`CheckedContinuation<ConfirmationResolution, Never>`), die bei Abbruch mit `.cancelled`
/// aufgelöst werden soll.
///
/// Verwendet von `CredentialPairingScanView.confirmTransfer` (B-520): dort
/// wartet die iOS-Senderseite auf den Bestätigungs-Tap der Nutzerin, während der umgebende
/// `.task(id:)` jederzeit abbrechen kann (View verlassen, erneuter Scan). Als reine, von SwiftUI/
/// `Network` unabhängige Typ hier im Package statt als private Nested-Type in der View, damit sie
/// ohne View-`@State`-Umgebung oder echte Netzwerk-Fixtures unit-testbar ist (s.
/// `ConfirmationCancellationTests`).
///
/// Spiegelt exakt das `cancelledBeforeRegistration`-Muster von
/// `NetworkPairingTransport.ConnectCancellation` (dort für den `NWBrowser`-Verbindungsaufbau, hier
/// für die Nutzer-Bestätigung) und deckt beide möglichen Cancellation-Zeitpunkte ab:
/// - Cancellation NACH `register(_:)`: `cancel()` findet die Continuation vor und bedient sie
///   direkt mit `.cancelled`.
/// - Cancellation VOR `register(_:)` (Swift ruft `onCancel` bei `withTaskCancellationHandler` für
///   einen bereits abgebrochenen Task laut Dokumentation SOFORT auf, noch bevor der
///   `operation`-Zweig überhaupt läuft): `cancel()` merkt sich das in
///   `cancelledBeforeRegistration`; die kurz danach folgende `register(_:)` bedient die
///   Continuation dann selbst sofort mit `.cancelled`, statt für immer zu warten.
///
/// In beiden Fällen läuft die Continuation über GENAU einen Pfad GENAU EINMAL auf (Lock-
/// geschützt) — kein Doppel-`resume` (würde crashen), kein Leak.
public final class ConfirmationCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ConfirmationResolution, Never>?
    private var resolved = false
    private var cancelledBeforeRegistration = false

    public init() {}

    /// Registriert die frisch erzeugte Continuation. War `cancel()` bereits VOR dieser
    /// Registrierung dran, wird sofort mit `.cancelled` bedient statt für immer zu warten.
    public func register(_ continuation: CheckedContinuation<ConfirmationResolution, Never>) {
        lock.lock()
        guard !cancelledBeforeRegistration else {
            lock.unlock()
            continuation.resume(returning: .cancelled)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    /// Liefert `true`, wenn DIESER Aufruf die Continuation bedienen durfte (z. B. ein Button-Tap
    /// oder ein Dialog-System-Dismiss) — jeder weitere Aufruf (inkl. `cancel()`) ist danach ein
    /// No-op. Löst IMMER mit `.confirmed`/`.declined` auf, NIE mit `.cancelled` — das bleibt
    /// `cancel()` vorbehalten (echte Task-Cancellation, keine Nutzer-Aktion).
    @discardableResult
    public func resume(_ confirmed: Bool) -> Bool {
        lock.lock()
        guard !resolved, let continuation else {
            lock.unlock()
            return false
        }
        resolved = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(returning: confirmed ? .confirmed : .declined)
        return true
    }

    /// `onCancel`-Handler: bedient eine bereits wartende Continuation mit `.cancelled` — oder
    /// merkt sich den Abbruch für eine noch nicht registrierte Continuation (s. Typ-Doku).
    public func cancel() {
        lock.lock()
        guard !resolved else {
            lock.unlock()
            return
        }
        resolved = true
        let pending = continuation
        continuation = nil
        cancelledBeforeRegistration = (pending == nil)
        lock.unlock()
        pending?.resume(returning: .cancelled)
    }
}
