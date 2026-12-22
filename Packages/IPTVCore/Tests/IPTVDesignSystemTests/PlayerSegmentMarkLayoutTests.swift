import CoreGraphics
import Testing
@testable import IPTVDesignSystem

/// Rechentest der Markierung auf der Spur der Spulleiste (B-898 R9-7, Plan §5, Fassung 2 F6/F7).
@Suite("Player — Markierung auf der Spur (PlayerSegmentMarkLayout)")
struct PlayerSegmentMarkLayoutTests {
    private let phone = CGSize(width: 400, height: 4)
    private let tv = CGSize(width: 1600, height: 8)

    private func same(_ first: [CGRect], _ second: [CGRect]) -> Bool {
        first.count == second.count && zip(first, second).allSatisfy { lhs, rhs in
            abs(lhs.minX - rhs.minX) < 1e-9 && abs(lhs.minY - rhs.minY) < 1e-9
                && abs(lhs.width - rhs.width) < 1e-9 && abs(lhs.height - rhs.height) < 1e-9
        }
    }

    @Test("Lage proportional: Anteil mal Breite, volle Höhe der Spur")
    func proportional() {
        let rects = PlayerSegmentMarkLayout.rects(spans: [0.1..<0.2, 0.9..<1.0], size: phone, minWidth: 4)
        #expect(rects.count == 2)
        #expect(same(rects, [CGRect(x: 40, y: 0, width: 40, height: 4), CGRect(x: 360, y: 0, width: 40, height: 4)]))
        let wide = PlayerSegmentMarkLayout.rects(spans: [0.25..<0.5], size: tv, minWidth: 8)
        #expect(same(wide, [CGRect(x: 400, y: 0, width: 400, height: 8)]))
    }

    @Test("Mindestbreite: Ein 5-Sekunden-Abschnitt in einer 2-Stunden-Folge wird 4 (Apple TV 8) breit")
    func minimumWidth() {
        let span = (600.0 / 7200)..<(605.0 / 7200)
        let rects = PlayerSegmentMarkLayout.rects(spans: [span], size: phone, minWidth: 4)
        #expect(rects.count == 1)
        #expect(abs(rects[0].width - 4) < 1e-9)
        let tvRects = PlayerSegmentMarkLayout.rects(spans: [span], size: tv, minWidth: 8)
        #expect(abs(tvRects[0].width - 8) < 1e-9)
        // Ein breiter Abschnitt bleibt unverändert.
        #expect(abs(PlayerSegmentMarkLayout.rects(spans: [0.2..<0.4], size: phone, minWidth: 4)[0].width - 80) < 1e-9)
    }

    @Test("Fassung 2 F6 / E3: Die Endkante bleibt die tatsächliche Endposition, es entsteht nach dem Ende kein Rest vor der Füllung")
    func endEdgeIsTheActualEnd() {
        let spans: [Range<Double>] = [0.0..<(5.0 / 7200), 0.05..<0.0501, 0.3..<0.3001, 0.5..<0.7, 0.99..<1.0]
        for size in [phone, tv] {
            let minWidth = size.height
            let rects = PlayerSegmentMarkLayout.rects(spans: spans, size: size, minWidth: minWidth)
            #expect(rects.count == spans.count)
            for (span, rect) in zip(spans, rects) {
                // Reicht die Füllung bis zum tatsächlichen Ende, ist die Markierung vollständig gedeckt.
                let fillEdge = span.upperBound * size.width
                #expect(abs(rect.maxX - fillEdge) < 1e-9, "Endkante \(rect.maxX) statt \(fillEdge) bei \(span)")
                #expect(rect.minX >= 0)
                // Mindestbreite nur, soweit links Platz bleibt (ein Intro ab 0 ist schmaler).
                #expect(rect.width >= min(minWidth, fillEdge) - 1e-9)
            }
        }
    }

