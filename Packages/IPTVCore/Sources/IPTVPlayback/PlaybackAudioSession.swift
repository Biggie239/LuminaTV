import AVFoundation
import Foundation
import IPTVModels
import os

/// Einmalige Audio-Session-Konfiguration für die Wiedergabe. Ohne `.playback`-Kategorie bleibt
/// die App auf `.soloAmbient`: der iOS-Stummschalter würde Live-TV/VOD lautlos schalten und
/// kurzes Backgrounding den Ton sofort stoppen — für einen IPTV-Player inakzeptabel.
/// Wird von den Wiedergabepfaden (AVKit, VLC) beim `load` aufgerufen; idempotent.
@MainActor
public enum PlaybackAudioSession {
    private static var isConfigured = false
    private static let logger = Log.audioSession

    public static func activate() {
        guard !isConfigured else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
            isConfigured = true
        } catch {
            // Nicht fatal — Wiedergabe läuft auch ohne konfigurierte Session, nur mit
            // Ambient-Nachteilen (Stummschalter).
            //
            // B-689: Hier stand bis hierher `localizedDescription` mit `privacy: .public` und
            // daneben die Behauptung, der Fehler enthalte keine sensiblen Daten. Das war eine
            // Annahme über fremden Text, keine Zusage, die dieser Code halten konnte. Protokolliert
            // wird jetzt allein die Kennung — dasselbe Muster wie im Wiedergabepfad
            // (`AVKitPlaybackEngine.logToken`): auf dem Bildschirm hilft ein Satz, im Protokoll
            // zählt die Kennung, und alles Freitextige ist dort das Risiko, das ADR 0002 meint.
            logger.error(
                "Audio-Session-Aktivierung fehlgeschlagen: \(UserFacingErrorText.codeTrail(of: error as NSError), privacy: .public)"
            )
        }
    }
}
