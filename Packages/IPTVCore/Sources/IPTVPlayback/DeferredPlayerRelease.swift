import Foundation

/// **Gibt einen abgebauten Player verzögert und abseits des Hauptthreads frei** (B-914).
///
/// VLCKit 3.7.4 (und unverändert 3.7.5) bringt in Patch 0023 („stop/set_media async") einen
/// Hintergrund-Thread je Player mit, `worker_thread`. Der wartet als ERSTES auf ein Signal und prüft
/// erst danach, ob Arbeit ansteht. Wird der Player freigegeben, bevor dieser Thread zum ersten Mal
/// lief, und steht vom `stop()` noch eine Übertragung zum Schließen an, geht das letzte Signal
/// verloren: Der Thread wartet für immer, und `-[VLCMediaPlayer dealloc]` wartet für immer auf ihn
/// (`pthread_join`). Kam die letzte Referenz auf dem Hauptthread an, fror die App ein.
///
/// Gemessen am 2026-11-18 auf einem frisch angelegten iOS-27.0-Simulator, direkt gegen libvlc:
/// Öffnen, `stop()` und sofortige Freigabe hingen 22-mal in 60 Läufen; mit 200 ms Abstand vor der
/// Freigabe 0 von 60, ohne Öffnen 0 von 60. Der ursprüngliche gehostete Test hing auf frischen
/// Simulatoren in jedem Lauf.
///
/// Abhilfe in zwei Teilen: Der Player bleibt nach dem Abbau `holdDuration` lang gehalten — weit
/// über dem gemessenen Fenster —, sodass sein Thread sicher einmal lief. Danach fällt die letzte
/// Referenz auf einer Hintergrund-Warteschlange. Träfe es trotzdem, bliebe dort ein Thread stehen,
/// die App aber bedienbar.
///
/// Der Aufrufer stoppt den Player vorher, löst Delegaten und Zeichenfläche und fasst ihn danach
/// nie wieder an; die Freigabe selbst ist die einzige Wirkung.
public enum DeferredPlayerRelease {
    /// Haltefrist nach dem Abbau. Zehnmal der Abstand, bei dem in der Messung nichts mehr hing.
    public static let holdDuration: TimeInterval = 2

    /// Hält `object` `delay` Sekunden lang und lässt die letzte Referenz dann auf `queue` fallen.
    public static func release(
        _ object: AnyObject,
        after delay: TimeInterval = holdDuration,
        on queue: DispatchQueue = .global(qos: .utility)
    ) {
        let box = Box(object)
        queue.asyncAfter(deadline: .now() + delay) {
            box.drop()
        }
    }

    /// Trägt das Objekt über die Warteschlange. `@unchecked Sendable`: Nach der Übergabe greift
    /// niemand mehr darauf zu, außer der Freigabe in `drop()` — die einzige Wirkung, die über
    /// Threads hinweg geschieht.
    private final class Box: @unchecked Sendable {
        private var object: AnyObject?

        init(_ object: AnyObject) {
            self.object = object
        }

        func drop() {
            object = nil
        }
    }
}
