import Foundation

/// **Koordination der waagerechten Zeitachse des EPG-Rasters** (B-1006).
///
/// **Schutzbedingung:** Die gemerkte Zeit am linken Rand (`leadingTime`) darf ausschließlich aus einem
/// waagerechten Versatz abgeleitet werden, der zum **aktuellen Koordinatenrahmen** (`pointsPerMinute`,
/// `contentWidth`, `window`) und **nach Abschluss** jeder laufenden Neupositionierung gehört — nie aus
/// einem unveränderten alten Pixelversatz unter einem neuen Maßstab (z. B. beim Auf- oder Zuklappen
/// über die 700-pt-Schwelle oder bei einem Schriftgrößenwechsel) und nie aus einem Zwischen- oder
/// Klemmzustand, solange der `ScrollView` noch die alte Inhaltsbreite trägt.
///
/// Rein und ohne SwiftUI, damit alle Reihenfolgen von Geometrie-, Maß-, Fenster- und Bedienereignissen
/// deterministisch im Paket prüfbar sind.
public struct EPGGridHorizontalAxis: Sendable, Equatable {
    /// Maßstab und Zeitfenster, auf die sich ein waagerechter Pixelversatz bezieht.
    public struct Frame: Sendable, Equatable {
        public let pointsPerMinute: Double
        public let contentWidth: Double
        public let window: Range<Date>

        public init(pointsPerMinute: Double, contentWidth: Double, window: Range<Date>) {
            self.pointsPerMinute = pointsPerMinute
            self.contentWidth = contentWidth
            self.window = window
        }

        /// Waagerechter Versatz, bei dem `date` direkt rechts der Senderspalte steht.
        public func offset(for date: Date) -> Double {
            max(0, EPGGridLayout.x(for: date, in: window, pointsPerMinute: pointsPerMinute))
        }

        /// Zeit am linken Rand für einen waagerechten Versatz `offsetX`.
        public func date(for offsetX: Double) -> Date {
            guard pointsPerMinute > 0 else { return window.lowerBound }
            return window.lowerBound.addingTimeInterval(max(0, offsetX) / pointsPerMinute * 60)
        }

        /// Viertelstunden-Stufe ab `window.lowerBound` (für Bauplan und Tageszeile).
        public func quarter(for date: Date) -> Int {
            Int((date.timeIntervalSince(window.lowerBound) / (15 * 60)).rounded(.down))
        }
    }

    /// Gemessene Geometrie des waagerechten `ScrollView` in Punkten.
    public struct Geometry: Sendable, Equatable {
        public let offsetX: Double
        public let contentWidth: Double
        public let containerWidth: Double

        public init(offsetX: Double, contentWidth: Double, containerWidth: Double) {
            self.offsetX = offsetX
            self.contentWidth = contentWidth
            self.containerWidth = containerWidth
        }

        /// Größtmöglicher waagerechter Scrollversatz bei dieser Inhalts- und Fensterbreite.
        public var maxOffsetX: Double {
            max(0, contentWidth - containerWidth)
        }
    }

    /// Was die Oberfläche nach einem Ereignis ausführen soll.
    public struct Action: Sendable, Equatable {
        /// Zielversatz in Punkten (`nil` = nicht verschieben).
        public let scrollToX: Double?
        /// Ob der Sprung animiert sein darf (`false` bei Erstposition und Neupositionierung).
        public let animated: Bool
        /// Neue Randzeit für Bauplan und Tageszeile (`nil` = unverändert).
        public let planLeadingTime: Date?

        public static let none = Action(scrollToX: nil, animated: false, planLeadingTime: nil)

        public init(scrollToX: Double? = nil, animated: Bool = false, planLeadingTime: Date? = nil) {
            self.scrollToX = scrollToX
            self.animated = animated
            self.planLeadingTime = planLeadingTime
        }
    }

    private struct PendingTarget: Sendable, Equatable {
        let time: Date
        let frame: Frame
        let animated: Bool
        var retriesRemaining: Int
    }

    private struct PlanKey: Sendable, Equatable {
        let quarter: Int
        let windowLowerBound: Date
    }

    /// Toleranz in Punkten, ab der eine gemessene Inhaltsbreite zum Zielrahmen passt.
    public static let widthTolerance: Double = 2
    /// Toleranz in Punkten, ab der ein gemessener Versatz als angekommen gilt.
    public static let offsetTolerance: Double = 2
    /// Höchstzahl an Nachkorrekturen, wenn der erste Sprung noch gegen die alte Inhaltsbreite lief.
    public static let maxRepositionRetries = 3

