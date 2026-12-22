import Foundation

/// Reine Rechnung des EPG-Rasters (B-878): Fenster, Koordinaten, Segmente, Laufzustand, Tagesangaben.
///
/// **Neubau, kein Rückholen** (Nutzerentscheid 2026-11-14): Nichts hier stammt aus der Historie des
/// alten Rasters. Der Typ kennt weder SwiftUI noch SwiftData; alles ist mit festen Zeitpunkten
/// testbar. Der Zeitcursor für den tvOS-Fokus steht in `EPGFocusCursor`, die Zellenregeln in
/// `IPTVPresentation`.
public enum EPGGridLayout {

    // MARK: - Fenster

    /// Der Anker springt in halben Stunden — so ändert sich das Fenster (und damit der Cache-
    /// Schlüssel der Oberfläche) nicht jede Minute.
    public static let anchorStep: TimeInterval = 30 * 60
    /// So weit reicht das Fenster zurück. Der Import behält genau so viel (`EPGRetention.pastWindow`
    /// in `IPTVSync` verweist auf diesen Wert; IPTVEPG kann `IPTVSync` nicht importieren).
    public static let pastSpan: TimeInterval = 12 * 3600
    /// So weit reicht das Fenster voraus.
    public static let futureSpan: TimeInterval = 24 * 3600
    /// Feinste sinnvolle Sendungsgranularität für die Deckelrechnung (5 Minuten).
    public static let resolution: TimeInterval = 5 * 60
    /// Reserve über die Rasterzahl hinaus (überlappende oder abweichend geschnittene Sendungen).
    public static let fetchLimitReserve = 8
    /// Segmente unter dieser Dauer werden mit dem Nachbarn zusammengelegt.
    public static let minimumSegmentDuration: TimeInterval = 60
    /// Höchstens so viele Sender je Fensterabfrage.
    public static let maxLookupsPerRead = 32

    /// Jetzt, abgerundet auf volle 30 Minuten **in der Ortszeit** (Zeitzonen mit Viertelstunden-
    /// Versatz würden sonst auf :15/:45 landen).
    public static func anchor(for now: Date, calendar: Calendar = .current) -> Date {
        let offset = TimeInterval(calendar.timeZone.secondsFromGMT(for: now))
        let local = now.timeIntervalSince1970 + offset
        let floored = (local / anchorStep).rounded(.down) * anchorStep
        return Date(timeIntervalSince1970: floored - offset)
    }

    /// `anchor − 12 h ..< anchor + 24 h`.
    public static func window(anchor: Date) -> Range<Date> {
        anchor.addingTimeInterval(-pastSpan)..<anchor.addingTimeInterval(futureSpan)
    }

    /// Obergrenze der Zeilen je Sender für ein Fenster: eine Sendung je 5 Minuten plus Reserve.
    /// 36 Stunden ergeben 440.
    public static func fetchLimit(for window: Range<Date>) -> Int {
        let duration = max(0, window.upperBound.timeIntervalSince(window.lowerBound))
        return Int((duration / resolution).rounded(.up)) + fetchLimitReserve
    }

    // MARK: - Koordinaten

    /// Waagerechte Lage eines Zeitpunkts; `window.lowerBound` liegt bei 0. Nicht geklemmt — ein
    /// Zeitpunkt außerhalb ergibt einen negativen Wert bzw. einen jenseits der Breite.
    public static func x(for date: Date, in window: Range<Date>, pointsPerMinute: Double) -> Double {
        date.timeIntervalSince(window.lowerBound) / 60 * pointsPerMinute
    }

    public static func width(of range: Range<Date>, pointsPerMinute: Double) -> Double {
        max(0, range.upperBound.timeIntervalSince(range.lowerBound)) / 60 * pointsPerMinute
    }

    public static func contentWidth(of window: Range<Date>, pointsPerMinute: Double) -> Double {
        width(of: window, pointsPerMinute: pointsPerMinute)
    }

    // MARK: - Laufzustand

