import SwiftUI
import IPTVModels
import IPTVEPG
import IPTVDesignSystem
import IPTVPresentation

// B-898 R8a-2 — Textblock und Balken der Senderzeile, abgetrennt von `ChannelRow.swift` (SwiftLint `file_length`).
// Rein organisatorisch; Begründung und Maße stehen an den Typen.

/// **Der Textblock einer Senderzeile** (B-898 R8a-2, Plan 6.2): Sendername (Meta), Hauptzeile (Zeilentitel,
/// 17 halbfett; Annahme A4), flacher Balken aus zwei Formen, „Danach 21:15 · Titel“ (Klein; N8) und der rote Punkt (N2).
///
/// **Feste Höhe (N7):** Die Höhe folgt allein dem Layoutmodus der Liste (`ChannelRowLayoutMode`), nie den Daten der
/// Zeile. Im Modus `programmeBlock` hat der Block immer die Höhe des vollen Programmblocks — auch ohne Programm und
/// ohne „Danach“. Ohne Programm steht der Sendername in der Hauptzeile, linksbündig und senkrecht mittig im Block. Die
/// Zeilenhöhen sind Nennwerte aus `ChannelRowMetrics`, skaliert mit Dynamic Type; ab Bedienungshilfe-Größen ist die
/// Hauptzeile zweizeilig und die Rechnung hält zwei Zeilen vor. Der kompakte Block („Programm aus“, Quelle nachweislich
/// ohne Programmdaten, Film und Serie) reserviert nur die Hauptzeile; der Aufrufer reicht dort kein Programm herein
/// (`ChannelRow`), die Höhe hat also **keinen** Rückfall auf eine natürliche Höhe.
///
/// Der Block ist ein reiner Wert-Baustein ohne eigenen Zustand und ohne `GeometryReader`; der Balken trägt kein
/// eigenes Zugänglichkeitselement, der Punkt ist für VoiceOver versteckt und nie alleiniger Träger von „läuft“.
struct ChannelRowText: View {
    let layout: LiveProgrammePresentation
    /// Fortschritt der laufenden Sendung, `nil` ohne laufende Sendung.
    let progress: Double?
    let isFavorite: Bool
    let isRadio: Bool
    let mode: ChannelRowLayoutMode
    /// Roter Punkt (N2): nur an Live-Sendern. Film und Serie tragen ihn nicht.
    let showsLiveDot: Bool

    private var reservesProgrammeBlock: Bool { mode == .programmeBlock }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.logoFieldClass) private var logoFieldClass
    /// Skalierung der Nennhöhen mit Dynamic Type (Muster `PosterCardText`), je Schriftrolle.
    // raster-ausnahme: Skalierungsfaktor 1 (Dynamic-Type-Verhältnis), keine Maßkonstante
    @ScaledMetric(relativeTo: .footnote) private var nameScale: CGFloat = 1
    // raster-ausnahme: Skalierungsfaktor 1 (Dynamic-Type-Verhältnis), keine Maßkonstante
    @ScaledMetric(relativeTo: .headline) private var mainScale: CGFloat = 1
    // raster-ausnahme: Skalierungsfaktor 1 (Dynamic-Type-Verhältnis), keine Maßkonstante
    @ScaledMetric(relativeTo: .caption) private var nextScale: CGFloat = 1

    private var metrics: ChannelRowMetrics { ChannelRowMetrics(fieldClass: logoFieldClass) }
    private var mainLines: Int { ChannelRowMetrics.mainLineCount(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize) }
    private var nameLine: CGFloat { metrics.nameLineHeight * nameScale }
    private var mainLine: CGFloat { metrics.mainLineHeight * mainScale }
    private var nextLine: CGFloat { metrics.nextLineHeight * nextScale }

    /// Die feste Höhe des Blocks, allein aus dem Modus. Es gibt keinen Fall mit natürlicher Höhe: Im kompakten Modus
    /// kommt nie Programm herein, im Programmblock reicht die Höhe für jeden Inhalt.
    private var fixedHeight: CGFloat {
        switch mode {
        case .programmeBlock:
            metrics.programmeBlockHeight(nameLine: nameLine, mainLine: mainLine, mainLines: mainLines, nextLine: nextLine)
        case .compact:
            metrics.compactBlockHeight(mainLine: mainLine, mainLines: mainLines)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if layout.showsChannelNameAboveMain {
                nameRow
                    .frame(height: reservesProgrammeBlock ? nameLine : nil, alignment: .leading)
                mainLineRow
                    .padding(.top, metrics.nameToMain)
                if let progress {
                    ChannelRowProgressBar(progress: progress, height: metrics.barHeight)
                        .padding(.top, metrics.mainToBar)
                }
            } else {
                mainLineRow
            }
            nextRow
        }
        .frame(height: fixedHeight, alignment: layout.showsChannelNameAboveMain ? .topLeading : .leading)
    }

    /// Roter Punkt (N2): rein schmückend, für VoiceOver versteckt. „Läuft“ trägt der Balken samt Text. Nur an
    /// Live-Sendern; sonst gar keine Ansicht (kein Leerraum an seiner Stelle).
    @ViewBuilder
    private var liveDot: some View {
        if showsLiveDot {
            Circle()
                .fill(DesignTokens.statusRed(for: colorScheme))
                .frame(width: metrics.liveDotSize, height: metrics.liveDotSize)
                .accessibilityHidden(true)
                .designMeasured(ChannelRowLogoMetrics.liveDotMeasureID)
                .padding(.trailing, metrics.liveDotToName - Spacing.s4)
        }
    }

    /// Kleine Zeile über der Hauptzeile — nur mit laufender Sendung; Punkt, Abzeichen und Stern sitzen hier.
    private var nameRow: some View {
        HStack(spacing: Spacing.s4) {
            liveDot
            Text(layout.channelName)
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .lineLimit(1)
            if isRadio {
                RadioBadge()
            }
            if isFavorite {
                Image(systemName: "star.fill")
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .accessibilityHidden(true)
            }
        }
    }

    /// Hauptzeile: laufende Sendung ODER der Sendername (mit Punkt, Abzeichen und Stern). Feste Zeilenzahl, damit
    /// ein kurzer und ein langer Titel gleich hoch stehen.
    private var mainLineRow: some View {
        HStack(spacing: Spacing.s4) {
            if !layout.showsChannelNameAboveMain {
                liveDot
            }
            Text(layout.mainLine)
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .lineLimit(mainLines)
            if isRadio && !layout.showsChannelNameAboveMain {
                RadioBadge()
            }
            if isFavorite && !layout.showsChannelNameAboveMain {
                Image(systemName: "star.fill")
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .accessibilityHidden(true)
            }
        }
        .frame(height: reservesProgrammeBlock || !layout.showsChannelNameAboveMain ? mainLine * CGFloat(mainLines) : nil, alignment: .leading)
    }

    /// „Danach 21:15 · Titel“ (N8). Der Platz bleibt auch ohne nächste Sendung stehen (feste Höhe), die Zeile dann leer.
    @ViewBuilder
    private var nextRow: some View {
        if let nextTitle = layout.nextTitle {
            nextText(title: nextTitle)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .lineLimit(1)
                .padding(.top, layout.showsChannelNameAboveMain ? metrics.barToNext : Spacing.s4)
                .frame(height: layout.showsChannelNameAboveMain && reservesProgrammeBlock ? nextLine + metrics.barToNext : nil, alignment: .bottomLeading)
        } else if layout.showsChannelNameAboveMain && reservesProgrammeBlock {
            Color.clear.frame(height: nextLine + metrics.barToNext)
        }
    }

    /// Überzeile „DANACH“ (Rolle Klein: halbfett, Versalien, gesperrt), dann Uhrzeit und Titel in normaler Stärke.
    private func nextText(title: String) -> Text {
        var head = AttributedString(String(localized: "Danach").uppercased())
        head.font = TextRole.small.font
        head.tracking = TextRole.smallTracking
        let time = layout.nextStart.map { $0.formatted(date: .omitted, time: .shortened) }
        var tail = AttributedString(" " + [time, title].compactMap { $0 }.joined(separator: " · "))
        tail.font = TextRole.small.font.weight(.regular).monospacedDigit()
        return Text(head + tail)
    }
}

