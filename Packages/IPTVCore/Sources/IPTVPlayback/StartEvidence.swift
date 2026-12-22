import Foundation

/// **Der bestätigte Start** (B-930 D2-3b, Plan Abschnitt 2, G4/G5, Nutzerentscheide 2026-11-28).
/// Ein Lauf ist erst `confirmed`, wenn ein Beleg vorliegt — das rohe `Playing` genügt nicht
/// (HTTP 404 meldet `Playing` rund 50 ms vor `Error`).
///
/// **Beleg**, gezählt ab Laufbeginn am eigenen Medienobjekt:
/// - **Bild:** Zuwachs `displayedPictures` ≥ 1.
/// - **Ton:** Zuwachs `playedAudioBuffers` ≥ 1.
/// - **Uhr:** zwei glaubwürdige Proben desselben Laufs ohne Sprung dazwischen, die spätere ≥ 0,25 s weiter
///   (`CrediblePlaybackClock.provenTime`). Eine einzelne Probe belegt nichts.
/// - **Bei Live und Radio zusätzlich ein wachsender Datenzufluss** (`readBytes`): Er zählt dort als
///   eigener Beleg, damit ein laufender Sender ohne Uhr nicht als tot gilt. **Wachsend heißt: in
///   mindestens zwei aufeinanderfolgenden Ablesungen größer geworden** — der einmalige Rumpf einer
///   Fehlerseite (404) ist kein Zufluss.
///
/// Reine Entscheidung; Startbeleg, Landebeleg (`SeekStand.resolve`) und Ortswiedergewinnung
/// (`SeekStand.recover`) sind getrennt spezifiziert.
public enum StartEvidence {
    /// Wie viele aufeinanderfolgende Ablesungen mit Zuwachs den Datenzufluss als „wachsend" belegen.
    public static let requiredDataGrowthSteps = 2

    /// Art des Mediums, soweit sie den Beleg bestimmt.
    public struct MediaProfile: Sendable, Equatable {
        public var isLive: Bool
        /// Erwartet das Medium ein Bild? `false`: Radio bzw. reiner Ton.
        public var expectsVideo: Bool
        /// Wie ein Halt vor der Reife des Laufs beim Fortsetzen behandelt wird (B-930 D2-4b, U5): Film, Serie und Archiv
        /// springen an die Haltestelle, echtes Live lädt neu. Vorgabe ist der Sprung; die Engine setzt `.reopen` genau für
        /// Live ohne Archiv-Abschnitt.
        public var heldResume: HeldResumeProfile

        public init(isLive: Bool, expectsVideo: Bool = true, heldResume: HeldResumeProfile = .seekBack) {
            self.isLive = isLive
            self.expectsVideo = expectsVideo
            self.heldResume = heldResume
        }

        /// Für Live und Radio zählt der Datenzufluss als Beleg.
        public var acceptsDataFlow: Bool { isLive || !expectsVideo }
    }

    /// Ablesung seit Laufbeginn (kumuliert).
    public struct Reading: Sendable, Equatable {
        public var displayedPicturesGain: Int
        public var audioGain: Int
        public var readBytesGain: Int
        public var clockProven: Bool

        public init(displayedPicturesGain: Int = 0, audioGain: Int = 0, readBytesGain: Int = 0, clockProven: Bool = false) {
            self.displayedPicturesGain = displayedPicturesGain
            self.audioGain = audioGain
            self.readBytesGain = readBytesGain
            self.clockProven = clockProven
        }

        /// Ein Ausgabebeleg (Bild oder Ton), unabhängig von Uhr und Datenzufluss.
        public var hasOutput: Bool { displayedPicturesGain > 0 || audioGain > 0 }
    }

    /// - Parameter dataGrowthSteps: aufeinanderfolgende Ablesungen, in denen `readBytes` wuchs.
    public static func confirms(_ reading: Reading, profile: MediaProfile, dataGrowthSteps: Int) -> Bool {
        if reading.hasOutput || reading.clockProven { return true }
        return profile.acceptsDataFlow && dataGrowthSteps >= requiredDataGrowthSteps
    }
}

/// Das Gegenmittel nach einem frühen Halt (Stufe 1 des Plans D2-4b, 4.1): Film, Serie und Archiv springen an die Haltestelle, echtes Live
/// lädt neu.
public enum HeldResumeProfile: Sendable, Equatable, CaseIterable {
    case seekBack
    case reopen
}

/// Eine Stelle im Titel — Sekunden **oder** Anteil. Bei HTTP-TS gibt es keine belastbaren Sekunden
/// (U4): Dort ist der Anteil die Stelle, und er wird nie in Sekunden umgerechnet.
public enum RunLocation: Sendable, Equatable {
    case seconds(TimeInterval)
    case fraction(Double)

    public static let secondsTolerance: TimeInterval = PlaybackStallWatch.progressTolerance
    public static let fractionTolerance = 0.005

    /// Liegt diese Stelle über `other` hinaus? Verschiedene Arten sind nicht vergleichbar → `false`.
    public func isBeyond(_ other: RunLocation) -> Bool {
        switch (self, other) {
        case let (.seconds(lhs), .seconds(rhs)): lhs > rhs + Self.secondsTolerance
        case let (.fraction(lhs), .fraction(rhs)): lhs > rhs + Self.fractionTolerance
        default: false
        }
    }

    var isValid: Bool {
        switch self {
        case .seconds(let value): value.isFinite && value >= 0
        case .fraction(let value): value.isFinite && value >= 0
        }
    }
}