    public enum ProgrammeState: Sendable, Equatable {
        case past, running, upcoming
    }

    /// `start == jetzt` heißt läuft, `stop == jetzt` heißt vorbei (halboffenes Intervall).
    public static func state(start: Date, stop: Date, at now: Date) -> ProgrammeState {
        if now >= stop { return .past }
        if now >= start { return .running }
        return .upcoming
    }

    public static func state(of programme: GridProgramme, at now: Date) -> ProgrammeState {
        state(start: programme.start, stop: programme.stop, at: now)
    }

    // MARK: - Segmente

    public enum Segment: Sendable, Equatable {
        /// Die Sendung mit den **echten** Zeiten; `range` ist der sichtbare, ans Fenster (und an
        /// frühere Sendungen) abgeschnittene Teil.
        case programme(GridProgramme, range: Range<Date>)
        case gap(Range<Date>)

        public var range: Range<Date> {
            switch self {
            case .programme(_, let range), .gap(let range): range
            }
        }

        public var programme: GridProgramme? {
            if case .programme(let programme, _) = self { programme } else { nil }
        }
    }

    /// Zerlegt die Sendungen eines Senders in lückenlose, überlappungsfreie Segmente über das
    /// ganze Fenster.
    ///
    /// - Bei Überlappung gewinnt die **früher beginnende** Sendung (wie `NowNext.select`); bei
    ///   gleichem Beginn die zuerst genannte. Die spätere behält nur den Teil nach dem Ende der
    ///   früheren, oder entfällt ganz.
    /// - Sendungen ohne Dauer (`stop <= start`) entfallen.
    /// - Segmente unter einer Minute werden mit dem längeren Nachbarn zusammengelegt (bei
    ///   Gleichstand mit dem vorigen). Der Nachbar behält seine Identität; sein `range` wächst
    ///   um höchstens diese Minute, die echten Zeiten der Sendung bleiben unberührt.
    /// - Ein leeres Fenster ergibt keine Segmente; ein Sender ohne Sendungen eine einzige Lücke.
    public static func segments(programmes: [GridProgramme], window: Range<Date>) -> [Segment] {
        guard window.lowerBound < window.upperBound else { return [] }

        let ordered = programmes.enumerated()
            .filter { $0.element.stop > $0.element.start }
            .sorted { lhs, rhs in
                lhs.element.start != rhs.element.start
                    ? lhs.element.start < rhs.element.start : lhs.offset < rhs.offset
            }
            .map(\.element)

        var result: [Segment] = []
        var cursor = window.lowerBound
        for programme in ordered {
            let from = max(programme.start, cursor)
            let to = min(programme.stop, window.upperBound)
            guard from < to else { continue }
            if from > cursor { result.append(.gap(cursor..<from)) }
            result.append(.programme(programme, range: from..<to))
            cursor = to
        }
        if cursor < window.upperBound { result.append(.gap(cursor..<window.upperBound)) }
        return mergingShortSegments(result)
    }

    private static func mergingShortSegments(_ input: [Segment]) -> [Segment] {
        var segments = input
        while segments.count > 1,
              let index = segments.firstIndex(where: { duration(of: $0.range) < minimumSegmentDuration }) {
            let short = segments[index].range
            let previous = index > 0 ? duration(of: segments[index - 1].range) : -1
            let next = index + 1 < segments.count ? duration(of: segments[index + 1].range) : -1
            if previous >= next {
                segments[index - 1] = segments[index - 1].extending(to: short.upperBound, from: nil)
            } else {
                segments[index + 1] = segments[index + 1].extending(to: nil, from: short.lowerBound)
            }
            segments.remove(at: index)
        }
        return segments
    }

    private static func duration(of range: Range<Date>) -> TimeInterval {
        range.upperBound.timeIntervalSince(range.lowerBound)
    }

    // MARK: - Zeitplan einer Spur

