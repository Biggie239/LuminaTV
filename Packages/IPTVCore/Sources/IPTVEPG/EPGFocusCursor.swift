import Foundation

/// Zeit-Cursor-Modell für den tvOS-Fokus im Raster (B-878).
///
/// **Warum kein geometrischer Fokus:** Bei 8 pt je Minute ist eine Vier-Stunden-Sendung
/// bildschirmbreit. Der Fokus „zur überlappenden Zelle der Nachbarspur" landete rein
/// geometrisch auf Zellen außerhalb des Bilds, und die Zeitachse sprang um Stunden. Stattdessen
/// führt die Oberfläche **einen Zeitpunkt** („Cursor"):
/// - hoch/runter: Cursor bleibt, die Nachbarspur fokussiert das Segment, das ihn enthält;
/// - links/rechts: der Fokus wandert zur vorigen/nächsten Sendung derselben Spur, und der
///   Cursor wird auf deren ersten **sichtbaren** Zeitpunkt gesetzt.
///
/// Rein und ohne SwiftUI, damit die Fokuskette im Paket prüfbar ist.
public enum EPGFocusCursor {
    public enum Direction: Sendable, Equatable {
        case left, right
    }

    /// Fokussierbar sind alle Sendungen und die Lücke, die `now` enthält (sie startet den Sender).
    /// Übrige Lücken sind ruhige Füller.
    public static func isFocusable(_ segment: EPGGridLayout.Segment, now: Date) -> Bool {
        switch segment {
        case .programme: true
        case .gap(let range): range.contains(now)
        }
    }

    /// Das Fokusziel einer Spur zum Cursor: das fokussierbare Segment, das den Cursor enthält,
    /// sonst das nächstgelegene fokussierbare. Gibt es keines (etwa wenn `now` außerhalb des
    /// Fensters liegt und die Spur nur aus einer Lücke besteht), zählt jedes Segment — jede
    /// nicht leere Spur hat so immer ein Ziel. `nil` nur bei einer leeren Spur.
    public static func focusTarget(
        in segments: [EPGGridLayout.Segment], cursor: Date, now: Date
    ) -> Int? {
        guard !segments.isEmpty else { return nil }
        let focusable = segments.indices.filter { isFocusable(segments[$0], now: now) }
        let candidates = focusable.isEmpty ? Array(segments.indices) : focusable
        if let hit = candidates.first(where: { segments[$0].range.contains(cursor) }) { return hit }
        return candidates.min { lhs, rhs in
            distance(from: cursor, to: segments[lhs].range) < distance(from: cursor, to: segments[rhs].range)
        }
    }

    /// Links/rechts: das nächste fokussierbare Segment in Richtung und der neue Cursor.
    ///
    /// Der Cursor wird der erste Zeitpunkt des neuen Segments, der **im sichtbaren Bereich**
    /// liegt (`visible`, falls bekannt): Beginnt das Segment links vom Bild, steht der Cursor am
    /// linken Bildrand, sonst am Segmentbeginn. So bleibt eine anschließende Auf-/Ab-Bewegung bei
    /// dem, was man sieht. `nil`, wenn es in dieser Richtung kein Ziel gibt.
    public static func horizontalMove(
        from index: Int, direction: Direction, in segments: [EPGGridLayout.Segment],
        now: Date, visible: Range<Date>? = nil
    ) -> (index: Int, cursor: Date)? {
        guard segments.indices.contains(index) else { return nil }
        let step = direction == .right ? 1 : -1
        var candidate = index + step
        while segments.indices.contains(candidate) {
            if isFocusable(segments[candidate], now: now) {
                let range = segments[candidate].range
                var cursor = range.lowerBound
                if let visible, visible.lowerBound > cursor, visible.lowerBound < range.upperBound {
                    cursor = visible.lowerBound
                }
                return (candidate, cursor)
            }
            candidate += step
        }
        return nil
    }

