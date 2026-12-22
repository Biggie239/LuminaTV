import Foundation

/// **Der Bildbeweis einer Übernahme** (B-930 D2-4, R-B2, Nutzerentscheid N1, Konstanten aus M10e). Reiner Wert ohne
/// VLC und ohne Uhr: Er bekommt zeitgestempelte Statistikproben und urteilt, ob nach dem Fortsetzen von B ein Bild
/// **läuft** oder steht.
///
/// **Der Fehler:** Wird B nach `:start-paused` oder einer Pause am ersten Bild lange gehalten, läuft die VLC-Uhr
/// weiter, und nach dem Fortsetzen verwirft VLC fast jedes Bild als zu spät („lost“ wächst rund doppelt so schnell
/// wie „displayed“). Die gezeigten Bilder wachsen weiter, deshalb trennt nur das Verhältnis (M10e, 42 defekte gegen
/// 66 gesunde Läufe ohne Überschneidung).
///
/// **Was zählt (K3):**
/// - Nur echte, zeitgestempelte Proben. Der Aufrufer reicht eine Probe nur, wenn sie zählbar ist (Lauf gestartet, VLC
///   spielt, kein Pausenwunsch, kein Selbstanhalten, kein Urteil und kein Sprung offen, Videospur bekannt).
/// - Jede Unterbrechung (Pause, Ablehnung, Selbstanhalten, Abdeckung, nicht zählbare Probe, lange Abtastlücke) wirft
///   die bisherigen Proben weg. Nach einem erlaubten Fortsetzen beginnt die Basis neu — auch, wenn zwischen zwei
///   Proben pausiert und wieder gespielt wurde: Der Aufrufer unterbricht beim Übergang, nicht erst bei der Probe.
/// - Fehlende Statistik, Standardwerte und eine noch unbekannte Videospur sind **kein** negatives Urteil: Sie liefern
///   nie eine Probe.
///
/// **Das Fenster:** 1,0 s Anlauf ab der ersten zählbaren Probe, danach 1,0 s Messfenster (M10e: gesunde Starts
/// verlieren in der ersten Sekunde bis zu 27 Bilder).
public struct HeldStartPictureProof: Sendable, Equatable {
    /// Anlauf ab der ersten zählbaren Probe.
    public static let rampUp: TimeInterval = 1.0
    /// Länge des Messfensters.
    public static let windowLength: TimeInterval = 1.0
    /// Eine Lücke zwischen zwei Proben, die größer ist, bricht die zusammenhängende Zeit ab.
    public static let maximumSampleGap: TimeInterval = 1.5
    /// Mindestzahl verlorener Bilder im Fenster für den Alarm (defekt 23–25, gesund höchstens 6).
    public static let minimumLostPictures = 12
    /// Verlorene müssen mindestens so viel mal die gezeigten betragen (defekt 1:1,8 bis 1:2,3).
    public static let lostToDisplayedRatio = 1.5
    /// Zweig „gezeigte wachsen gar nicht“: nur, wenn die Dekodierung trotzdem läuft (sonst Fehlalarm bei spätem Bild).
    public static let minimumDecodedForSilentPicture = 10

    /// Eine Statistikprobe mit Zeitstempel (monotone Uhr) und den Zählerzuwächsen seit der Zählerbasis des Laufs.
    public struct Sample: Sendable, Equatable {
        public var uptime: TimeInterval
        public var displayedPictures: Int
        public var lostPictures: Int
        public var decodedVideo: Int

        public init(uptime: TimeInterval, displayedPictures: Int, lostPictures: Int, decodedVideo: Int) {
            self.uptime = uptime
            self.displayedPictures = displayedPictures
            self.lostPictures = lostPictures
            self.decodedVideo = decodedVideo
        }
    }

    public enum Verdict: Sendable, Equatable {
        case running
        case notRunning
    }

    /// Das Messfenster eines Urteils: Dauer und Zuwächse der Zähler (B-986). Nur zur Auskunft, etwa im Protokoll einer
    /// Geräteabnahme oder eines CI-Laufs; das Urteil selbst hängt allein an den Schwellen.
    public struct Window: Sendable, Equatable {
        public var seconds: TimeInterval
        public var displayedPictures: Int
        public var lostPictures: Int
        public var decodedVideo: Int

        public init(seconds: TimeInterval, displayedPictures: Int, lostPictures: Int, decodedVideo: Int) {
            self.seconds = seconds
            self.displayedPictures = displayedPictures
            self.lostPictures = lostPictures
            self.decodedVideo = decodedVideo
        }
    }

    /// Ein Urteil samt dem Fenster, aus dem es stammt.
    public struct Judgement: Sendable, Equatable {
        public var verdict: Verdict
        public var window: Window
    }

    private var origin: Sample?
    private var windowStart: Sample?
    private var last: Sample?

    public init() {}

    /// Wirft die bisherigen Proben weg. Die nächste zählbare Probe beginnt die Basis neu.
    public mutating func interrupt() {
        origin = nil
        windowStart = nil
        last = nil
    }

    /// Eine zählbare Probe. Liefert nur am Ende des Messfensters ein Urteil und beginnt danach neu.
    public mutating func note(_ sample: Sample) -> Verdict? { judge(sample)?.verdict }

    /// Wie `note`, liefert zum Urteil aber auch sein Fenster.
    public mutating func judge(_ sample: Sample) -> Judgement? {
        if let last {
            // Eine nicht fortschreitende Zeit ist keine neue Probe.
            guard sample.uptime > last.uptime else { return nil }
            if sample.uptime - last.uptime > Self.maximumSampleGap { interrupt() }
        }
        last = sample
        guard let origin else {
            self.origin = sample
            return nil
        }
        guard let start = windowStart else {
            if sample.uptime - origin.uptime >= Self.rampUp { windowStart = sample }
            return nil
        }
        guard sample.uptime - start.uptime >= Self.windowLength else { return nil }
        let window = Self.window(from: start, to: sample)
        interrupt()
        return Judgement(verdict: Self.verdict(of: window), window: window)
    }

    static func verdict(from start: Sample, to end: Sample) -> Verdict { verdict(of: window(from: start, to: end)) }

    /// Die Zuwächse zwischen zwei Proben; rückläufige Zähler ergeben 0, nie einen negativen Zuwachs.
    static func window(from start: Sample, to end: Sample) -> Window {
        Window(
            seconds: end.uptime - start.uptime,
            displayedPictures: max(0, end.displayedPictures - start.displayedPictures),
            lostPictures: max(0, end.lostPictures - start.lostPictures),
            decodedVideo: max(0, end.decodedVideo - start.decodedVideo)
        )
    }

    static func verdict(of window: Window) -> Verdict {
        let (displayed, lost, decoded) = (window.displayedPictures, window.lostPictures, window.decodedVideo)
        if lost >= minimumLostPictures, Double(lost) >= lostToDisplayedRatio * Double(displayed) { return .notRunning }
        if displayed == 0, decoded >= minimumDecodedForSilentPicture, lost > 0 { return .notRunning }
        return .running
    }
}