    /// Zeitpunkte, an denen sich in einer Spur etwas ändert — Futter für `TimelineView(.explicit)`.
    ///
    /// **Beginnt immer mit `window.lowerBound`**, sonst ist der Erstzustand der Ansicht bei nur
    /// künftigen Grenzen unbestimmt. Danach alle Segmentgrenzen und alle echten Sendungsgrenzen
    /// innerhalb des Fensters, aufsteigend und ohne Doppelte.
    public static func timelineBoundaries(segments: [Segment], window: Range<Date>) -> [Date] {
        var dates: Set<Date> = []
        func add(_ date: Date) {
            if date > window.lowerBound, date < window.upperBound { dates.insert(date) }
        }
        for segment in segments {
            add(segment.range.lowerBound)
            add(segment.range.upperBound)
            if let programme = segment.programme {
                add(programme.start)
                add(programme.stop)
            }
        }
        return [window.lowerBound] + dates.sorted()
    }

    // MARK: - Gerenderte Segmente deckeln

    /// Der Teil einer Spur, der tatsächlich als Zellen gebaut wird.
    public struct RenderedSegments: Sendable, Equatable {
        /// Zeitraum vor dem ersten gebauten Segment, der als leerer Platzhalter bleibt (kein
        /// Segment — insbesondere keine „Lücke, die jetzt enthält").
        public let leading: Range<Date>?
        public let segments: [Segment]
        public let trailing: Range<Date>?
    }

    /// Begrenzt eine Spur auf höchstens `maxCount` gebaute Segmente rund um den sichtbaren
    /// Zeitraum. Alles Übrige wird durch höchstens zwei Platzhalter-Zeiträume ersetzt, damit die
    /// Spur ihre Breite behält. Alle Segmente, die den sichtbaren Zeitraum berühren, bleiben
    /// erhalten, sofern ihre Zahl in den Deckel passt; sonst gewinnen die um die Mitte.
    public static func renderedSegments(
        _ segments: [Segment], visible: Range<Date>, maxCount: Int
    ) -> RenderedSegments {
        let budget = max(1, maxCount)
        guard !segments.isEmpty else { return RenderedSegments(leading: nil, segments: [], trailing: nil) }
        guard segments.count > budget else {
            return RenderedSegments(leading: nil, segments: segments, trailing: nil)
        }

        let touching = segments.indices.filter {
            segments[$0].range.lowerBound < visible.upperBound
                && segments[$0].range.upperBound > visible.lowerBound
        }
        var low: Int
        var high: Int
        if let first = touching.first, let last = touching.last, last - first + 1 <= budget {
            low = first
            high = last
        } else {
            let middle = visible.lowerBound.addingTimeInterval(duration(of: visible) / 2)
            let center = nearestIndex(in: segments, to: middle)
            low = center
            high = center
        }
        // Mit Nachbarn auffüllen, abwechselnd nach hinten und vorn.
        var preferEnd = true
        while high - low + 1 < budget {
            let canGrowEnd = high + 1 < segments.count
            let canGrowStart = low > 0
            if canGrowEnd, preferEnd || !canGrowStart {
                high += 1
            } else if canGrowStart {
                low -= 1
            } else {
                break
            }
            preferEnd.toggle()
        }
        // Zu viele berührende Segmente: um die Mitte beschneiden.
        if high - low + 1 > budget { high = low + budget - 1 }

        let slice = Array(segments[low...high])
        let leading = low > 0 ? segments[0].range.lowerBound..<slice[0].range.lowerBound : nil
        let trailing = high < segments.count - 1
            ? slice[slice.count - 1].range.upperBound..<segments[segments.count - 1].range.upperBound : nil
        return RenderedSegments(leading: leading, segments: slice, trailing: trailing)
    }

    /// Index des Segments, das `date` enthält, sonst des nächstgelegenen.
    static func nearestIndex(in segments: [Segment], to date: Date) -> Int {
        if let hit = segments.firstIndex(where: { $0.range.contains(date) }) { return hit }
        var best = 0
        var bestDistance = TimeInterval.infinity
        for (index, segment) in segments.enumerated() {
            let range = segment.range
            let distance = date < range.lowerBound
                ? range.lowerBound.timeIntervalSince(date) : date.timeIntervalSince(range.upperBound)
            if distance < bestDistance {
                bestDistance = distance
                best = index
            }
        }
        return best
    }

