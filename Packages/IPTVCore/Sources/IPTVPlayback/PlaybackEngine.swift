import Foundation
import IPTVModels

@MainActor
public protocol PlaybackEngine: AnyObject {
    var state: PlaybackState { get }
    var statePublisher: AsyncStream<PlaybackState> { get }
    /// Momentaufnahme der Wiedergabezeit, `nil` solange nichts geladen ist (siehe `PlaybackTime`).
    var playbackTime: PlaybackTime? { get }
    /// Die Position, die als **gespeicherter Fortschritt** taugt — `nil` heißt: im Moment kein
    /// Beleg, nichts schreiben. Im Unterschied zu `playbackTime`, das nach einem Sprung
    /// optimistisch das Ziel zeigen darf, solange die Engine die Landung nicht bestätigt hat.
    ///
    /// **Wer Fortschritt speichert, liest DIESEN Wert** (Nutzerentscheid 2026-10-10):
    /// Ein Sprung kurz vors Ende, der nie ankommt, markierte sonst nach wenigen
    /// Sekunden den Titel als gesehen. Vorgabe ist `playbackTime` — eine Engine ohne
    /// optimistische Anzeige braucht nichts zu unterscheiden.
    var progressEvidenceTime: PlaybackTime? { get }
    /// Ein Sprung ist ausgelöst, die Engine aber noch nicht dort angekommen — die Anzeige steht
    /// so lange am Ziel. Die Bedienung zeigt damit, dass noch gesprungen wird, statt eine
    /// laufende Leiste über einem stehenden Bild (Gerätebeobachtung 2026-10-10). Vorgabe `false`.
    var isAwaitingSeekLanding: Bool { get }
    /// Relative Stelle im geladenen Medium (0…1), `nil` ohne Beleg. Für Archiv-Abschnitte
    /// (B-891) die verlässliche Größe: Nach einem Positionssprung schätzt VLC seine Zeit aus der
    /// Datenrate und liegt bei kurzen Dateien bis zu 47 s daneben (M0, Plan 13). Vorgabe `nil`.
    var mediaPositionFraction: Double? { get }
    /// Hat das zuletzt mit `continueSeamlessly(with:)` gesetzte Medium schon ein eigenes Bild
    /// gezeigt? Der abschnittsgebundene Bildnachweis des Anschlussfensters (B-891 PR 3b,
    /// Plan 10.1): Ein gewöhnliches `.playing` reicht nicht, weil eine Engine es schon bei
    /// vorhandener Bildausgabe melden kann. Vorgabe `false`.
    var hasDisplayedPictureOfCurrentMedia: Bool { get }

    func load(_ media: MediaItem)
    /// **Anschluss im laufenden Versuch** (B-891 PR 3b, Plan K4b/10.4): Nach dem natürlichen
    /// Ende eines Archiv-Abschnitts wechselt die Engine auf demselben Player das Medium — ohne
    /// neuen Versuch und ohne `.loading`; sie verlässt `.ended` ausdrücklich und meldet
    /// `.buffering`. `false` heißt: nicht möglich, der Aufrufer lädt neu (K4a). Vorgabe `false`.
    func continueSeamlessly(with media: MediaItem) -> Bool
    func play()
    func pause()
    func seek(to seconds: TimeInterval)
    func setAudioTrack(_ id: AudioTrackID)
    func setSubtitleTrack(_ id: SubtitleTrackID?)
    var allowsPiP: Bool { get }
    /// Die Art DIESER Engine — von der Engine selbst beantwortet, nicht von außen geraten.
    ///
    /// Vorher beantwortete die Fabrik die Frage über `engine is AVKitPlaybackEngine ? .avkit : .vlc`.
    /// Das war eine Heuristik an einer Stelle, an der es eine exakte Antwort gibt, und sie ließ die
    /// `canImport`-Weiche aus: In einem Build ohne verlinktes VLCKit liefert `makeEngine` für einen
    /// VLC-Kandidaten bewusst eine `AVKitPlaybackEngine` (dokumentierter Notnagel), und die
    /// Heuristik hätte sie trotzdem als `.vlc` gemeldet — der Zap-Vergleich sähe dann bei JEDEM
    /// Zappen einen Engine-Wechsel und risse die laufende Wiedergabe ab.
    var engineKind: EngineRouter.EngineKind { get }
    /// Aktueller Bildformat-Modus (B-461) — pro Wiedergabe neutral, `load()` setzt auf `.fit`
    /// zurück (Apple-Muster, wie zuvor nur im VLC-Pfad). Beide Engines (VLC + AVKit) tragen
    /// denselben Zustand nach außen, auch wenn die zugrunde liegende Technik unterschiedlich ist
    /// (VLC: Zeichenflächen-Beschnitt; AVKit: `AVLayerVideoGravity`, angewendet in der App-Schicht,
    /// da `AVPlayer` selbst keine Gravity kennt — nur `AVPlayerLayer`/`AVPlayerViewController`).
    var videoGravity: VideoGravity { get }
    func setVideoGravity(_ gravity: VideoGravity)
    func teardown()
}

