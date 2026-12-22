import Foundation
import IPTVModels

/// Der Zustand, in dem der Lauf zuletzt war — Eingang des 4.x-Ende-Urteils.
public struct RunEndFacts: Sendable, Equatable {
    /// Folge-Epoche nach einem Neuansatz (V1.3): Sie hat eine Ansatzstelle.
    public struct FollowUp: Sendable, Equatable {
        /// Stelle in Sekunden, an der neu angesetzt wurde. `nil`: Es gab keine glaubwürdige Zeit —
        /// dann lässt sich kein Fortschritt „über die Ansatzstelle" belegen.
        public var anchorTime: TimeInterval?
        /// Die Landung des Neuansatzes an der Ansatzstelle ist **nachgewiesen** (Landebeleg, G2).
        /// Nur dann darf eine späte Ansatzstelle (ab Soll − Toleranz) ohne Zeitbeleg als Titelende
        /// gelten.
        public var landingProven: Bool
        /// Sprung-ID, deren Landung `landingProven` belegt. Der Beleg zählt nur, solange sie die aktuelle
        /// ist (`RunEndFacts.currentSeekID`): Jeder jüngere Sprung entwertet ihn **dauerhaft**, gleich ob er
        /// später landet, abläuft oder offen bleibt.
        public var landingSeekID: Int?

        public init(anchorTime: TimeInterval?, landingProven: Bool = false, landingSeekID: Int? = nil) {
            self.anchorTime = anchorTime
            self.landingProven = landingProven
            self.landingSeekID = landingSeekID
        }
    }

    public var kind: MediaKind
    public var isArchive: Bool
    /// Soll-Laufzeit (`MediaItem.expectedDuration`), falls bekannt.
    public var expectedDuration: TimeInterval?
    /// Die eigene Länge von VLC in Sekunden, falls > 0 (MP4/MKV). Bestimmt nur die Art des
    /// Neuansatzes (Doppelsprung statt Positionssprung, V1.4).
    public var ownLength: TimeInterval?
    /// Letzte glaubwürdige VLC-Zeit (`CrediblePlaybackClock`).
    public var lastCredibleTime: TimeInterval?
    /// Letzte von VLC gelesene Relativposition 0…1 (bei TS ein Byte-Anteil).
    public var lastPosition: Double?
    /// Bisherige Neuansätze ohne Fortschritt dazwischen.
    public var retriesWithoutProgress: Int
    public var followUp: FollowUp?
    /// Ein Sprung blieb unbestätigt (Frist ohne Landung). Zeit und Position sind dann nicht
    /// belegt: Sie werden wie fehlende Beleg-Eingaben behandelt (G2). Der Aufrufer reicht ohnehin
    /// den bestätigten Stand herein; das Feld ist der zweite Riegel.
    public var seekUnconfirmed: Bool
    /// Ein **jüngerer** Sprung ist noch offen (Ziel). Er entzieht Zeit, Position und einem alten
    /// Landebeleg des Folgelaufs den Beleg; ein Neuansatz setzt an seinem Ziel an.
    public var openSeek: RunLocation?
    /// Die aktuelle Sprung-ID des Laufs (`SeekStand.id`).
    public var currentSeekID: Int?

    public init(
        kind: MediaKind, isArchive: Bool = false, expectedDuration: TimeInterval? = nil,
        ownLength: TimeInterval? = nil, lastCredibleTime: TimeInterval? = nil,
        lastPosition: Double? = nil, retriesWithoutProgress: Int = 0, followUp: FollowUp? = nil,
        seekUnconfirmed: Bool = false, openSeek: RunLocation? = nil, currentSeekID: Int? = nil
    ) {
        self.currentSeekID = currentSeekID
        self.seekUnconfirmed = seekUnconfirmed
        self.openSeek = openSeek
        self.kind = kind
        self.isArchive = isArchive
        self.expectedDuration = expectedDuration
        self.ownLength = ownLength
        self.lastCredibleTime = lastCredibleTime
        self.lastPosition = lastPosition
        self.retriesWithoutProgress = retriesWithoutProgress
        self.followUp = followUp
    }
}

