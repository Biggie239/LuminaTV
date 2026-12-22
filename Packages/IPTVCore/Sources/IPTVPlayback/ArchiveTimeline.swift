import Foundation

/// **Zeitrechnung für „laufende Sendung von vorn" (B-891)** — Konstanten, Abschnittsbildung,
/// Sprung-Einordnung und Fortsetzung nach Abschnittsende.
///
/// Reine Werttypen ohne eigene Uhr (Muster `SeekAccelerator`): „jetzt" und alle Zeitpunkte
/// kommen vom Aufrufer, jede Entscheidung ist im Test nachvollziehbar. Nichts hier berührt eine
/// Adresse; Adressen baut `XtreamClient.archiveURL`.
public enum ArchiveTimeline {
    /// So weit hinter „jetzt" ist die Aufnahme des Anbieters sicher vollständig (Spike, gemessen).
    public static let safetyMargin: TimeInterval = 120
    /// Mindestens so lange muss die Sendung gelaufen sein, damit ein Abschnitt lohnt (R4).
    public static let minimumRunTime: TimeInterval = safetyMargin + 180
    /// Näher als so an „jetzt" zielt ein Sprung zurück zu Live (R2/R4).
    public static let liveEdge: TimeInterval = safetyMargin + 180
    /// Längster Abschnitt in Minuten.
    public static let maximumSegmentMinutes = 240
    /// Höchstens so weit vor dem Abschnittsende gilt ein Ende noch als natürlich.
    public static let naturalEndTolerance: TimeInterval = 15
    /// Abstand zum Dateiende, auf den eine Position geklemmt wird.
    public static let endClearance: TimeInterval = 5
    /// Weniger Fortschritt als das zwischen zwei Neuabrufen zählt als „kein Fortschritt".
    public static let minimumRefetchProgress: TimeInterval = 5

    /// Eine Archivdatei: beginnt an einer vollen Minute, Länge = angefragte Minuten.
    public struct Segment: Sendable, Equatable {
        public let start: Date
        public let minutes: Int

        public init(start: Date, minutes: Int) {
            self.start = start
            self.minutes = minutes
        }

        public var duration: TimeInterval { TimeInterval(minutes) * 60 }
        public var end: Date { start.addingTimeInterval(duration) }
    }

    /// Ergebnis der Abschnittsbildung.
    public enum SegmentOutcome: Sendable, Equatable {
        case segment(Segment)
        /// Bis zum Bezugszeitpunkt (minus Abstand) ist noch keine volle Minute aufgezeichnet.
        case empty
        /// Der Beginn liegt am oder nach dem Sendungsende.
        case programmeEnded
    }

    /// Wohin ein Sprungziel führt.
    public enum SeekOutcome: Sendable, Equatable {
        /// Ziel liegt in der geladenen Datei: Position 0…1 und Sekunden in der Datei (geklemmt).
        case inFile(position: Double, offset: TimeInterval)
        /// Ziel liegt außerhalb: Neuabruf ab `segmentStart` (volle Minute), danach `rest` Sekunden
        /// (0 ..< 60) in der Datei anspringen.
        case refetch(segmentStart: Date, rest: TimeInterval)
        /// Ziel ist näher als die Live-Kante an „jetzt".
        case live
    }

    /// Was nach dem Ende eines Abschnitts geschieht.
    public enum ContinuationOutcome: Sendable, Equatable {
        /// Natürliches Ende: der nächste Abschnitt beginnt genau am Ende des vorigen.
        case next(Segment)
        /// Natürliches Ende, aber Sendung zu Ende (oder kein weiterer Abschnitt möglich): Live.
        case backToLive
        /// Vorzeitiges Ende: Neuabruf ab voller Minute vor der Stelle, danach `rest` anspringen.
        case refetch(segmentStart: Date, rest: TimeInterval)
        /// Zwei Neuabrufe in Folge ohne nennenswerten Fortschritt: aufgeben, keine Schleife.
        case failed
    }

    /// Merkt die Stelle des letzten Neuabrufs, damit eine Schleife ohne Fortschritt auffällt.
    public struct RefetchHistory: Sendable, Equatable {
        private var lastPlace: Date?
        private var lowProgressCount = 0

        public init() {}

        /// Meldet einen Neuabruf an `place`. `false`, wenn dies der zweite Neuabruf in Folge mit
        /// weniger als `minimumRefetchProgress` Fortschritt gegenüber dem vorigen ist.
        mutating func register(place: Date) -> Bool {
            if let lastPlace, place.timeIntervalSince(lastPlace) < ArchiveTimeline.minimumRefetchProgress {
                lowProgressCount += 1
            } else {
                lowProgressCount = 0
            }
            lastPlace = place
            return lowProgressCount < 2
        }

        /// Nach echtem Fortschritt (natürliches Ende, Sprung des Nutzers, neuer Start) vergessen.
        public mutating func reset() {
            self = RefetchHistory()
        }
    }

    // MARK: - Abschnitt bilden