public extension PlaybackEngine {
    var progressEvidenceTime: PlaybackTime? { playbackTime }
    var isAwaitingSeekLanding: Bool { false }
    var mediaPositionFraction: Double? { nil }
    var hasDisplayedPictureOfCurrentMedia: Bool { false }
    func continueSeamlessly(with media: MediaItem) -> Bool { false }
}

/// Momentaufnahme der Wiedergabezeit. `duration == nil` = unbekannt (Live, VLC ohne `length`,
/// AVPlayer mit indefinite Dauer) — die UI zeigt dann keinen Scrubber, nur die verstrichene Zeit.
public struct PlaybackTime: Sendable, Equatable {
    public let position: TimeInterval
    public let duration: TimeInterval?

    public init(position: TimeInterval, duration: TimeInterval?) {
        self.position = position
        self.duration = duration
    }

    /// Pure Sanitisierung roher Engine-Werte: NaN/∞/negativ bei `position` → 0; `duration`
    /// NaN/∞/<= 0 → nil (unbekannt). Testbar ohne abspielenden Player.
    public static func sanitized(position: TimeInterval, duration: TimeInterval?) -> PlaybackTime {
        let safePosition = position.isFinite && position >= 0 ? position : 0
        let safeDuration: TimeInterval?
        if let duration, duration.isFinite, duration > 0 {
            safeDuration = duration
        } else {
            safeDuration = nil
        }
        return PlaybackTime(position: safePosition, duration: safeDuration)
    }

    /// Mappt VLC-Rohwerte (`time.intValue`, `media.length.intValue`, `position` 0…1) auf
    /// `PlaybackTime`. Manche VOD-Streams liefern eine Dauer, aber `time` bleibt bei -1/0 —
    /// dann rekonstruieren wir die Position aus dem relativen `position`-Anteil (B-509).
    public static func fromVLCClock(timeMs: Int, lengthMs: Int, positionFraction: Double) -> PlaybackTime {
        let durationSeconds: TimeInterval? = lengthMs > 0 ? TimeInterval(lengthMs) / 1_000 : nil
        let rawSeconds = TimeInterval(timeMs) / 1_000
        let timeBroken = timeMs < 0 || !rawSeconds.isFinite
        let fractionUsable = positionFraction.isFinite && positionFraction > 0 && positionFraction <= 1.01

        let positionSeconds: TimeInterval
        if timeBroken, let durationSeconds, fractionUsable {
            positionSeconds = TimeInterval(positionFraction) * durationSeconds
        } else if !timeBroken, rawSeconds <= 0, let durationSeconds, fractionUsable {
            // Clock sitzt bei 0, Relativposition läuft bereits (typischer IPTV-VOD-Fall).
            positionSeconds = TimeInterval(positionFraction) * durationSeconds
        } else if timeBroken {
            positionSeconds = 0
        } else {
            positionSeconds = rawSeconds
        }

        return sanitized(position: positionSeconds, duration: durationSeconds)
    }