    /// Die maßgebliche Zeit am linken Rand rechts der Senderspalte.
    public private(set) var leadingTime: Date?
    /// Der zuletzt übernommene Koordinatenrahmen (ausschließlich über `syncFrame` gewechselt).
    private var syncedFrame: Frame?
    /// Laufende programmatische Positionierung (Erstposition, Maß-/Fensterwechsel oder „Jetzt“).
    private var pending: PendingTarget?
    /// Zuletzt akzeptierte Geometrie aus **genau dem aktuellen Aufenthalt** in `syncedFrame`.
    /// Wird bei jedem Rahmenwechsel verworfen, sodass ein schnelles Zurückfalten (A → B → A) nie
    /// einen alten Messwert aus dem vorigen Aufenthalt wiederverwendet.
    private var lastSample: Geometry?
    /// Zuletzt für Bauplan und Tageszeile gemeldete Viertelstunde.
    private var reportedPlanKey: PlanKey?

    public init() {}

    /// Ob gerade eine programmatische Positionierung auf Bestätigung wartet.
    public var isRepositioning: Bool { pending != nil }

    /// Programmatische Positionierung auf `targetTime` (Erstposition oder „Jetzt“).
    /// Überschreibt jede laufende Neupositionierung.
    public mutating func position(to targetTime: Date, in frame: Frame, animated: Bool) -> Action {
        leadingTime = targetTime
        syncFrame(frame)
        let targetX = frame.offset(for: targetTime)
        let planTime = recordPlan(for: targetTime, in: frame, force: true)
        if !animated, let lastSample, isAtTarget(geometry: lastSample, targetX: targetX, frame: frame) {
            pending = nil
            return Action(scrollToX: nil, animated: false, planLeadingTime: planTime)
        }
        pending = PendingTarget(
            time: targetTime, frame: frame, animated: animated, retriesRemaining: Self.maxRepositionRetries
        )
        return Action(scrollToX: targetX, animated: animated, planLeadingTime: planTime)
    }

    /// Der Koordinatenrahmen (`pointsPerMinute`, `contentWidth` oder `window`) hat sich geändert.
    ///
    /// - Beim ersten Aufruf wird auf `fallbackNow` positioniert.
    /// - Ändert sich der Zeitmaßstab oder das Zeitfenster, wird die bisherige `leadingTime` ohne
    ///   Animation an die entsprechende Pixelposition im neuen Rahmen überführt.
    /// - Ändert sich nur die Gesamtbreite bei gleichem Maßstab und Fenster (etwa geänderte
    ///   Senderspalte ohne neuen Zeitmaßstab), bleibt der bestehende Versatz stehen.
    public mutating func frameChanged(to newFrame: Frame, fallbackNow: Date) -> Action {
        guard let previous = syncedFrame else {
            return position(to: fallbackNow, in: newFrame, animated: false)
        }
        if previous == newFrame {
            return .none
        }
        let scaleOrWindowChanged = previous.pointsPerMinute != newFrame.pointsPerMinute
            || previous.window != newFrame.window
        if !scaleOrWindowChanged, pending == nil {
            syncFrame(newFrame)
            if let leadingTime {
                return Action(scrollToX: nil, animated: false, planLeadingTime: recordPlan(for: leadingTime, in: newFrame, force: true))
            }
            return .none
        }
        let target = pending?.time ?? leadingTime ?? fallbackNow
        return position(to: target, in: newFrame, animated: false)
    }

