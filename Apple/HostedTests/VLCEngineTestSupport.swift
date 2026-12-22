import AVFoundation
import CoreMedia
import Foundation
import SwiftUI
import UIKit
import Testing
@testable import IPTVPlayer_iOS
import IPTVPlayback
import IPTVModels
import VLCKit

@MainActor
final class StateLog {
    var states: [PlaybackState] = []
    /// Zeitpunkte (`systemUptime`) jedes `.playing` **bei der Veröffentlichung** (B-951), gefüllt von `EngineRig`:
    /// derselbe Takt wie `firstStopUptime`, das direkt beim VLC-Ereignis entsteht.
    var playingUptimes: [TimeInterval] = []

    /// Das erste `.playing` ab `uptime`.
    func firstPlaying(since uptime: TimeInterval) -> TimeInterval? {
        playingUptimes.first { $0 >= uptime }
    }
}

/// Hängt die echte `VLCPlaybackEngine` an ein Fenster und schneidet ihre Zustände mit. Keine
/// VLC-Typen: Die Tests unten sprechen nur mit der Oberfläche der Engine und kompilieren so
/// unverändert gegen jede VLCKit-Fassung (B-930).
///
/// **`log` ist nie älter als `engine.state` (B-986):** Es wird synchron bei der Veröffentlichung gefüllt (`stateTap`), nicht aus
/// dem gepufferten Zustandsstrom. Dessen Beobachter läuft als eigene Aufgabe hinterher: Ein Test, der `engine.state == .ended`
/// sah und dann die Einträge zählte, zählte das Ende selbst manchmal noch nicht mit. `stateTap` gehört hier deshalb dem
/// Mitschnitt; ein Test mit `EngineRig` setzt es nicht selbst. Dass der Strom dasselbe liefert, prüfen Ende und Fehler in
/// `VLCLifecycleCharacterizationHostedTests` über `recordStream()`.
@MainActor
final class EngineRig {
    let engine = VLCPlaybackEngine()
    let log = StateLog()
    private let window: UIWindow
    private var streamObserver: Task<Void, Never>?

    init() {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        let canvas = UIView(frame: host.view.bounds)
        host.view.addSubview(canvas)
        engine.attach(drawable: canvas)
        // Der Anfangszustand entsteht vor dem Mitschnitt; der Strom meldet ihn ebenfalls als Erstes.
        log.states = [engine.state]
        engine.stateTap = { [log] state in
            log.states.append(state)
            if state == .playing { log.playingUptimes.append(ProcessInfo.processInfo.systemUptime) }
        }
    }

    /// Schneidet zusätzlich den Zustandsstrom mit, den die Sitzung liest. Er läuft `log` hinterher: nur mit Warten vergleichen.
    /// Höchstens einmal je Rig, der Strom hat nur einen Leser.
    func recordStream() -> StateLog {
        let streamed = StateLog()
        streamObserver = Task { @MainActor [engine] in
            for await state in engine.statePublisher { streamed.states.append(state) }
        }
        return streamed
    }

    func stop() {
        streamObserver?.cancel()
        engine.teardown()
    }

    func waitUntil(_ seconds: Int, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    /// Wartet, bis die **aus VLC selbst gelesene** Zeit nachweislich ansteigt: zwei brauchbare Proben,
    /// die zweite mindestens 0,5 s weiter. Die Ersatzuhr zählt nicht (H3).
    func waitForVLCClockProgress(_ seconds: Int) async -> (first: TimeInterval, last: TimeInterval)? {
        var first: TimeInterval?
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if let clock = engine.readVLCClock(), clock.usable, clock.time.position > 0.25 {
                if let start = first {
                    if clock.time.position >= start + 0.5 { return (start, clock.time.position) }
                } else {
                    first = clock.time.position
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    /// Eine Datei als Film (mit Laufzeit) — der Weg, den auch Serienfolgen nehmen.
    static func movie(_ url: URL, id: String = "b930-film") -> MediaItem {
        MediaItem(id: id, title: "Film", url: url, streamType: .unknown, kind: .onDemand)
    }
}
