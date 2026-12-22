import Foundation

/// **Der Sprungstand als eigener reiner Wert** (B-930 D2-3b, Plan Abschnitt 3, G5, G11): vier
/// Zustände `none → pending → landed | unconfirmed`. Er trennt, was heute eine Variable
/// (`pendingSeek == nil`) vermengt: ein Sprung, der **gelandet** ist, und einer, dessen Frist
/// **ablief, ohne dass etwas ankam**.
///
/// - `landed`: Der Ort ist belegt; die Uhr wird auf das Ziel umgesetzt (`rebase(expectedStart:)`).
/// - `unconfirmed`: Die Anzeige ist frei, aber **es gibt keinen bestätigten Stand** — die Uhr wird nicht
///   auf das Ziel umgesetzt (`rebaseWithoutExpectation`), Fortschrittsbeleg und Ende-Urteil sehen
///   nichts, bis der Ort wiedergewonnen ist.
///
/// **Drei getrennt spezifizierte Belege (G5):**
/// 1. *Startbeleg* gehört nicht hierher (`StartEvidence`).
/// 2. *Landebeleg* (`resolve`): immer das Urteil der passenden Regel — Sekundensprung
///    `SeekLandingRule.evaluate`, Anteilssprung (TS) `evaluateFraction`, ohne Videospur
///    `evaluateAudio` (Tonzuwachs plus zwei fortschreitende Proben, die zum Sprung gehören).
/// 3. *Wiedergewinnung des Orts* nach `unconfirmed` (`recover`): Bild- bzw. Tonzuwachs seit dem
///    Sprung **plus** belegte Uhr. Der bestätigte Stand ist dann der Wert, an dem VLC wirklich
///    steht, nicht das Ziel.
public struct SeekStand: Sendable, Equatable {
    public enum Stand: Sendable, Equatable, CaseIterable {
        case none
        case pending
        case landed
        case unconfirmed
    }

    /// Was die Engine im Takt über den offenen Sprung weiß.
    public struct Reading: Sendable, Equatable {
        /// Das Urteil der **zur Sprungart passenden** Regel (`evaluate`, `evaluateFraction`,
        /// `evaluateAudio`). Es allein entscheidet über Landung und Frist.
        public var rule: SeekLandingRule.Verdict

        public init(rule: SeekLandingRule.Verdict) {
            self.rule = rule
        }
    }

    public private(set) var stand = Stand.none
    /// Kennung des offenen bzw. letzten Sprungs. Jeder Sprung bekommt eine neue: Ein Rücklauf mit
    /// einer älteren Kennung gehört zu einem ersetzten Sprung und ändert nichts.
    public private(set) var id = 0

    public init() {}

    /// Ein Sprung wird ausgelöst — auch aus `unconfirmed` oder `landed`: Er verwirft den alten Stand.
    /// - Returns: die Kennung dieses Sprungs.
    @discardableResult
    public mutating func issue() -> Int {
        id += 1
        stand = .pending
        return id
    }

    /// Ordnet den offenen Sprung ein. Nur aus `pending`; sonst bleibt der Stand.
    @discardableResult
    public mutating func resolve(_ reading: Reading) -> Stand {
        guard stand == .pending else { return stand }
        switch reading.rule {
        case .landed: stand = .landed
        case .timedOut: stand = .unconfirmed
        case .pending: break
        }
        return stand
    }

    /// Wie `resolve`, aber gebunden an den Sprung `seekID` und **nur beim tatsächlichen Übergang**:
    /// `nil` für einen fremden Sprung und wenn sich nichts geändert hat.
    public mutating func transition(_ reading: Reading, seekID: Int) -> Stand? {
        // Nur aus `pending`: Danach ist jeder weitere Aufruf `nil` — ein Übergang geschieht einmal.
        guard seekID == id, stand == .pending else { return nil }
        let after = resolve(reading)
        return after == .pending ? nil : after
    }

    /// Wiedergewinnung des Orts: nur aus `unconfirmed`. Video: Bildzuwachs seit dem Sprung; ohne
    /// Videospur: Tonzuwachs; beide mit belegter Uhr.
    @discardableResult
    public mutating func recover(
        hasVideo: Bool, displayedPicturesGain: Int, audioGain: Int, clockProven: Bool
    ) -> Stand {
        guard stand == .unconfirmed, clockProven else { return stand }
        let output = hasVideo ? displayedPicturesGain > 0 : audioGain > 0
        if output { stand = .landed }
        return stand
    }

    /// Was für die Wiedergewinnung des Orts vorliegt (seit dem Sprung).
    public struct RecoveryEvidence: Sendable, Equatable {
        public var hasVideo: Bool
        public var displayedPicturesGain: Int
        public var audioGain: Int
        public var clockProven: Bool

        public init(hasVideo: Bool, displayedPicturesGain: Int, audioGain: Int, clockProven: Bool) {
            self.hasVideo = hasVideo
            self.displayedPicturesGain = displayedPicturesGain
            self.audioGain = audioGain
            self.clockProven = clockProven
        }
    }

    /// Wie `recover`, gebunden an den Sprung `seekID`, nur beim tatsächlichen Übergang.
    public mutating func recoverTransition(seekID: Int, _ evidence: RecoveryEvidence) -> Stand? {
        guard seekID == id, stand == .unconfirmed else { return nil }
        let after = recover(
            hasVideo: evidence.hasVideo, displayedPicturesGain: evidence.displayedPicturesGain,
            audioGain: evidence.audioGain, clockProven: evidence.clockProven
        )
        return after == .unconfirmed ? nil : after
    }

    /// Neuer Lauf oder Medienwechsel: kein Sprung mehr offen.
    public mutating func reset() {
        // Auch ein noch ausstehender Rücklauf des alten Sprungs wird damit fremd.
        id += 1
        stand = .none
    }

    /// Hat der Lauf einen bestätigten Stand? (`none` und `landed`.)
    public var hasConfirmedLocation: Bool { stand == .none || stand == .landed }
}
