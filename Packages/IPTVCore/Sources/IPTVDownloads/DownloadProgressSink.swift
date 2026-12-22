import Foundation
import IPTVModels

/// **Wohin der Download-Aktor seinen sichtbaren Fortschritt meldet** (B-678).
///
/// Ein eigenes Protokoll statt einer Closure, aus zwei Gründen. Erstens hat die Naht **zwei**
/// Verben — melden und räumen —, und ein Paar von Closures am Initialisierer wäre die Sorte
/// Schnittstelle, bei der man beim nächsten Aufrufer eine vergisst. Zweitens macht der Typ die
/// Erwartung explizit: Der Empfänger lebt auf dem Hauptakteur, denn er bedient eine Anzeige.
///
/// Das Paket kennt nur dieses Protokoll; wer es erfüllt, entscheidet die App. `DownloadLiveProgress`
/// ist die Umsetzung, die sie dafür mitbringt — und erklärt die Konformität an der Klasse selbst
/// (B-713), weil `Sendable` sonst als nachträgliche Zusage in einer fremden Datei stünde.
@MainActor
public protocol DownloadProgressSink: Sendable {
    func record(bytes: Int64, forAttempt attemptID: UUID)
    func clear(attempt attemptID: UUID)
}
