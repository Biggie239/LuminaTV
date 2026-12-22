import SwiftUI

/// Lage der Markierungen auf der Spur der Spulleiste (B-898 R9-7) als reine Rechnung: Größe der Spur und Anteilsbereiche
/// hinein, Rechtecke heraus. Keine Uhr, keine Umgebung, **kein Fortschritt** — die Zeichnung hängt nur an Größe und
/// Bereichen (Fassung 2, F7).
///
/// **Mindestbreite und Endkante.** Die rechte Kante ist **immer** die tatsächliche Endposition (Anteil mal Spurbreite). Ein
/// Abschnitt, der schmaler ist als `minWidth`, wird nur nach links ausgedehnt, und die Breite ist am linken Spurrand
/// begrenzt: Sie reicht höchstens bis zur Endkante selbst. Das ist Absicht (Nutzerentscheid E3, Fassung 2 F6):
/// Die Amber-Füllung deckt die Markierung bis zu ihrer tatsächlichen Endposition, und es bleibt nach dem Ende nie ein heller
/// Rest vor der Füllung stehen — auch nicht bei einem Intro ab Sekunde 0 (dort ist die Markierung dann schmaler als `minWidth`).
public enum PlayerSegmentMarkLayout {
    /// Rechtecke in der Größe der Spur, aufsteigend wie die Eingabe. Bereiche außerhalb von 0 bis 1 werden gekappt; nicht endliche,
    /// leere oder umgekehrte Bereiche fallen weg, ebenso jede Rechnung mit leerer Spur.
    public static func rects(spans: [Range<Double>], size: CGSize, minWidth: CGFloat) -> [CGRect] {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return [] }
        let floor = minWidth.isFinite ? min(max(minWidth, 0), size.width) : 0
        return spans.compactMap { span in
            guard span.lowerBound.isFinite, span.upperBound.isFinite else { return nil }
            let start = min(max(span.lowerBound, 0), 1)
            let end = min(max(span.upperBound, 0), 1)
            guard start < end else { return nil }
            // Feste rechte Kante, Breite nach links ausgedehnt und am linken Spurrand begrenzt.
            let right = end * size.width
            let width = min(max((end - start) * size.width, floor), right)
            return CGRect(x: right - width, y: 0, width: width, height: size.height)
        }
    }
}

/// Alle Markierungen als **eine** Form (ein Pfad für alle Abschnitte). Kein `ForEach`, kein `GeometryReader`, kein
/// Fortschritt: Die Form rechnet nur beim Wechsel von Größe oder Bereichen neu, nicht im Sekundentakt.
struct PlayerSegmentMarksShape: Shape {
    let spans: [Range<Double>]
    let minWidth: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for mark in PlayerSegmentMarkLayout.rects(spans: spans, size: rect.size, minWidth: minWidth) {
            path.addRect(mark.offsetBy(dx: rect.minX, dy: rect.minY))
        }
        return path
    }
}
