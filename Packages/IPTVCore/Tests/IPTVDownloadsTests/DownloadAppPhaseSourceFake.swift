import Foundation
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Die App-Lage als Quelle** (B-684).
///
/// Produktiv liegt sie im sperrgeschützten Zustand des Download-Dienstes und ist damit nie älter
/// als die letzte Meldung der App. Hier ist sie ein eigenes, sperrgeschütztes Objekt (synchron
/// wie produktiv, B-920), damit ein Test genau das herstellen kann, worum es geht: **Quelle und zugestellter Pegel laufen auseinander.** Wer beide
/// gemeinsam bewegen will, nimmt `DownloadHarness.setAppActive(_:)`; wer nur die Quelle bewegt,
/// ruft `set(active:)` allein.
final class DownloadAppPhaseSourceFake: @unchecked Sendable {
    private let lock = NSLock()
    private var phase = DownloadAppPhase(isActive: false, revision: 0)

    /// Die Nummer ist die Hintergrund-Epoche: Sie steigt nur, wenn sich die gemappte Lage ändert.
    /// Ein Wechsel hin und zurück bleibt sichtbar, weil beide Schritte zählen. Dieselbe Lage
    /// noch einmal — Kontrollzentrum, `.inactive` — ist keine Bewegung.
    func set(active: Bool) {
        lock.withLock {
            guard phase.isActive != active else { return }
            phase = DownloadAppPhase(isActive: active, revision: phase.revision &+ 1)
        }
    }

    func current() -> DownloadAppPhase { lock.withLock { phase } }
}