/// Wohin ein Neuansatz springt (V1.4).
public enum RetryPoint: Sendable, Equatable {
    /// Sekunden — **nur** mit eigener VLC-Länge (der heutige Doppelsprung bei MP4/MKV). Bei HTTP-TS
    /// trifft ein Zeitsprung nicht (M3); dort gibt es nie `.seconds`.
    case seconds(TimeInterval)
    /// Relativposition 0…1: bei Soll-Laufzeit aus Sekunden / Laufzeit, sonst die zuletzt gelesene
    /// `position`. Bei HTTP-TS trifft nur sie; `time`-Sprünge treffen dort nicht (M3).
    case fraction(Double)
    /// Fehlen Ansatzdaten (weder eigene Länge mit Zeit, noch Soll-Laufzeit mit Zeit, noch
    /// Position): von vorn starten, ohne Sprung.
    case startWithoutSeek
}

public enum RunEndVerdict: Sendable, Equatable {
    case ended
    case retry(at: RetryPoint)
    /// Deckel der Neuansätze erreicht: bestehende Fehlermeldung (U1).
    case failed
}

public extension PlaybackEndDecision {
    /// Toleranz vor der Soll-Laufzeit: mindestens 30 s (Abspänne), sonst 3 % der Laufzeit.
    static let minimumEndTolerance: TimeInterval = 30
    static let endToleranceFraction = 0.03
    /// Aus `position` allein gilt ab diesem Anteil als Ende (V1.3).
    static let positionEndThreshold = 0.97
    /// So weit muss die Zeit in der Folge-Epoche über die Ansatzstelle hinauskommen, damit ein
    /// weiterer Abriss ein neuer Fall statt des Titelendes ist.
    static let followUpProgressMargin: TimeInterval = 5

    static func endTolerance(forExpectedDuration expected: TimeInterval) -> TimeInterval {
        max(minimumEndTolerance, expected * endToleranceFraction)
    }

    /// **Das 4.x-Urteil über das Ende eines Wiedergabelaufs** (V1.3, A1). Ein unaufgefordertes
    /// `Stopping` ist nur das Ende des Laufs; ob der Titel fertig war, sagt diese Funktion.
    ///
    /// 4.x kann nach dem Ende nicht weiterspielen — es gibt nur Ende, Neuansatz oder Fehler. Die
    /// frühere 3.7.4-Fassung (`decide`, „Fehlalarm, weiterspielen") ist mit D2-3 entfallen.
    ///
    /// Reihenfolge der Regeln (Plan D2-3b Abschnitt 4, G2):
    /// 1. Archiv und Live ohne Archiv: `.ended` (U2).
    /// 2. Mit Soll-Laufzeit und Ortsbeleg (Zeit, sonst Position): fertig → `.ended`, sonst Neuansatz.
    ///    **Mit Soll-Laufzeit und ohne Ortsbeleg folgt nie `.ended`:** Neuansatz, bei erschöpftem
    ///    Deckel `.failed`. Einzige Ausnahme: ein Folgelauf, dessen Ansatzstelle schon ab
    ///    Soll − Toleranz liegt **und** dessen Landung nachgewiesen ist.
    /// 3. Ohne Soll-Laufzeit der erste Abriss: Neuansatz; in der Folge-Epoche ohne Fortschritt über
    ///    Ansatzstelle + 5 s: `.ended`.
    /// 4. Ein Neuansatz zählt gegen den Deckel von `PlaybackStallWatch`; ist er erreicht, `.failed`.
    static func decideRunEnd(
        _ facts: RunEndFacts,
        maxRetries: Int = PlaybackStallWatch.maxRecoveriesWithoutProgress
    ) -> RunEndVerdict {
        if facts.isArchive || facts.kind == .live { return .ended }

        if let expected = sanitized(facts.expectedDuration) {
            if let finished = finished(facts, expected: expected) {
                return finished ? .ended : retryOrFail(facts, maxRetries: maxRetries)
            }
            // Bekannte Laufzeit, kein Ortsbeleg: nie `.ended` — außer späte, nachweislich gelandete Ansatzstelle.
            return provenLateLanding(facts, expected: expected) ? .ended : retryOrFail(facts, maxRetries: maxRetries)
        }
        // Ohne Soll-Laufzeit gilt dasselbe: Ein entwerteter Ort belegt kein Ende.
        if !locationRevoked(facts), let followUp = facts.followUp, !progressedBeyondAnchor(facts, followUp: followUp) {
            return .ended
        }
        return retryOrFail(facts, maxRetries: maxRetries)
    }

