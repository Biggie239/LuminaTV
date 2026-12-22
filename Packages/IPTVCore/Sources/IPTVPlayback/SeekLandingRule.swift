import Foundation

/// **Wann ein Sprung gelandet ist** (B-930 D2-1, Plan V3.6). Reine Funktion über Bildzuwachs,
/// VLC-Uhr und Frist.
///
/// Unter 4.x meldet VLC nach einem Sprung 2–2,5 s lang den Zielwert in `time` und `position` —
/// noch bevor etwas dort angekommen ist (M-Messung; Vergleich mit 3.7.4: 0,3–0,5 s). Danach
/// übernimmt die Uhr, grob im Sekundentakt. Gelandet ist ein Sprung deshalb erst, wenn
/// `displayedPictures` wächst **und** die Uhrprobe nachweislich zu diesem Sprung gehört:
/// 1. **nicht der Zielwert selbst** (Gleichheit zählt nicht),
/// 2. **nicht der Stand vor dem Sprung** (`clockAtIssue`): Eine alte Probe mit einem zusätzlichen
///    Bild — Ziel 3600 s, Stand 2 s — ist keine Landung,
/// 3. **im Korridor um das Ziel**: höchstens `landingTolerance` davor (Schlüsselbild-Rastung) und
///    höchstens so weit dahinter, wie seit dem Sprung gespielt werden konnte,
/// 4. **nicht durch die Fortsetzung des alten Stands erklärbar**: Liegen Ziel und alter Stand so
///    nah beieinander, dass die weiterlaufende alte Uhr im Korridor liegt (Start 10 s, Ziel 12 s,
///    nach 1 s Uhr 11 s und ein Bild mehr), ist die Probe auch ohne Sprung möglich. Dann gilt sie
///    erst, wenn sie mehr als `continuationTolerance` von „alter Stand + verstrichene Zeit × Tempo"
///    abweicht. Bleibt der Beleg aus, endet die Regel mit `.timedOut` und überlässt dem Aufrufer
///    den Rückfall — lieber keine Landung als eine vorgetäuschte.
///
/// **Der Aufrufer reicht hier die rohe VLC-Zeit.** `CrediblePlaybackClock` verwirft bei anhängigem
/// Sprung jede Probe (V1.5) und darf deshalb nicht der Eingang sein; erst nach `.landed` setzt der
/// Aufrufer sie mit `rebase(expectedStart:)` auf die Landestelle (siehe Test „gemeinsame Sequenz").
public enum SeekLandingRule {
    public enum Verdict: Sendable, Equatable {
        case landed
        /// Noch nicht gelandet, Frist läuft.
        case pending
        /// Frist abgelaufen ohne Landung. Der Aufrufer entscheidet (z. B. tote Uhr, B-509).
        case timedOut
    }

    /// Frist in Sekunden. Begründung: 2,5 s Zielwert (Messung) + 1 s grober Uhrtakt bis zum ersten
    /// echten Wert + ein weiterer Takt Reserve, falls der erste Wert noch innerhalb von 0,5 s am
    /// Ziel liegt. V3.6 verlangt ≥ 3 s; die 3 s waren zu knapp.
    public static let landingDeadline: TimeInterval = 5
    /// So weit muss die Uhr vom Ziel und vom Stand vor dem Sprung entfernt sein
    /// (Melde-Intervall, wie `SeekSettlementPolicy.clockTickSlack`).
    public static let clockMovedAwayMargin: TimeInterval = 0.5
    /// Wie weit vor dem Ziel eine Landung noch zählt (wie `SeekSettlementPolicy.landingTolerance`).
    public static let landingTolerance: TimeInterval = 10
    /// So nah an „alter Stand + gespielte Zeit" ist eine Probe noch durch die alte Wiedergabe
    /// erklärbar: ein grober Uhrtakt (1 s) plus Rauschabstand (0,5 s).
    public static let continuationTolerance: TimeInterval = 1.5

    /// - Parameters:
    ///   - target: Sprungziel in Sekunden.
    ///   - clockAtIssue: rohe VLC-Zeit unmittelbar vor dem Sprungbefehl.
    ///   - displayedPicturesGain: Zuwachs der Bildzähler seit dem Sprungbefehl.
    ///   - clock: rohe VLC-Zeit jetzt (`nil`: keine).
    ///   - elapsed: Sekunden seit dem Sprungbefehl.
    public static func evaluate(
        target: TimeInterval, clockAtIssue: TimeInterval, displayedPicturesGain: Int,
        clock: TimeInterval?, elapsed: TimeInterval, rateFactor: Float = 1
    ) -> Verdict {
        if displayedPicturesGain > 0, let clock, belongsToSeek(
            clock: clock, target: target, clockAtIssue: clockAtIssue, elapsed: elapsed, rateFactor: rateFactor
        ) {
            return .landed
        }
        return elapsed.isFinite && elapsed >= landingDeadline ? .timedOut : .pending
    }

    private static func belongsToSeek(
        clock: TimeInterval, target: TimeInterval, clockAtIssue: TimeInterval,
        elapsed: TimeInterval, rateFactor: Float
    ) -> Bool {
        guard clock.isFinite, target.isFinite, clockAtIssue.isFinite, elapsed.isFinite else { return false }
        let rate = rateFactor.isFinite && rateFactor > 0 ? TimeInterval(rateFactor) : 1
        let awayFromTarget = abs(clock - target) > clockMovedAwayMargin
        let awayFromOldValue = abs(clock - clockAtIssue) > clockMovedAwayMargin
        let lower = target - landingTolerance
        let upper = target + max(elapsed, 0) * rate + clockMovedAwayMargin
        let continuationOfOldPlayback = clockAtIssue + max(elapsed, 0) * rate
        let explainedByOldPlayback = abs(clock - continuationOfOldPlayback) <= continuationTolerance
        return !explainedByOldPlayback && awayFromTarget && awayFromOldValue && clock >= lower && clock <= upper
    }
}