    /// Position der Ersatzuhr (B-509), wenn VLCs eigene Uhr tot bleibt: verstrichene **Echtzeit**
    /// mal Tempo, auf die zuletzt verbuchte Position addiert.
    ///
    /// **Warum der Faktor hier zwingend ist** (B-669): Die Ersatzuhr zählt die
    /// Uhr an der Wand, das Video läuft aber mit dem eingestellten Tempo. Ohne den Faktor bliebe
    /// der Fortschritt bei doppelter Geschwindigkeit halb so schnell zurück — und das betrifft
    /// nicht nur die Anzeige, sondern den **gespeicherten Weiterschauen-Punkt**: Beim nächsten Mal
    /// setzte die Wiedergabe zu früh wieder ein. Bei halbem Tempo liefe sie umgekehrt voraus und
    /// übersprünge Ungesehenes.
    ///
    /// Der Aufrufer muss beim Tempowechsel neu verankern — sonst würde der neue Faktor rückwirkend
    /// auf bereits vergangene Zeit angewandt.
    public static func wallClockPosition(
        base: TimeInterval, elapsedRealTime: TimeInterval, rateFactor: Float
    ) -> TimeInterval {
        guard elapsedRealTime.isFinite, elapsedRealTime > 0, rateFactor.isFinite, rateFactor > 0 else {
            return max(0, base)
        }
        return max(0, base + elapsedRealTime * TimeInterval(rateFactor))
    }

    /// Klemmt ein Seek-Ziel auf `0...duration`. Ohne bekannte Dauer nur nach unten geklemmt
    /// (Live/unbestimmte VOD-Dauer) — pure, getestet.
    public static func clampedSeekTarget(_ seconds: TimeInterval, duration: TimeInterval?) -> TimeInterval {
        let lowerBound = seconds.isFinite ? max(seconds, 0) : 0
        guard let duration else { return lowerBound }
        return min(lowerBound, duration)
    }

