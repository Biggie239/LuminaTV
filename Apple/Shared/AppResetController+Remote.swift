import Foundation
import SwiftUI
import IPTVSync

/// Die ferngesteuerten Reset-Wege (B-743) — ausgelagert aus `AppResetController`, weil die Datei
/// sonst über das Längenlimit läuft.
///
/// Der eigene Reset und der ferngesteuerte teilen dieselbe Engine, denselben Marker und dieselbe
/// Fehlerkarte. Was sie unterscheidet, steht hier: Wer ihn ausgelöst hat, und dass der Empfänger
/// erst eine Erklärung sieht, bevor sein Bestand verschwindet.
@MainActor
extension AppResetController {
    /// **B-743:** Startet den ferngesteuerten Lauf, den die Erklärkarte angekündigt hat.
    ///
    /// Erst hier — nicht schon beim Erkennen. Die Karte ist der Moment, in dem der Nutzer
    /// erfährt, warum sein Bestand gleich verschwindet; ohne sie stünde er vor einer App, die
    /// sich unaufgefordert leert.
    func startRemote(scope: AppResetScope, pipHolder: PiPPlaybackHolder) async {
        pipHolder.finalizeForReset()
        retryAsSettingsStart = false
        activeScope = scope
        switch resolveMarkerLocation() {
        case .locationUnavailable:
            phase = .unreadableMarker
        case .identityUnavailable:
            phase = .identityUnavailable
        case .ready(let location):
            phase = .running
            await attemptEngineCall(
                location: location, participants: participantsProvider()
            ) { engine in
                try await engine.run(scope: scope)
                return true
            }
        }
    }

    /// Die Erklärkarte wurde bestätigt.
    func confirmRemoteReset() async {
        guard let scope = phase.pendingRemoteScope, let pipHolder = remotePiPHolder else { return }
        await startRemote(scope: scope, pipHolder: pipHolder)
    }

    /// Meldet einen erkannten Fernreset. Die Karte erscheint nur, wenn gerade nichts anderes
    /// läuft — der eigene Marker hat Vorrang (§6 Fall 6 und 8 des Plans).
    func presentRemoteReset(scope: AppResetScope, pipHolder: PiPPlaybackHolder) {
        guard phase == .released else { return }
        remotePiPHolder = pipHolder
        // Läuft gerade Wiedergabe, endet sie hier — die Meldung fängt den Moment ab
        // (Entscheid 11). `finalizeForReset` ist derselbe Weg wie beim eigenen Reset.
        pipHolder.finalizeForReset()
        phase = .remoteResetPending(scope)
    }
}
