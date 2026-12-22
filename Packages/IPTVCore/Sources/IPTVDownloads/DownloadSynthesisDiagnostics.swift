import Foundation
import OSLog
import IPTVModels

// B-676-Diagnose zum Synthese-Heilversuch — eigener Dateischnitt, **kein eigener Kanal**: Die
// Zeilen teilen sich `downloadDiagnosticsLogger` mit dem übrigen Download-Weg, damit am Gerät ein
// Filter genügt. Es gilt unverändert die Entwurfsregel aus dem Kopf von `DownloadDiagnostics.swift`.

/// Wie ein Synthese-Heilversuch ausgegangen ist (B-676 PR B, ADR 0004).
///
/// **Fast alle Ausgänge heißen „kein Heilweg" — jeder aus einem anderen Grund.** Am
/// Gerät ist genau diese Unterscheidung die ganze Auskunft: „der Anbieter leitet gar nicht weiter"
/// ist ein anderer Befund als „das Ziel ist kein Literal" oder „dieses Netz synthetisiert nicht".
/// Ein einzelnes „hat nicht geklappt" wäre für die Ursachensuche wertlos.
enum DownloadSynthesisOutcome: String, Sendable, Equatable {
    /// Ziel übersetzt, der Versuch startet mit umgeschriebener Adresse.
    case synthesized
    /// Die Vorauflösung bekam keine verwertbare Antwort — Frist oder Leitungsfehler.
    case prehopUnanswered
    /// Der Endpunkt liefert direkt statt weiterzuleiten. Dann gibt es kein Literal zu übersetzen.
    case noRedirect
    /// Der Anbieter weist ab (401/403). **Nie wiederholen** (B-654).
    case refused
    /// Keine oder kaputte Weiterleitungsadresse.
    case unusableLocation
    /// Die Kette war länger als der Hop-Deckel.
    case hopLimitReached
    /// Das Ziel ist kein striktes IPv4-Literal — ein Name wird vom Netz selbst übersetzt.
    case noLiteralTarget
    /// Dieses Netz liefert keine Übersetzung. Der Regelfall außerhalb von NAT64, und kein Fehler.
    case noSynthesis
    /// Die Umschreibung wurde verweigert — praktisch nur bei einem HTTPS-Ziel.
    case rewriteRefused
    /// Der Heilversuch hat nichts erbracht — die Zeile startet **roh** statt zu warten (B-719
    /// PR 1: Jeder Start im teuren Netz nimmt zuerst den Heilweg und fällt bei Misserfolg im
    /// selben Zug auf roh zurück, nie auf sichtbares Warten).
    case fellBackToRaw
    /// Die Netz-Epoche hat während des Heilwegs gewechselt. Das Ergebnis gehört einem Netz, in dem
    /// das Gerät nicht mehr ist — es wird verworfen, und die neue Epoche behält ihr volles Budget.
    case epochChanged
}

/// Ein Synthese-Heilversuch ist gelaufen (B-676 PR B).
///
/// **Keine Adresse, kein Host, kein Präfix** — nur die Versuchskennung und ein typisierter Ausgang
/// (ADR 0002). Das gilt gerade hier: Der ganze Vorgang handelt von Adressen, und genau deshalb darf
/// keine davon in einer Protokollzeile landen.
///
/// Höchstens eine Zeile je Versuch, und ein Heilversuch steht je Zeile und Netz-Epoche nur einmal
/// zu — die Menge ist damit strukturell gedeckelt.
func logDownloadSynthesis(attemptID: UUID, outcome: DownloadSynthesisOutcome) {
    downloadDiagnosticsLogger.info(
        """
        dl-synth attempt=\(attemptID, privacy: .public) \
        outcome=\(outcome.rawValue, privacy: .public)
        """
    )
}
