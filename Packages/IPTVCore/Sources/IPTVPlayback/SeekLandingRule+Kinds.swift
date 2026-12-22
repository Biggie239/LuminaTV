import Foundation

/// **Landebeleg für die beiden Sprungarten ohne Sekundenziel** (B-930 D2-3b):
/// Anteilssprung bei TS (U4: kein Sekundenziel) und Sprung in Medien ohne Videospur.
///
/// Beide Regeln geben dasselbe `Verdict` wie `evaluate` und werden von `SeekStand.resolve` gleich
/// behandelt. Der Aufrufer reicht **rohe** VLC-Werte, nie `CrediblePlaybackClock` (die verwirft bei
/// anhängigem Sprung jede Probe).
public extension SeekLandingRule {
    /// Um so viel muss sich die Position vom Ziel lösen, damit sie nicht mehr der Zielwert ist, den
    /// VLC nach einem Sprung 2–2,5 s lang meldet. Bei TS ist `position` ein Byte-Anteil.
    static let fractionMovedAwayMargin = 0.002
    /// So weit (Anteil der Datei) darf eine Landung um das Ziel liegen. Weiter entfernte Werte belegen
    /// keinen Ort (0,99 bei Ziel 0,5 ist kein Beleg).
    static let fractionLandingWindow = 0.01
    /// Ohne bekannte Abspielgeschwindigkeit des alten Stands (Anteil je Sekunde) gilt ein Vorwärtssprung
    /// nur als unterscheidbar, wenn er so weit vom alten Stand wegführt, dass normales Weiterspielen ihn
    /// innerhalb der Frist nicht erreichen kann — bei Titeln ab rund einer Minute Länge.
    static let fractionUnknownRateReach = 0.1
    /// Sicherheitsfaktor auf die beobachtete Geschwindigkeit (ungleichmäßig kodierte TS-Dateien).
    static let fractionRateSlack = 2.0

    /// Eine Positionsprobe nach dem Sprungbefehl: Sekunden seit dem Befehl und `position`.
    struct FractionSample: Sendable, Equatable {
        public var elapsed: TimeInterval
        public var position: Double

        public init(elapsed: TimeInterval, position: Double) {
            self.elapsed = elapsed
            self.position = position
        }
    }

    /// **Anteilssprung (TS):** gelandet, wenn
    /// 1. Bilder seit dem Befehl gewachsen sind,
    /// 2. die **letzten beiden** Proben je im Fenster um das Ziel liegen, sich vom Zielwert gelöst haben
    ///    (ein stehender Zielwert zählt nie) und die zweite vorangeht, und
    /// 3. die erste der beiden **nicht durch Weiterspielen des alten Stands erklärbar** ist:
    ///    Ein Rückwärtssprung ist es nie. Ein Vorwärtssprung nur, wenn der Abstand vom alten
    ///    Stand bis zum Fensterrand größer ist als das, was der alte Stand bis zu dieser Probe hätte
    ///    zurücklegen können (`oldRate` × Zeit × `fractionRateSlack`; ohne bekannte Geschwindigkeit
    ///    `fractionUnknownRateReach`).
    /// Bleibt die Herkunft mehrdeutig, gibt es keinen Beleg: Die Regel endet mit `.timedOut`.
    static func evaluateFraction(
        target: Double, positionAtIssue: Double, oldRate: Double? = nil, samples: [FractionSample],
        displayedPicturesGain: Int, elapsed: TimeInterval
    ) -> Verdict {
        if displayedPicturesGain > 0, samples.count >= 2, target.isFinite, positionAtIssue.isFinite {
            let first = samples[samples.count - 2]
            let last = samples[samples.count - 1]
            let inWindow = [first, last].allSatisfy {
                $0.position.isFinite && abs($0.position - target) <= fractionLandingWindow
                    && abs($0.position - target) > fractionMovedAwayMargin
            }
            if inWindow, last.position > first.position,
               !explainedByOldPlayback(first, positionAtIssue: positionAtIssue, oldRate: oldRate) {
                return .landed
            }
        }
        return elapsed.isFinite && elapsed >= landingDeadline ? .timedOut : .pending
    }

    private static func explainedByOldPlayback(
        _ sample: FractionSample, positionAtIssue: Double, oldRate: Double?
    ) -> Bool {
        // Rückwärts: Weiterspielen geht nur vorwärts.
        guard sample.position > positionAtIssue else { return false }
        let reach: Double
        if let oldRate, oldRate.isFinite, oldRate > 0, sample.elapsed.isFinite {
            reach = oldRate * max(sample.elapsed, 0) * fractionRateSlack + fractionLandingWindow
        } else {
            reach = fractionUnknownRateReach
        }
        return sample.position - positionAtIssue <= reach
    }

    /// Eine rohe Uhrprobe nach dem Sprungbefehl: Sekunden seit dem Befehl und VLC-Zeit.
    struct ClockSample: Sendable, Equatable {
        public var elapsed: TimeInterval
        public var clock: TimeInterval

        public init(elapsed: TimeInterval, clock: TimeInterval) {
            self.elapsed = elapsed
            self.clock = clock
        }
    }

    /// Mindestfortschritt zwischen zwei Proben (wie der Startbeleg über die Uhr).
    static let audioMinimumAdvance: TimeInterval = 0.25

    /// **Sprung ohne Videospur:** gelandet, wenn Tonpuffer seit dem Befehl gewachsen sind **und** zwei
    /// Proben (die letzten beiden) je für sich zu diesem Sprung gehören (wie `evaluate`: nicht das
    /// Ziel, nicht der alte Stand, im Korridor, nicht die Fortsetzung des alten Stands) **und**
    /// zwischen ihnen im Tempo vorangehen (mindestens 0,25 s, höchstens verstrichene Zeit × Tempo +
    /// Melde-Spielraum). Ein stehender Zielwert ergibt nie zwei fortschreitende Proben.
    static func evaluateAudio(
        target: TimeInterval, clockAtIssue: TimeInterval, audioGain: Int, samples: [ClockSample],
        elapsed: TimeInterval, rateFactor: Float = 1
    ) -> Verdict {
        let rate = rateFactor.isFinite && rateFactor > 0 ? TimeInterval(rateFactor) : 1
        if audioGain > 0, samples.count >= 2 {
            let first = samples[samples.count - 2]
            let last = samples[samples.count - 1]
            let bothBelong = [first, last].allSatisfy {
                evaluate(
                    target: target, clockAtIssue: clockAtIssue, displayedPicturesGain: 1, clock: $0.clock,
                    elapsed: $0.elapsed, rateFactor: rateFactor
                ) == .landed
            }
            let advance = last.clock - first.clock
            let allowed = max(last.elapsed - first.elapsed, 0) * rate + clockMovedAwayMargin
            if bothBelong, advance >= audioMinimumAdvance * rate, advance <= allowed {
                return .landed
            }
        }
        return elapsed.isFinite && elapsed >= landingDeadline ? .timedOut : .pending
    }
}