    // MARK: - Bauplan einer Spur

    /// Was eine Spur baut: `build` ist der Vorrat um den Ausschnitt, `visible` der tatsächlich
    /// sichtbare Zeitraum (gerastert). Beide ändern sich nur in Stufen, damit die Spuren beim
    /// Scrollen nicht in jedem Bild neu entstehen.
    public struct RenderPlan: Sendable, Equatable {
        public let build: Range<Date>
        public let visible: Range<Date>

        public init(build: Range<Date>, visible: Range<Date>) {
            self.build = build
            self.visible = visible
        }
    }

    /// Raster des sichtbaren Zeitraums.
    public static let visibleStep: TimeInterval = 15 * 60
    /// Schrittweite des Vorrats.
    public static let buildStep: TimeInterval = 4 * 3600

    /// Bauplan für den Zeitpunkt am linken Rand des sichtbaren Rasters.
    ///
    /// - `visible` = linker Rand auf 15 Minuten abgerundet bis zum rechten Rand auf 15 Minuten
    ///   aufgerundet. Er enthält den echten Ausschnitt für **jeden** linken Rand innerhalb derselben
    ///   Viertelstunde.
    /// - `build` = von der 4-Stunden-Stufe des linken Rands bis zum spätesten möglichen rechten Rand
    ///   des gerasterten Ausschnitts in dieser Stufe. Enthält `visible` immer. Kein zusätzlicher
    ///   Vorlauf: Segmente, die in den Vorrat hineinragen, gehören ohnehin dazu, und jede weitere
    ///   Stunde kostet bei jedem Stufenwechsel Zellen in allen sichtbaren Spuren (gemessen).
    public static func renderPlan(
        leadingTime: Date, visibleSpan: TimeInterval, window: Range<Date>
    ) -> RenderPlan {
        let offset = max(0, leadingTime.timeIntervalSince(window.lowerBound))
        let span = max(0, visibleSpan)
        let quarter = (offset / visibleStep).rounded(.down) * visibleStep
        // Aus der Viertelstunde gerechnet, nicht aus dem genauen Rand — sonst wechselte der Wert
        // innerhalb derselben Viertelstunde und die Spuren bauten öfter neu.
        let visibleEnd = ((quarter + span) / visibleStep).rounded(.up) * visibleStep + visibleStep
        let bucket = (offset / buildStep).rounded(.down) * buildStep
        let buildStart = bucket
        let buildEnd = bucket + buildStep + span + 2 * visibleStep
        func date(_ seconds: TimeInterval) -> Date {
            window.lowerBound.addingTimeInterval(seconds)
        }
        return RenderPlan(
            build: date(buildStart)..<date(buildEnd),
            visible: date(quarter)..<date(max(visibleEnd, quarter + visibleStep))
        )
    }

    /// Wie viele Zellen eine Spur höchstens baut: mindestens `minimum`, aber immer genug, um den
    /// gerasterten sichtbaren Zeitraum (Ausschnitt plus bis zu zwei Viertelstunden Rasterung) bei der
    /// feinsten Sendungslänge (`resolution`, 5 Minuten) ganz zu füllen, plus Rand. So bleibt auch ein
    /// breites Fenster (iPad quer, iPhone quer) voll; die frühere feste 64 reichte dort nicht.
    public static func renderBudget(visibleSpan: TimeInterval, minimum: Int = 64, margin: Int = 16) -> Int {
        let quantized = max(0, visibleSpan) + 2 * visibleStep
        let visibleSegments = Int((quantized / resolution).rounded(.up)) + 2
        return max(minimum, visibleSegments + margin)
    }

    // MARK: - Tag und Mitternacht