/// **Die Ansage einer Senderzeile — eine Quelle für iPhone, iPad und Apple TV** (R8a-3, Plan 6.3): „Sender, Radio, läuft:
/// Titel, bis HH:mm, Favorit, gesperrt, Danach um HH:mm: Titel“. Kein Prozentwert: Er müsste ticken, ein zweiter Takt je
/// Zeile ist verboten (B-410/B-732). Ob „Danach“ erscheint, entscheidet allein `layout.nextTitle` — dieselbe Quelle wie
/// die sichtbare Zeile. N8: Der Beginn kommt wie der Titel aus `LiveProgrammePresentation`.
enum ChannelRowAnnouncement {
    static func parts(layout: LiveProgrammePresentation, isRadio: Bool, isFavorite: Bool, isLocked: Bool) -> [String] {
        var parts = [layout.channelName]
        // B-893 Teil 3: direkt nach dem Sendernamen — das sichtbare Abzeichen ist für VoiceOver versteckt.
        if isRadio {
            parts.append(String(localized: "Radio"))
        }
        if let nowTitle = layout.nowTitle, let nowStop = layout.nowStop {
            parts.append(String(localized: "läuft: \(String(nowTitle))"))
            parts.append(String(localized: "bis \(String(nowStop.formatted(date: .omitted, time: .shortened)))"))
        }
        if isFavorite {
            parts.append(String(localized: "Favorit"))
        }
        if isLocked {
            parts.append(String(localized: "gesperrt"))
        }
        if let nextTitle = layout.nextTitle {
            if let nextStart = layout.nextStart {
                let time = nextStart.formatted(date: .omitted, time: .shortened)
                parts.append(String(localized: "Danach um \(String(time)): \(String(nextTitle))"))
            } else {
                parts.append(String(localized: "Gleich: \(String(nextTitle))"))
            }
        }
        return parts
    }
}

/// Flacher Fortschrittsbalken der Senderzeile aus zwei Formen (Plan 6.2, Muster `CardProgressBar`): dunkle Spur
/// (Annahme A2), Amber-Füllung über `scaleEffect`. Kein `GeometryReader`, kein System-`ProgressView`, **kein eigenes
/// Zugänglichkeitselement** — „bis HH:mm“ in der Ansage trägt die Information, ein Prozentwert wäre ein zweiter Takt.
struct ChannelRowProgressBar: View {
    let progress: Double
    let height: CGFloat

    var body: some View {
        let value = progress.isFinite ? min(max(progress, 0), 1) : 0
        Rectangle()
            .fill(DesignTokens.surface2(for: .dark))
            .frame(height: height)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(DesignTokens.actionFill)
                    .scaleEffect(x: value, anchor: .leading)
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}
