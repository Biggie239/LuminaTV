import SwiftUI

/// Flacher Fortschrittsbalken des Players aus zwei Formen (B-898 R9-1, Plan R9 §5): Spur und flache Amber-Füllung über
/// `scaleEffect`. Abgeleitet vom Zeilenbalken der Senderliste (R8a-2, `ChannelRowProgressBar`), aber im Paket, damit
/// Live-Fortschritt, Zap-Banner und Prüfstand ihn teilen. Kein `GeometryReader`, kein System-`ProgressView`, **kein
/// eigenes Zugänglichkeitselement**: Die Zeiten daneben tragen die Information, ein Prozentwert wäre ein zweiter Takt.
///
/// **Markierung (R9-7).** Mit `marks` (Anteilsbereiche 0 bis 1, Vorgabe leer) liegt zwischen Spur und Füllung eine einzige
/// helle Form; die Füllung deckt sie (Nutzerentscheid E3). Ohne Bereiche zeichnet der Balken exakt wie vorher — Live-Fortschritt
/// und Zap-Banner bleiben unberührt. Die Form hängt nur an Größe und Bereichen, nie am Fortschritt.
///
/// Die Höhe kommt vom Aufrufer (`PlayerChromeMetrics.trackHeight`: 4, Apple TV 8); die Farben stehen in
/// `PlayerChromePalette`. Der Knopf der Spulleiste gehört nicht hierher (R9-2).
public struct PlayerProgressBar: View {
    private let progress: Double
    private let height: CGFloat
    private let marks: [Range<Double>]
    private let markMinWidth: CGFloat

    /// `markMinWidth` ist die Mindestbreite einer Markierung (`PlayerChromeMetrics.segmentMarkMinWidth`); sie gilt nur mit `marks`.
    public init(progress: Double, height: CGFloat, marks: [Range<Double>] = [], markMinWidth: CGFloat? = nil) {
        self.progress = progress
        self.height = height
        self.marks = marks
        self.markMinWidth = markMinWidth ?? height
    }

    /// Fortschritt auf 0 bis 1 begrenzt; ungültige Werte (NaN, unendlich) zählen als 0.
    nonisolated static func clamped(_ progress: Double) -> Double {
        progress.isFinite ? min(max(progress, 0), 1) : 0
    }

    public var body: some View {
        Rectangle()
            .fill(PlayerChromePalette.track)
            .frame(height: height)
            .overlay {
                if !marks.isEmpty {
                    PlayerSegmentMarksShape(spans: marks, minWidth: markMinWidth)
                        .fill(PlayerChromePalette.segmentMark)
                }
            }
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(PlayerChromePalette.fill)
                    .scaleEffect(x: Self.clamped(progress), anchor: .leading)
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}
