import SwiftUI
import IPTVEPG
import IPTVDesignSystem

// MARK: - Zeitleiste

/// Zeitleiste über dem Raster: Uhrzeiten **mittig über den Strichen** (B-486), Mitternacht mit
/// Tagesangabe. Für VoiceOver ausgeblendet — die Zeiten stehen in jeder Zelle.
struct EPGTimeHeader: View, Equatable {
    let window: Range<Date>
    let metrics: EPGGridMetrics

    @Environment(\.colorScheme) private var colorScheme

    /// Länge der kurzen Striche. Benannte Rasterausnahme (Plan 7.1: Strichlängen der Zeitleiste).
    static let tickLength: CGFloat = 4 // raster-ausnahme: Strichlänge der Zeitleiste

    nonisolated static func == (lhs: EPGTimeHeader, rhs: EPGTimeHeader) -> Bool {
        lhs.window == rhs.window && lhs.metrics == rhs.metrics
    }

    var body: some View {
        let ticks = EPGGridLayout.tickDates(in: window, step: metrics.tickStep)
        let midnights = Set(EPGGridLayout.midnightMarkers(in: window))
        ZStack(alignment: .topLeading) {
            ForEach(ticks, id: \.self) { tick in
                let x = metrics.x(for: tick, in: window)
                let isMidnight = midnights.contains(tick)
                // Schriftrolle Klein mit Tabellenziffern; die Mitternachtsmarke steht in Text primär, fett (Annahme A3),
                // nicht mehr in Amber.
                Text(verbatim: isMidnight
                     ? EPGGridText.shortDay(tick)
                     : tick.formatted(date: .omitted, time: .shortened))
                    .font(TextRole.small.font)
                    .fontWeight(isMidnight ? .bold : .regular)
                    .monospacedDigit()
                    .foregroundStyle(isMidnight
                                     ? DesignTokens.primaryText(for: colorScheme)
                                     : DesignTokens.secondaryText(for: colorScheme))
                    .lineLimit(1)
                    .fixedSize()
                    .designMeasured("epg-tick-\(Int(tick.timeIntervalSince1970))")
                    .position(x: x, y: (metrics.headerHeight - Self.tickLength) / 2)
                Rectangle()
                    .fill(DesignTokens.separator(for: colorScheme))
                    .frame(width: Spacing.hairline, height: isMidnight ? metrics.headerHeight : Self.tickLength)
                    .position(
                        x: x,
                        y: metrics.headerHeight - (isMidnight ? metrics.headerHeight / 2 : Self.tickLength / 2)
                    )
            }
        }
        .frame(width: metrics.contentWidth(of: window), height: metrics.headerHeight, alignment: .topLeading)
        .background(DesignTokens.background(for: colorScheme))
        .overlay(alignment: .bottom) {
            Rectangle().fill(DesignTokens.separator(for: colorScheme)).frame(height: Spacing.hairline)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Jetzt-Linie

/// Rote Linie mit Punkt am Kopf (`statusRed(for:)` je Modus, Plan 7.1; Design.md „EPG-Now-Linie“). **Ein eigenes
/// Blatt mit eigenem Minutentakt** — kein Takt um das Raster (B-410). Liegt die Linie unter der
/// Senderspalte, blendet `visualEffect` sie aus, ohne Zustand und ohne Neuaufbau.
struct EPGNowLine: View {
    let window: Range<Date>
    let metrics: EPGGridMetrics

    @Environment(\.colorScheme) private var colorScheme

    /// Breite der Linie. Benannte Rasterausnahme (Plan 7.1: Breite der Jetzt-Linie 2).
    static let lineWidth: CGFloat = 2 // raster-ausnahme: Breite der Jetzt-Linie

    var body: some View {
        TimelineView(.everyMinute) { context in
            if window.contains(context.date) {
                let x = metrics.x(for: context.date, in: window)
                let column = metrics.columnWidth
                let dot = metrics.programme.nowDotSize
                let red = DesignTokens.statusRed(for: colorScheme)
                ZStack(alignment: .top) {
                    Rectangle()
                        .fill(red)
                        .frame(width: Self.lineWidth)
                    Circle()
                        .fill(red)
                        .frame(width: dot, height: dot)
                        .offset(y: -dot / 2)
                }
                .frame(width: dot)
                .frame(maxHeight: .infinity)
                // Lage über das Layout (nicht `.offset`): `visualEffect` misst den Layoutrahmen.
                .padding(.leading, max(0, x - dot / 2))
                .frame(maxWidth: .infinity, alignment: .leading)
                .visualEffect { content, proxy in
                    let minX = proxy.frame(in: .scrollView(axis: .horizontal)).minX + max(0, x - dot / 2)
                    return content.opacity(minX + dot / 2 < column ? 0 : 1)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