    /// Ein Kalendertag relativ zu heute; die App formatiert („Heute, Sa. 14. Nov.").
    public struct Day: Sendable, Equatable {
        /// Beginn des Tages in der übergebenen Zeitzone.
        public let start: Date
        /// `0` heute, `-1` gestern, `1` morgen, sonst weiter entfernt.
        public let offsetFromToday: Int
    }

    public static func day(containing date: Date, now: Date, calendar: Calendar = .current) -> Day {
        let dayStart = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        let offset = calendar.dateComponents([.day], from: today, to: dayStart).day ?? 0
        return Day(start: dayStart, offsetFromToday: offset)
    }

    /// Alle Ortszeit-Mitternächte **strikt innerhalb** des Fensters (nicht am Rand — den Rand
    /// beschreibt die Tageszeile).
    public static func midnightMarkers(in window: Range<Date>, calendar: Calendar = .current) -> [Date] {
        var result: [Date] = []
        var cursor = window.lowerBound
        let midnight = DateComponents(hour: 0, minute: 0, second: 0)
        while let next = calendar.nextDate(
            after: cursor, matching: midnight, matchingPolicy: .nextTime
        ), next < window.upperBound {
            result.append(next)
            cursor = next
        }
        return result
    }

    /// Beschriftete Striche der Zeitleiste: volle Vielfache von `step` in **Ortszeit**, innerhalb
    /// des Fensters (Beginn eingeschlossen). Der Schritt (30 oder 60 Minuten) ist Sache der
    /// Schriftbreite und bleibt Parameter.
    public static func tickDates(
        in window: Range<Date>, step: TimeInterval, calendar: Calendar = .current
    ) -> [Date] {
        guard step > 0, window.lowerBound < window.upperBound else { return [] }
        let offset = TimeInterval(calendar.timeZone.secondsFromGMT(for: window.lowerBound))
        let local = window.lowerBound.timeIntervalSince1970 + offset
        var tick = (local / step).rounded(.up) * step - offset
        var result: [Date] = []
        while tick < window.upperBound.timeIntervalSince1970 {
            result.append(Date(timeIntervalSince1970: tick))
            tick += step
        }
        return result
    }
}

extension EPGGridLayout.Segment {
    fileprivate func extending(to newUpper: Date?, from newLower: Date?) -> EPGGridLayout.Segment {
        let old = range
        let merged = (newLower ?? old.lowerBound)..<(newUpper ?? old.upperBound)
        switch self {
        case .programme(let programme, _): return .programme(programme, range: merged)
        case .gap: return .gap(merged)
        }
    }
}

extension EPGGridLayout {
    /// Die Segmente, die eine Spur baut: alle, die den sichtbaren Zeitraum berühren, zuerst; den
    /// Rest des Budgets füllen die Nachbarn nach außen auf, aber nur innerhalb von `build`.
    ///
    /// **Dazu je Seite die nächste Sendung jenseits von `build`** (B-878 D, Fokusweg tvOS): Ohne sie
    /// endete eine Spur nach einer langen Sendung am Vorratsrand — der Fokus fand rechts kein Ziel,
    /// und links/rechts lief ins Leere, obwohl dahinter Programm kommt. Höchstens zwei Segmente je
    /// Seite (eine Lücke und die Sendung dahinter); der Deckel gilt weiter.
    public static func renderedSlice(
        _ segments: [Segment], plan: RenderPlan, maxCount: Int
    ) -> [Segment] {
        let overlapping = segments.indices.filter {
            segments[$0].range.lowerBound < plan.build.upperBound && segments[$0].range.upperBound > plan.build.lowerBound
        }
        guard var low = overlapping.first, var high = overlapping.last else { return [] }
        for _ in 0..<2 where high + 1 < segments.count {
            high += 1
            if segments[high].programme != nil { break }
        }
        for _ in 0..<2 where low > 0 {
            low -= 1
            if segments[low].programme != nil { break }
        }
        return renderedSegments(Array(segments[low...high]), visible: plan.visible, maxCount: maxCount).segments
    }
}
