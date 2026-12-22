import OSLog
import IPTVModels

// Die Ausnahmemeldungen desselben Download-Kanals — Lagen, die der Entwurf nicht vorsieht.
//
// Eigener Dateischnitt aus zwei Gründen. Erstens hält er `DownloadDiagnostics.swift` unter der
// Dateigrenze; zweitens sind diese Zeilen von anderer Art als die dortigen: Jene beschreiben einen
// erwarteten Verlauf, diese eine Lage, die es nicht geben sollte. Beide schreiben auf denselben
// Logger, damit ein Filter weiterhin den gesamten Weg zeigt.
//
// Die Entwurfsregel des Kanals gilt unverändert: Jedes Feld liegt an der Aufrufstelle vor, keine
// Zeile nennt eine Ursache, die sie nicht beobachtet hat, und interpoliert werden ausschließlich
// Anzahlen und `rawValue`s typisierter Aufzählungen (ADR 0002).

/// Woran der Startabgleich abgebrochen ist.
enum DownloadReconcileAbort: String, Sendable {
    /// Die erste Bestandsaufnahme der Zeilen konnte nicht gelesen werden.
    case rowRead
    /// Eine einzelne Zeile ließ sich nicht abgleichen.
    case row
    /// Das erneute Lesen nach den Übergängen scheiterte.
    case settledRead
}

/// Der Startabgleich hat abgebrochen — **die Zeile, die es bisher nicht gab.**
///
/// Bricht er ab, wird der Scheduler nie bereit: Die Warteschlange steht dann bis zum nächsten
/// Kaltstart, ohne dass ein Download startet. Sichtbar war davon bisher nur die Folge — eine
/// endlose Reihe `dl-idle reason=notReady` —, nie der Grund. Nach der Entwurfsregel dieses Kanals
/// nennt die Zeile ausschließlich die Stelle, an der abgebrochen wurde; **warum** das Lesen oder
/// der Übergang scheiterte, belegt die `dl-writeFailed`-Zeile daneben oder eben keine.
func logDownloadReconcileAborted(at abort: DownloadReconcileAbort) {
    downloadDiagnosticsLogger.error(
        "dl-reconcileAborted at=\(abort.rawValue, privacy: .public)"
    )
}