    /// Verarbeitet eine neue Scroll-Geometrie unter dem aktuellen Rahmen `frame`.
    public mutating func receive(geometry: Geometry, in frame: Frame) -> Action {
        // Ein Maß- oder Fensterwechsel liegt in der Ansicht schon vor, aber `frameChanged` lief noch nicht:
        // Diesen Versatz unter dem neuen Rahmen weder deuten noch speichern.
        guard let syncedFrame, syncedFrame == frame else {
            return .none
        }

        // Der ScrollView trägt noch nicht die Inhaltsbreite des aktuellen Rahmens (Layout steht noch aus).
        guard matchesContentWidth(geometry.contentWidth, expected: frame.contentWidth) else {
            return .none
        }

        lastSample = geometry

        if var target = pending {
            let rawTargetX = target.frame.offset(for: target.time)
            let clampedTargetX = min(rawTargetX, geometry.maxOffsetX)
            if abs(geometry.offsetX - clampedTargetX) <= Self.offsetTolerance {
                pending = nil
                if clampedTargetX + Self.offsetTolerance < rawTargetX {
                    let clampedTime = frame.date(for: geometry.offsetX)
                    leadingTime = clampedTime
                    return Action(
                        scrollToX: nil, animated: false,
                        planLeadingTime: recordPlan(for: clampedTime, in: frame, force: false)
                    )
                }
                return .none
            }
            if target.animated {
                // Laufende „Jetzt“-Animation nicht durch Nachsprung abbrechen.
                return .none
            }
            if target.retriesRemaining > 0 {
                target.retriesRemaining -= 1
                pending = target
                return Action(scrollToX: clampedTargetX, animated: false, planLeadingTime: nil)
            }
            // Begrenzte Versuche aufgebraucht: nicht endlos nachspringen, aber auch keine falsche Zeit erzwingen.
            pending = nil
            return .none
        }

        let measured = frame.date(for: geometry.offsetX)
        leadingTime = measured
        return Action(
            scrollToX: nil, animated: false,
            planLeadingTime: recordPlan(for: measured, in: frame, force: false)
        )
    }

    /// Der Nutzer beginnt selbst zu wischen: jede laufende Neupositionierung im bereits übernommenen
    /// Rahmen sofort abbrechen, damit das Raster nie gegen den Finger arbeitet. Meldungen für einen
    /// noch nicht übernommenen Rahmen werden verworfen, damit `frameChanged` den Wechsel nicht überspringt.
    public mutating func userInteractionStarted(in frame: Frame) -> Action {
        guard let syncedFrame, syncedFrame == frame, let target = pending, target.frame == frame else {
            return .none
        }
        pending = nil
        return adoptLastMeasuredGeometry(in: frame)
    }

    /// Der `ScrollView` ist zur Ruhe gekommen: eine noch offene animierte „Jetzt“-Fahrt im bereits
    /// übernommenen Rahmen abschließen.
    public mutating func scrollBecameIdle(in frame: Frame) -> Action {
        guard let syncedFrame, syncedFrame == frame, let target = pending, target.animated, target.frame == frame else {
            return .none
        }
        pending = nil
        return adoptLastMeasuredGeometry(in: frame)
    }

    /// Nur für reine Beobachter (tvOS mit eigener Fokusachse): verbucht die Zeit ohne eigene Sprünge.
    public mutating func observeExternallyControlled(offsetX: Double, in frame: Frame) -> Date? {
        let measured = frame.date(for: offsetX)
        leadingTime = measured
        syncFrame(frame)
        return recordPlan(for: measured, in: frame, force: false)
    }

    /// Einzige Schreibstelle für `syncedFrame`: jeder Wechsel verwirft die zwischengespeicherte Messung.
    private mutating func syncFrame(_ newFrame: Frame) {
        if syncedFrame != newFrame {
            syncedFrame = newFrame
            lastSample = nil
        }
    }

    private mutating func adoptLastMeasuredGeometry(in frame: Frame) -> Action {
        guard let lastSample else { return .none }
        let measured = frame.date(for: lastSample.offsetX)
        leadingTime = measured
        return Action(
            scrollToX: nil, animated: false,
            planLeadingTime: recordPlan(for: measured, in: frame, force: false)
        )
    }

    private func matchesContentWidth(_ measured: Double, expected: Double) -> Bool {
        abs(measured - expected) <= Self.widthTolerance
    }

    private func isAtTarget(geometry: Geometry, targetX: Double, frame: Frame) -> Bool {
        guard matchesContentWidth(geometry.contentWidth, expected: frame.contentWidth) else { return false }
        let clamped = min(targetX, geometry.maxOffsetX)
        return abs(geometry.offsetX - clamped) <= Self.offsetTolerance
    }

    private mutating func recordPlan(for date: Date, in frame: Frame, force: Bool) -> Date? {
        let key = PlanKey(quarter: frame.quarter(for: date), windowLowerBound: frame.window.lowerBound)
        if !force, reportedPlanKey == key { return nil }
        reportedPlanKey = key
        return frame.window.lowerBound.addingTimeInterval(Double(key.quarter) * 15 * 60)
    }
}