    /// Hat ein jüngerer Sprung den Ort entwertet (offen oder ohne Landung abgelaufen)?
    private static func locationRevoked(_ facts: RunEndFacts) -> Bool {
        facts.seekUnconfirmed || facts.openSeek != nil
    }

    /// Die späte Ausnahme. Ein Landebeleg zählt nur, solange kein jüngerer Sprung ihn entwertet hat.
    private static func provenLateLanding(_ facts: RunEndFacts, expected: TimeInterval) -> Bool {
        guard !locationRevoked(facts), let followUp = facts.followUp, followUp.landingProven,
              let landingSeekID = followUp.landingSeekID, landingSeekID == facts.currentSeekID,
              let anchor = followUp.anchorTime, anchor.isFinite else { return false }
        return anchor >= expected - endTolerance(forExpectedDuration: expected)
    }

    private static func finished(_ facts: RunEndFacts, expected: TimeInterval) -> Bool? {
        // Ein jüngerer, offener oder unbestätigter Sprung entzieht Zeit und Position den Beleg (G2).
        guard !locationRevoked(facts) else { return nil }
        if let time = facts.lastCredibleTime, time.isFinite, time >= 0 {
            return time >= expected - endTolerance(forExpectedDuration: expected)
        }
        if let position = facts.lastPosition, position.isFinite, position >= 0 {
            return position >= positionEndThreshold
        }
        return nil
    }

    private static func progressedBeyondAnchor(_ facts: RunEndFacts, followUp: RunEndFacts.FollowUp) -> Bool {
        guard let anchor = followUp.anchorTime, let time = facts.lastCredibleTime, time.isFinite else { return false }
        return time > anchor + followUpProgressMargin
    }

    private static func retryOrFail(_ facts: RunEndFacts, maxRetries: Int) -> RunEndVerdict {
        guard facts.retriesWithoutProgress < maxRetries else { return .failed }
        return .retry(at: retryPoint(facts))
    }

    /// Die Ansatzstelle kommt aus **derselben** Regel wie beim Stillstand (`RestartPoint.plan`):
    /// Beide Auslöser liefern bei denselben Fakten dasselbe Ziel.
    private static func retryPoint(_ facts: RunEndFacts) -> RetryPoint {
        // Ein unbestätigter Sprung liefert keine Ansatzstelle: Sie wäre das nie erreichte Ziel.
        if facts.seekUnconfirmed { return .startWithoutSeek }
        let snapshot = RestartPoint.Snapshot(
            confirmedSeconds: facts.lastCredibleTime, confirmedFraction: facts.lastPosition,
            openSeek: facts.openSeek.map(RestartPoint.OpenSeek.init(location:)),
            ownLength: facts.ownLength, expectedDuration: facts.expectedDuration
        )
        switch RestartPoint.plan(from: snapshot).jump {
        case .seconds(let seconds): return .seconds(seconds)
        case .fraction(let fraction): return .fraction(fraction)
        case .none: return .startWithoutSeek
        }
    }

    private static func sanitized(_ value: TimeInterval?) -> TimeInterval? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }
}