    // MARK: - tvOS: Cursor und Zeitachse nach einem Fokuswechsel (B-878 D)

    /// Wie viel einer Sendung rechts vom Cursor mindestens sichtbar sein soll — und wie viel vom
    /// Ende einer Sendung, die man von rechts betritt.
    public static let revealSpan: TimeInterval = 30 * 60
    /// Abstand des Fokuspunkts zu den Bildrändern, bevor die Achse nachrückt.
    public static let axisMargin: TimeInterval = 15 * 60

    /// Der Cursor, nachdem der Fokus **in derselben Spur** auf `range` gewechselt ist.
    ///
    /// - rechts: Beginn der Sendung, aber nie vor dem linken Bildrand — eine Sendung, die links
    ///   vom Bild begann, zieht die Achse nicht zurück.
    /// - links, Sendung reicht ins Bild: ebenso der erste sichtbare Zeitpunkt.
    /// - links, Sendung liegt ganz links vom Bild: das **letzte Stück** (`revealSpan`) der Sendung.
    ///   So rückt die Achse nur so weit, wie nötig ist, um das Ende zu zeigen; eine Sechs-Stunden-
    ///   Sendung verschiebt sie nicht um sechs Stunden.
    public static func cursor(
        afterMovingTo range: Range<Date>, direction: Direction, visible: Range<Date>
    ) -> Date {
        if range.upperBound > visible.lowerBound {
            return min(max(range.lowerBound, visible.lowerBound), latest(in: range))
        }
        switch direction {
        case .right: return range.lowerBound
        case .left: return max(range.lowerBound, range.upperBound.addingTimeInterval(-revealSpan))
        }
    }

    /// **Zeitachse in der Zeitdomäne**: der linke Rand, nachdem der Fokus auf
    /// `range` steht und der Cursor bei `cursor` liegt.
    ///
    /// Verschoben wird nur, wenn nötig, und nur so weit wie nötig: Der Fokuspunkt (Cursor, auf die
    /// Sendung geklemmt) und bis zu `revealSpan` dahinter sollen mit `axisMargin` Abstand zu beiden
    /// Rändern im Bild liegen. Ist schon alles sichtbar, bleibt der Rand stehen — deshalb springt
    /// die Achse bei einem Wechsel auf eine lange Sendung in der Nachbarspur nicht. Geklemmt aufs
    /// Fenster.
    public static func leadingTime(
        current leading: Date, visibleSpan span: TimeInterval, focusing range: Range<Date>,
        cursor: Date, window: Range<Date>
    ) -> Date {
        guard span > 0, !window.isEmpty else { return leading }
        let point = min(max(cursor, range.lowerBound), latest(in: range))
        let usableMargin = min(axisMargin, span / 4)
        let reveal = min(range.upperBound.timeIntervalSince(point), revealSpan, span - 2 * usableMargin)
        var result = leading
        let earliest = leading.addingTimeInterval(usableMargin)
        let latestEnd = leading.addingTimeInterval(span - usableMargin)
        if point < earliest {
            result = point.addingTimeInterval(-usableMargin)
        } else if point.addingTimeInterval(max(0, reveal)) > latestEnd {
            result = point.addingTimeInterval(max(0, reveal) + usableMargin - span)
        }
        let maxLeading = max(window.lowerBound, window.upperBound.addingTimeInterval(-span))
        return min(max(result, window.lowerBound), maxLeading)
    }

    /// Der späteste Zeitpunkt, der noch in `range` liegt (halboffen: eine Sekunde vor dem Ende).
    private static func latest(in range: Range<Date>) -> Date {
        max(range.lowerBound, range.upperBound.addingTimeInterval(-1))
    }

    private static func distance(from date: Date, to range: Range<Date>) -> TimeInterval {
        if date < range.lowerBound { return range.lowerBound.timeIntervalSince(date) }
        if date >= range.upperBound { return date.timeIntervalSince(range.upperBound) }
        return 0
    }
}