    /// "m:ss" unter einer Stunde, sonst "h:mm:ss". Pure, getestet.
    public static func formatted(_ seconds: TimeInterval) -> String {
        let totalSeconds = Int(seconds.isFinite ? max(seconds, 0) : 0)
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

/// Zustandsautomat für eine Scrubber-Geste. Der Abschluss ist idempotent, weil SwiftUI je nach
/// OS-Version sowohl den Slider-Callback als auch die zusätzliche Drag-Geste melden kann.
public struct PlaybackScrubState: Sendable, Equatable {
    public private(set) var isActive = false
    public private(set) var position: TimeInterval = 0

    public init() {}

    public mutating func begin(at position: TimeInterval) {
        self.position = position
        isActive = true
    }

    public mutating func update(to position: TimeInterval) {
        self.position = position
    }

    /// Bewegung auf der Spur. Fehlt der Beginn, startet die Geste hier — ein verpasster
    /// Start darf den Zug nicht verwerfen.
    public mutating func move(to position: TimeInterval) {
        self.position = position
        if !isActive { isActive = true }
    }

    /// Finger auf der Spur in Sekunden, geklemmt auf `0...duration`.
    public static func position(at location: Double, width: Double, duration: TimeInterval) -> TimeInterval {
        guard width > 0, location.isFinite, duration.isFinite, duration > 0 else { return 0 }
        let fraction = min(max(location / width, 0), 1)
        return PlaybackTime.clampedSeekTarget(TimeInterval(fraction) * duration, duration: duration)
    }

    /// Beendet genau eine aktive Geste und liefert das sichere Seek-Ziel. Weitere
    /// Abschlussereignisse derselben Geste sind No-ops.
    public mutating func end(duration: TimeInterval?) -> TimeInterval? {
        guard isActive else { return nil }
        isActive = false
        return PlaybackTime.clampedSeekTarget(position, duration: duration)
    }
}

public struct EngineRouter: Sendable {
    /// B-672: **Der Systemplayer ist die Ausnahme, nicht die Regel.**
    ///
    /// Bis dahin entschied allein die Dateiendung, und ein Schalter konnte VLC erzwingen. Seit dem
    /// Produktentscheid vom 2026-08-07 ist es umgekehrt: VLC spielt alles, und nur wenn hier `true`
    /// steht, bekommen die Formate, die AVKit nativ beherrscht, wieder den Systemweg.
    ///
    /// **Die Vorgabe `false` ist der eigentliche Inhalt der Entscheidung** — ein frisch
    /// installierter Player spielt jeden Titel über VLC. Was das kostet, steht in B-666: AirPlay
    /// ist auf dem VLC-Weg nicht nachrüstbar (Apple erlaubt den Knopf nur Apps mit Systemplayer),
    /// System-PiP gibt es dort nicht (ADR 0003), und die Systemsteuerung entfällt. PiP gibt es nur
    /// über den AVKit-Pfad hinter „Nativen Player nutzen wenn möglich“. Dafür hängt die
    /// Zuverlässigkeit nicht mehr daran, welchen Container ein Anbieter liefert.
    public var prefersNativePlayer: Bool

    public init(prefersNativePlayer: Bool = false) {
        self.prefersNativePlayer = prefersNativePlayer
    }

    /// Die Einordnung selbst wohnt seit B-583 in `StreamType.classify(url:)` (IPTVModels), damit
    /// der M3U-Import beim Speichern exakt dieselbe Logik nutzen kann wie die Wiedergabe hier.
    public func streamType(for url: URL) -> StreamType {
        StreamType.classify(url: url)
    }

    /// Pure, getestete Auswahl-Entscheidung (`EngineRouterTests`) — die einzige Stelle, die
    /// „welche Engine passt zu diesem Stream" beantwortet. `PlayerScreen`/`AppPlaybackEngineFactory`
    /// (T-005) rufen NUR noch diese Funktion auf, statt die Fälle selbst zu duplizieren.
    public func preferredEngineKind(for media: MediaItem) -> EngineKind {
        // B-893: Ein Sender mit Anfrage-Headern der Playlist läuft IMMER über VLC, auch bei
        // eingeschaltetem Systemplayer-Schalter (Nutzerentscheid): AVKit kann `User-Agent` und
        // `Referer` für Medienanfragen nicht verlässlich setzen. Die Zap-Vergleiche
        // (`engineKind(for:)` der Fabrik, `PlaybackOverlayClock.engineNeedsRebuild`) gehen alle
        // durch diese Funktion und sehen die Header deshalb über das `MediaItem`.
        if media.requestHints != nil { return .vlc }
        // B-672: Ohne ausdrücklichen Wunsch nach dem Systemplayer spielt VLC — **auch Live**
        // (Entscheid des Users): Der Schalter heißt „Nativen Player nutzen wenn möglich" und
        // verlöre seinen Sinn, gäbe es eine unsichtbare Ausnahme für Sender. In der Praxis ändert
        // das nur HLS-Live; TS-Live lief ohnehin schon über VLC.
        guard prefersNativePlayer else { return .vlc }
        switch media.streamType {
        // AVKit beherrscht HLS und progressive mp4/m4v/mov nativ inkl. System-PiP (ADR 0003,
        // B-422) — genau diese Formate holt der Schalter zurück auf den Systemweg.
        case .hls, .nativeFile: return .avkit
        // Rohe TS/RTSP/RTMP/SRT/DASH-Streams (und alles Unbekannte, z. B. MKV/AVI) spielt AVKit
        // nicht zuverlässig ab — die bleiben bei VLC, auch mit gesetztem Schalter.
        case .ts, .rtsp, .rtmp, .srt, .dash, .unknown: return .vlc
        }
    }

    public enum EngineKind: Sendable, CustomStringConvertible {
        case avkit
        case vlc

        public var description: String {
            switch self {
            case .avkit: "avkit"
            case .vlc: "vlc"
            }
        }
    }
}
