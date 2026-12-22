import Foundation
import Synchronization
import IPTVPlayback
import VLCKit

/// **Zustellung der VLCKit-4-Ereignisse an den Hauptaktor** (B-930 D2-2, Plan Abschnitt 1, V3.2).
///
/// Ein Relais je `VLCMediaPlayer`. Es ersetzt die Delegat-Konformität der Engine und den früheren
/// `VLCArchiveStandbyObserver`: VLCKit 4 ruft die alte Methode `mediaPlayerStateChanged(_: Notification)`
/// nie mehr auf (sie kompiliert still weiter), deshalb wurde sie gelöscht und nicht angepasst.
///
/// **Was hier passiert, und nur das:**
/// 1. VLC ruft die Rückrufe auf einem eigenen Thread. Im Rückruf wird **ausschließlich das Argument**
///    gelesen — nie `isPlaying`, nie `state` am Player (libvlc-Assertion, Absturz, D0b Abschnitt 3).
///    Das Relais hält deshalb gar keinen Player.
/// 2. Jedes Ereignis wird **beim Eingang** mit Epoche und Rolle gestempelt, und zwar unter derselben
///    Sperre, unter der es in den Strom geschrieben wird: Stempel und Reihenfolge im Strom stimmen so
///    immer überein. Verarbeitet wird später mit **diesem** Stempel, nie mit dem Stand der Verarbeitung.
/// 3. Der Strom ist ein `AsyncStream` je Relais, kein `Task` je Ereignis: `Error`, `Stopping`, `Stopped`
///    liegen unter 1 ms auseinander (D0b Punkt 1); eine vertauschte Reihenfolge machte aus dem Fehler
///    ein Ende.
///
/// **Keine Entscheidung:** Ob ein Ereignis zum aktuellen Lauf gehört, entscheidet der Übersetzer
/// (`VLC4SignalTranslator`) an der Schreibstelle im Hauptaktor — das Relais stempelt nur.
///
/// `delegate` am Player ist schwach (D0a 3.2): Die Engine hält das Relais stark.
final class VLCPlayerEventRelay: NSObject, VLCMediaPlayerDelegate, Sendable {
    typealias Stamp = VLC4SignalTranslator.Stamp

    /// Ein Rohereignis mit dem Stempel vom Zeitpunkt des Eingangs.
    struct StampedEvent: Sendable, Equatable {
        let event: VLC4SignalTranslator.Event
        let stamp: Stamp
    }

    private struct Guarded {
        var stamp: Stamp
        /// Letzte Pufferkante: `true` = unter 1,0. Nur Kanten gehen weiter (der Rückruf feuert gehäuft).
        var bufferingBelowOne = false
    }

    let events: AsyncStream<StampedEvent>
    private let continuation: AsyncStream<StampedEvent>.Continuation
    private let guarded: Mutex<Guarded>

    init(stamp: Stamp) {
        (events, continuation) = AsyncStream.makeStream(of: StampedEvent.self)
        guarded = Mutex(Guarded(stamp: stamp))
        super.init()
    }

    /// Ab jetzt eingehende Ereignisse tragen diesen Stempel. Vom Hauptaktor, **vor** dem Aufruf an VLC,
    /// der den neuen Lauf beginnt (V3.2: Rollenwechsel von B auf aktiv vor `B.play()`).
    /// Ein anderer Stempel ist ein anderer Lauf oder eine andere Rolle: Die Pufferkante gehört dem alten
    /// und wird **unter derselben Sperre** zurückgesetzt — sonst verschluckte die Entprellung die erste
    /// Kante des neuen Laufs.
    func restamp(_ stamp: Stamp) {
        guarded.withLock {
            if $0.stamp != stamp { $0.bufferingBelowOne = false }
            $0.stamp = stamp
        }
    }

    /// Beendet den Strom; ein verspätetes Ereignis nach dem Abbau erreicht niemanden mehr.
    func finish() {
        continuation.finish()
    }

    private func deliver(_ event: VLC4SignalTranslator.Event) {
        guarded.withLock {
            _ = continuation.yield(StampedEvent(event: event, stamp: $0.stamp))
        }
    }

    // MARK: - VLCMediaPlayerDelegate (nonisolated, VLC-Thread; nur Argumente lesen)

    func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        switch newState {
        case .nothingSpecial: deliver(.nothingSpecial)
        case .opening: deliver(.opening)
        case .playing: deliver(.playing)
        case .paused: deliver(.paused)
        case .stopping: deliver(.stopping)
        case .stopped: deliver(.stopped)
        case .error: deliver(.error)
        @unknown default: deliver(.nothingSpecial)
        }
    }

    func mediaPlayerBufferingChanged(_ progress: Float) {
        guarded.withLock {
            let belowOne = progress < 1
            guard belowOne != $0.bufferingBelowOne else { return }
            $0.bufferingBelowOne = belowOne
            _ = continuation.yield(StampedEvent(event: .buffering(progress), stamp: $0.stamp))
        }
    }

    func mediaPlayerTrackAdded(_ trackId: String, with trackType: VLCMedia.TrackType) {
        deliver(.trackAdded)
    }

    func mediaPlayerTrackRemoved(_ trackId: String, with trackType: VLCMedia.TrackType) {
        deliver(.trackRemoved)
    }

    func mediaPlayerTrackUpdated(_ trackId: String, with trackType: VLCMedia.TrackType) {
        deliver(.trackUpdated)
    }

    func mediaPlayerTrackSelected(_ trackType: VLCMedia.TrackType, selectedId: String, unselectedId: String) {
        deliver(.trackSelected)
    }
}