    /// Rundet auf die volle Minute ab (Epochen-Minute; alle Zeitzonen mit vollen Minuten-Offsets
    /// teilen diese Grenzen).
    static func floorToMinute(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60)
    }

    /// Bildet den Abschnitt ab `start` (abgerundet auf die volle Minute). Das Ende ist die letzte
    /// volle Minute vor „`reference` minus Sicherheitsabstand", höchstens das Sendungsende und
    /// `maximumSegmentMinutes`. Länge = Minutenzahl.
    public static func segment(
        from start: Date, reference: Date, programmeEnd: Date
    ) -> SegmentOutcome {
        let begin = floorToMinute(start)
        let programmeEndMinute = floorToMinute(programmeEnd)
        guard begin < programmeEndMinute else { return .programmeEnded }
        let recordedEnd = floorToMinute(reference.addingTimeInterval(-safetyMargin))
        let limit = min(recordedEnd, programmeEndMinute)
        let minutes = min(Int((limit.timeIntervalSince(begin) / 60).rounded(.down)), maximumSegmentMinutes)
        guard minutes > 0 else { return .empty }
        return .segment(Segment(start: begin, minutes: minutes))
    }

    /// „Nächster Abschnitt zum Öffnungszeitpunkt" (Vorausladen): beginnt am Ende des aktuellen
    /// und endet nach der Abschnittsregel, bezogen auf `openedAt` statt auf das spätere Ende.
    public static func nextSegment(
        after current: Segment, openedAt: Date, programmeEnd: Date
    ) -> SegmentOutcome {
        segment(from: current.end, reference: openedAt, programmeEnd: programmeEnd)
    }

    // MARK: - Sprung

    /// Ordnet ein Sprungziel ein. Die Live-Kante gilt zuerst, dann „in der Datei" (Anfang
    /// eingeschlossen, Ende ausgeschlossen), sonst Neuabruf.
    public static func classify(
        target: Date, in segment: Segment?, now: Date
    ) -> SeekOutcome {
        if now.timeIntervalSince(target) < liveEdge { return .live }
        if let segment, target >= segment.start, target < segment.end {
            let offset = min(target.timeIntervalSince(segment.start), segment.duration - endClearance)
            return .inFile(position: offset / segment.duration, offset: offset)
        }
        return refetchTarget(for: target)
    }

    private static func refetchTarget(for place: Date) -> SeekOutcome {
        let start = floorToMinute(place)
        return .refetch(segmentStart: start, rest: place.timeIntervalSince(start))
    }

    // MARK: - Fortsetzung

    /// Die Stelle, an der ein Abschnitt endete: ein anhängiges Sprungziel, falls es eines gab,
    /// sonst die zuletzt belegte Stelle.
    public struct Place: Sendable, Equatable {
        public let seekTarget: Date?
        public let lastPlace: Date

        public init(seekTarget: Date?, lastPlace: Date) {
            self.seekTarget = seekTarget
            self.lastPlace = lastPlace
        }

        /// Maßgeblich ist das Sprungziel (Plan 10.5), nur sonst die zuletzt belegte Stelle.
        var authoritative: Date { seekTarget ?? lastPlace }
    }

    /// Entscheidet nach dem Ende von `segment` anhand der maßgeblichen Stelle (`Place`).
    public static func continuation(
        after segment: Segment,
        place: Place,
        now: Date,
        programmeEnd: Date,
        history: inout RefetchHistory
    ) -> ContinuationOutcome {
        let resolved = place.authoritative
        if segment.end.timeIntervalSince(resolved) <= naturalEndTolerance {
            history.reset()
            switch Self.segment(from: segment.end, reference: now, programmeEnd: programmeEnd) {
            case .segment(let next): return .next(next)
            case .empty, .programmeEnded: return .backToLive
            }
        }
        guard history.register(place: resolved) else { return .failed }
        let start = floorToMinute(resolved)
        return .refetch(segmentStart: start, rest: resolved.timeIntervalSince(start))
    }
}

/// **Darf zu einer laufenden Sendung „von vorn" angeboten werden?** (B-891) — reine Prüfung ohne
/// Uhr; die Gründe einer Absage sind einzeln benannt, damit jeder Fall testbar ist.
public enum ArchiveAvailability {
    /// Die gerade laufende Sendung, wie angezeigt (inkl. `tvg-shift`).
    public struct Programme: Sendable, Equatable {
        public let start: Date
        public let end: Date

        public init(start: Date, end: Date) {
            self.start = start
            self.end = end
        }
    }

    public enum Decision: Sendable, Equatable {
        case offered
        case noArchive
        case noRunningProgramme
        case outsideArchiveWindow
        case tooFresh
        case timeZoneUnknown
    }

    public static func evaluate(
        archiveDays: Int,
        programme: Programme?,
        serverTimeZoneKnown: Bool,
        now: Date
    ) -> Decision {
        guard archiveDays > 0 else { return .noArchive }
        guard let programme, programme.start <= now, now < programme.end else {
            return .noRunningProgramme
        }
        let windowStart = now.addingTimeInterval(-TimeInterval(archiveDays) * 86_400)
        guard programme.start >= windowStart else { return .outsideArchiveWindow }
        guard now.timeIntervalSince(programme.start) >= ArchiveTimeline.minimumRunTime else {
            return .tooFresh
        }
        guard serverTimeZoneKnown else { return .timeZoneUnknown }
        return .offered
    }
}

// MARK: - Sprung in der Engine (Plan K3)

extension ArchiveTimeline {
    /// Die Position (0…1), die eine Engine für einen Sprung auf `seconds` setzt, wenn sie selbst
    /// keine Länge kennt (`knownLengthSeconds` fehlt oder ist 0) und die Anfrage eine Länge
    /// zugesagt hat (`promisedDuration`). `nil` heißt: kein Archiv-Sprung, der gewohnte Weg gilt.
    ///
    /// Ohne `parse` bleibt die Länge eines Abschnitts 0, und ein Zeitsprung scheitert (gemessen);
    /// die Position aus der Zusage trifft dagegen auf 1–3 s genau (Spike Abschnitt 5).
    public static func enginePosition(
        forSeconds seconds: TimeInterval,
        knownLengthSeconds: TimeInterval?,
        promisedDuration: TimeInterval?
    ) -> Double? {
        if let knownLengthSeconds, knownLengthSeconds > 0 { return nil }
        guard let promisedDuration, promisedDuration.isFinite, promisedDuration > 0,
              seconds.isFinite else { return nil }
        return min(max(seconds / promisedDuration, 0), 1)
    }
}
