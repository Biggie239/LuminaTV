import Foundation

/// **Echter Stillstand nur mit Statistik-Beleg** (B-930 D2-1, Plan V3.5, M2). Reine Funktion über
/// Zuwächse und Frist.
///
/// Unter 4.x ist die Pufferkante Fortschrittsanzeige, kein Zustand, und es kommt nach dem
/// Nachpuffern kein neues `Playing`. Ein Stillstand zeigt sich allein in `statistics`: Er gilt
/// nur bei einem Zuwachs von 0 in `readBytes` **und** `displayedPictures` über das ganze
/// Prüfintervall. **Die VLC-Uhr ist bewusst kein Eingang:** Eine weiterlaufende Uhr widerlegt
/// den Stillstand nicht (M2), und eine stehende beweist ihn nicht — das Urteil hängt allein an
/// den Zählern (`PlaybackStallWatch` bleibt für den Uhr-Fortschritt zuständig).
public enum StallEvidence {
    public enum Verdict: Sendable, Equatable {
        /// Mindestens ein Zähler wächst.
        case progressing
        /// Beide Zähler standen über das volle Intervall.
        case stalled
        /// Zu früh oder unbrauchbare Zähler: kein Urteil.
        case undecided
    }

    /// Prüfintervall, an die Stillstandsschwelle der Überwachung gebunden.
    public static let interval: TimeInterval = PlaybackStallWatch.stallThreshold

    /// Zuwachs eines `Int32`-Zählers, der modulo 2³² überläuft (Bitmuster der Bibliothek).
    public static func gain(previous: Int, current: Int) -> Int {
        let modulus = 1 << 32
        let difference = (current - previous) % modulus
        return difference < 0 ? difference + modulus : difference
    }

    /// - Parameters:
    ///   - wantsPlayback: Wiedergabe ist gewollt (nicht pausiert, kein Sprung anhängig, nicht beendet).
    ///   - observedInterval: Sekunden, über die die Zuwächse gemessen wurden.
    public static func evaluate(
        readBytesGain: Int, displayedPicturesGain: Int, observedInterval: TimeInterval, wantsPlayback: Bool,
        requiredInterval: TimeInterval = interval
    ) -> Verdict {
        guard wantsPlayback, readBytesGain >= 0, displayedPicturesGain >= 0 else { return .undecided }
        if readBytesGain > 0 || displayedPicturesGain > 0 { return .progressing }
        return observedInterval.isFinite && observedInterval >= requiredInterval ? .stalled : .undecided
    }
}

/// **Hält die Bezugsprobe für `StallEvidence`** (B-930 D2-3, V3.5): Der Stillstandswächter ruft sie im
/// Sekundentakt, sie vergleicht die Zähler mit dem Stand beim **letzten Zuwachs** und liefert das
/// Urteil. Reiner Wert ohne Uhr; der Aufrufer reicht monotone Zeitstempel herein.
///
/// - Die **erste** Probe nach dem Beginn oder einem Zurücksetzen legt nur die Bezugsprobe fest und
///   gilt als `.progressing`: Es gibt noch keinen Beleg für einen Stillstand.
/// - Wächst ein Zähler, wandert die Bezugsprobe auf den neuen Stand; `observedInterval` ist damit die
///   Zeit **seit dem letzten Zuwachs** — genau das, was die Schwelle von zehn Sekunden misst.
/// - Wird gerade keine Wiedergabe gewollt (Pause, anhängiger Sprung), beginnt die Messung neu: Ein
///   Sprung oder eine Pause ist kein Stillstand.
public struct StallEvidenceTracker: Sendable, Equatable {
    private struct Baseline: Sendable, Equatable {
        let readBytes: Int
        let displayedPictures: Int
        let uptime: TimeInterval
    }

    private var baseline: Baseline?

    public init() {}

    /// Verwirft die Bezugsprobe (neuer Lauf, Sprung, Pause).
    public mutating func reset() {
        baseline = nil
    }

    public mutating func observe(
        readBytes: Int, displayedPictures: Int, nowUptime: TimeInterval, wantsPlayback: Bool
    ) -> StallEvidence.Verdict {
        guard wantsPlayback, nowUptime.isFinite else {
            baseline = nil
            return .undecided
        }
        let current = Baseline(readBytes: readBytes, displayedPictures: displayedPictures, uptime: nowUptime)
        guard let reference = baseline else {
            baseline = current
            return .progressing
        }
        let verdict = StallEvidence.evaluate(
            readBytesGain: StallEvidence.gain(previous: reference.readBytes, current: readBytes),
            displayedPicturesGain: StallEvidence.gain(previous: reference.displayedPictures, current: displayedPictures),
            observedInterval: nowUptime - reference.uptime, wantsPlayback: true
        )
        if verdict == .progressing { baseline = current }
        return verdict
    }
}
