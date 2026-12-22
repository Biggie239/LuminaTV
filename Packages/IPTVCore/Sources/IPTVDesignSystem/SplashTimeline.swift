import Foundation

/// **Das Tempo der Startanimation** (B-972, Nutzerentscheid 2026-12-18): Alle Teile der Choreografie bleiben, laufen
/// aber gemeinsam schneller. Die Schritte stehen weiter in den Zeiten der Vorlage (zusammen 3,9 s); ein einziger
/// Faktor bringt sie auf `duration`. So bleibt das Verhältnis der Bewegungen zueinander erhalten.
public enum SplashTimeline {
    /// Gesamtdauer bis zur Freigabe der App.
    public static let duration: TimeInterval = 1.5
    /// Summe der Schritte in der Vorlage.
    public static let referenceDuration: TimeInterval = 3.9

    /// Eine Wartezeit oder Animationsdauer der Vorlage im heutigen Tempo.
    public static func scaled(_ reference: TimeInterval) -> TimeInterval {
        reference * duration / referenceDuration
    }
}

public extension SplashTimeline {
    /// Die Wartezeit **vor** einem Schritt der Choreografie, in den Zeiten der Vorlage.
    struct Step: Sendable {
        let reference: TimeInterval

        /// Die Wartezeit im heutigen Tempo.
        public var pause: TimeInterval { SplashTimeline.scaled(reference) }
    }

    /// Alle Schritte auf iPhone und iPad in Reihenfolge.
    static let phoneSteps: [Step] = sharedSteps + [.subtitle, .subtitleHold]
    /// Alle Schritte auf Apple TV in Reihenfolge.
    static let televisionSteps: [Step] = sharedSteps + [.sweep, .sweepHold]

    private static let sharedSteps: [Step] = [
        .bloom, .body, .pulse, .leftAntenna, .rightAntenna, .flash, .flashFade, .flashEnd, .play, .wordmark,
    ]
}

public extension SplashTimeline.Step {
    /// Bloom
    static let bloom = Self(reference: 0.05)
    /// Korpus
    static let body = Self(reference: 0.20)
    /// Dauer-Pulsieren
    static let pulse = Self(reference: 0.60)
    /// Antenne links
    static let leftAntenna = Self(reference: 0.20)
    /// Antenne rechts
    static let rightAntenna = Self(reference: 0.15)
    /// CRT-Blitz auf
    static let flash = Self(reference: 0.30)
    /// Blitz klingt ab
    static let flashFade = Self(reference: 0.20)
    /// Blitz aus
    static let flashEnd = Self(reference: 0.15)
    /// Play-Dreieck
    static let play = Self(reference: 0.10)
    /// Wortmarke
    static let wordmark = Self(reference: 0.40)
    /// Unterzeile (iPhone, iPad)
    static let subtitle = Self(reference: 0.25)
    /// Bild steht (iPhone, iPad)
    static let subtitleHold = Self(reference: 1.30)
    /// Lichtsweep (Apple TV)
    static let sweep = Self(reference: 0.40)
    /// Bild steht (Apple TV)
    static let sweepHold = Self(reference: 1.15)
}
