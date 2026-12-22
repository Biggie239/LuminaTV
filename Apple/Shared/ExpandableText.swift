import SwiftUI
import IPTVDesignSystem

/// **Aufklappbarer Text** (B-898 R5b): die Beschreibung von Film und Serie (immer unter dem Kopf, auch beim
/// zweigeteilten iPad-Kopf) und der Text der Folgenzeile. Aus `SeriesEpisodeRow.plotBlock`
/// herausgezogen (B-628, Messlogik unverändert).
///
/// **„mehr" erscheint nur bei echtem Überlauf.** Zwei unsichtbare Fassungen des Textes — voll und auf
/// die Zeilengrenze geklemmt — werden am selben Platz gemessen; ist die volle höher, gibt es mehr zu
/// sehen (`ExpandableTextRule`). Sie liegen als `background` am Text und haben keinen Einfluss auf das
/// Layout. Die Regeln (Zeilengrenze, wann der Knopf steht) sind rein und getestet.
///
/// **VoiceOver:** Der Text ist ein Element, „mehr"/„weniger" ein eigener Knopf. Die unsichtbaren
/// Messfassungen sind für VoiceOver nicht vorhanden.
struct ExpandableText: View {
    let text: String
    /// Höchste Zeilenzahl im geschlossenen Zustand.
    let lineLimit: Int
    let isExpanded: Bool
    let font: Font
    /// Höchste Breite des Textes (Lesebreite); `nil` = ohne Grenze.
    var maxWidth: CGFloat?
    /// Bietet der Aufrufer „weniger" an? Ohne das verschwindet der Knopf nach dem Öffnen.
    var allowsCollapse = false
    /// Hinweise für VoiceOver; ohne Angabe keiner.
    var expandHint: LocalizedStringKey?
    var collapseHint: LocalizedStringKey?
    let onToggle: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    /// Höhe des vollen Textes gegen die Höhe der geklemmten Fassung — daran hängt, ob ein „mehr" überhaupt
    /// etwas verspricht (B-628).
    @State private var fullHeight: CGFloat = 0
    @State private var clampedHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text(text)
                .font(font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .lineLimit(ExpandableTextRule.visibleLineLimit(lineLimit: lineLimit, isExpanded: isExpanded))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .topLeading) { measuring }
            if showsToggle {
                toggle
            }
        }
        .frame(maxWidth: maxWidth ?? .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isTruncated: Bool {
        ExpandableTextRule.isTruncated(fullHeight: fullHeight, clampedHeight: clampedHeight)
    }

    private var showsToggle: Bool {
        ExpandableTextRule.showsToggle(
            isTruncated: isTruncated, isExpanded: isExpanded, allowsCollapse: allowsCollapse
        )
    }

    /// Die beiden unsichtbaren Fassungen: voll und auf `lineLimit` geklemmt, beide am Platz des Textes.
    private var measuring: some View {
        ZStack(alignment: .topLeading) {
            Text(text)
                .font(font)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
            Text(text)
                .font(font)
                .lineLimit(max(lineLimit, 1))
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { clampedHeight = $0 }
        }
        .hidden()
        .accessibilityHidden(true)
    }

    private var toggle: some View {
        let target = ControlMetrics.phone.minTarget
        return Button(isExpanded ? "weniger" : "mehr", action: onToggle)
            .font(font.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(DesignTokens.accent(for: colorScheme))
            // Ein kurzes Wort ist eine kleine Trefferfläche (B-628): Die Fläche wächst
            // nach links über die Textbreite hinaus, die Beschriftung bleibt an ihrem Platz.
            .frame(minWidth: target.width, minHeight: target.height, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityHint(hint)
    }

    private var hint: Text {
        guard let hint = isExpanded ? collapseHint : expandHint else { return Text(verbatim: "") }
        return Text(hint)
    }
}
