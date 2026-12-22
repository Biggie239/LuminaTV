import SwiftUI

/// **Nur DEBUG: Rasterüberlagerung per Startargument** (B-898, Plan 4.9 Netz 4; Muster
/// `ArtworkPresentationPreview`, B-882).
///
/// Startargument `-GridOverlay on` blendet Randlinien, Hilfsspalten und das 4-pt-Maß über die
/// laufende App. Jeder andere oder fehlende Wert tut nichts. Gelesen wird **ausschließlich**
/// `ProcessInfo.processInfo.arguments`, nie `UserDefaults`; es wird nichts gespeichert. Jede
/// Sichtprobe liefert Bilder mit und ohne Überlagerung.
///
/// Der gesamte Block steht nicht im Release-Build: kein Argument-String, kein Code.
public enum GridOverlayPreview {
    /// Ob die Überlagerung in dieser Sitzung verlangt ist; im Release-Build immer `false`.
    public static var isRequested: Bool {
        #if DEBUG
        debugIsRequested
        #else
        false
        #endif
    }

    #if DEBUG
    public static let argument = "-GridOverlay"

    private static let debugIsRequested = isRequested(in: ProcessInfo.processInfo.arguments)

    /// Streng validiert: nur `on`, genau so geschrieben, direkt hinter dem Argument.
    public static func isRequested(in arguments: [String]) -> Bool {
        guard let index = arguments.firstIndex(of: argument),
              arguments.indices.contains(index + 1) else { return false }
        return arguments[index + 1] == "on"
    }
    #endif
}

extension View {
    /// Legt die Rasterüberlagerung über die Ansicht, wenn das Debug-Startargument `-GridOverlay on`
    /// gesetzt ist. Im Release-Build tut das nichts.
    @ViewBuilder
    public func gridOverlayIfRequested() -> some View {
        #if DEBUG
        if GridOverlayPreview.isRequested {
            overlay { GridOverlayView().allowsHitTesting(false).ignoresSafeArea() }
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if DEBUG
/// Randlinien, Hilfsspalten und 4-pt-Maß für die Sichtprobe. Rechnet mit `GridMetrics` — dieselbe
/// Quelle wie die Layouts.
private struct GridOverlayView: View {
    var body: some View {
        GeometryReader { proxy in
            #if os(tvOS)
            let metrics = GridMetrics(windowWidth: proxy.size.width, isTV: true)
            #else
            let metrics = GridMetrics(windowWidth: proxy.size.width)
            #endif
            let columns = metrics.helperColumns
            let columnWidth = (metrics.contentWidth - CGFloat(columns - 1) * metrics.columnGap) / CGFloat(columns)
            ZStack(alignment: .topLeading) {
                // Hilfsspalten
                ForEach(0..<columns, id: \.self) { index in
                    Rectangle()
                        .fill(Color.cyan.opacity(0.12))
                        .frame(width: columnWidth, height: proxy.size.height)
                        .offset(x: metrics.margin + CGFloat(index) * (columnWidth + metrics.columnGap))
                }
                // Randlinien links und rechts
                Rectangle().fill(Color.red).frame(width: 1, height: proxy.size.height)
                    .offset(x: metrics.margin)
                Rectangle().fill(Color.red).frame(width: 1, height: proxy.size.height)
                    .offset(x: proxy.size.width - metrics.margin)
                // Apple TV: obere und untere Randlinie der sicheren Ränder (`verticalMargin`, 60 pt)
                if metrics.widthClass == .tv {
                    Rectangle().fill(Color.red).frame(width: proxy.size.width, height: 1)
                        .offset(y: metrics.verticalMargin)
                    Rectangle().fill(Color.red).frame(width: proxy.size.width, height: 1)
                        .offset(y: proxy.size.height - metrics.verticalMargin)
                }
                // 4-pt-Maß am linken Fensterrand: kurze Marke je 4 pt, lange je 16 pt
                Canvas { context, size in
                    var y: CGFloat = 0
                    var step = 0
                    while y < size.height {
                        let length: CGFloat = step % 4 == 0 ? 12 : 6
                        context.fill(Path(CGRect(x: 0, y: y, width: length, height: 0.5)), with: .color(.yellow))
                        y += 4
                        step += 1
                    }
                }
                .frame(width: 12, height: proxy.size.height)
            }
        }
    }
}
#endif