    @Test("Intro 0–5 s bei 7200 s endet auf iPhone- und Apple-TV-Spur exakt bei 5/7200 mal Breite")
    func earlyIntroEndsExactlyAtItsEnd() {
        let span = 0.0..<(5.0 / 7200)
        for (size, minWidth) in [(phone, CGFloat(4)), (tv, CGFloat(8))] {
            let rect = PlayerSegmentMarkLayout.rects(spans: [span], size: size, minWidth: minWidth)[0]
            let end = 5.0 / 7200 * size.width
            #expect(abs(rect.maxX - end) < 1e-9, "Endkante \(rect.maxX) statt \(end)")
            #expect(rect.minX == 0)
            #expect(rect.width <= end + 1e-9 && rect.width < minWidth)
        }
    }

    @Test("Ränder: am rechten Rand bleibt die Markierung in der Spur, am linken wird die Breite begrenzt und die Endkante bleibt")
    func edges() {
        let right = PlayerSegmentMarkLayout.rects(spans: [0.9999..<1.0], size: phone, minWidth: 4)[0]
        #expect(abs(right.maxX - 400) < 1e-9 && right.minX >= 0)
        let left = PlayerSegmentMarkLayout.rects(spans: [0.0..<0.0001], size: phone, minWidth: 4)[0]
        #expect(left.minX == 0 && abs(left.maxX - 0.04) < 1e-9 && abs(left.width - 0.04) < 1e-9)
    }

    @Test("Spur schmaler als die Mindestbreite: höchstens die Spurbreite, die Endkante verschiebt sich nie")
    func narrowerThanMinimum() {
        let size = CGSize(width: 3, height: 4)
        let rects = PlayerSegmentMarkLayout.rects(spans: [0.4..<0.5], size: size, minWidth: 4)
        #expect(rects.count == 1 && abs(rects[0].maxX - 1.5) < 1e-9 && abs(rects[0].width - 1.5) < 1e-9)
        let full = PlayerSegmentMarkLayout.rects(spans: [0.2..<1.0], size: size, minWidth: 4)
        #expect(same(full, [CGRect(x: 0, y: 0, width: 3, height: 4)]))
    }

    @Test("Ungültige Eingaben: nicht endliche, leere, umgekehrte Bereiche und leere Spur fallen weg; Bereiche werden auf 0 bis 1 gekappt")
    func invalidInput() {
        // Eine Spanne mit NaN lässt sich nicht bauen (`Range` bricht ab); nicht endliche Grenzen gibt es nur als Unendlich.
        let bad: [Range<Double>] = [0..<Double.infinity, -Double.infinity..<0.5, 0.5..<0.5, 1.5..<2, -2.0 ..< -1]
        for span in bad {
            #expect(PlayerSegmentMarkLayout.rects(spans: [span], size: phone, minWidth: 4).isEmpty, "\(span)")
        }
        #expect(PlayerSegmentMarkLayout.rects(spans: [], size: phone, minWidth: 4).isEmpty)
        #expect(PlayerSegmentMarkLayout.rects(spans: [0.1..<0.2], size: .zero, minWidth: 4).isEmpty)
        #expect(PlayerSegmentMarkLayout.rects(spans: [0.1..<0.2], size: CGSize(width: CGFloat.nan, height: 4), minWidth: 4).isEmpty)
        let clipped = PlayerSegmentMarkLayout.rects(spans: [-0.5..<0.25, 0.9..<3], size: phone, minWidth: 4)
        #expect(same(clipped, [CGRect(x: 0, y: 0, width: 100, height: 4), CGRect(x: 360, y: 0, width: 40, height: 4)]))
    }

    @Test("Die Rechnung hängt nur an Spurbreite und Bereichen: doppelte Breite verdoppelt Lage und Breite (ab der Mindestbreite)")
    func scalesWithTheTrackOnly() {
        let spans: [Range<Double>] = [0.1..<0.2, 0.8..<1.0]
        let single = PlayerSegmentMarkLayout.rects(spans: spans, size: phone, minWidth: 4)
        let double = PlayerSegmentMarkLayout.rects(spans: spans, size: CGSize(width: 800, height: 4), minWidth: 4)
        #expect(same(double, single.map { CGRect(x: $0.minX * 2, y: 0, width: $0.width * 2, height: 4) }))
    }
}
