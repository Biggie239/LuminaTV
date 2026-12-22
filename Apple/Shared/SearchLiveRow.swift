import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

/// Zeile eines Live-Treffers (Logo, Name, Gruppe · Quellenname) in `SearchScreen` — bewusst
/// eigenständig statt `ChannelRow` wiederzuverwenden, die stattdessen Now/Next zeigt (Design-Doc-
/// Entscheidung 3: „Ohne Now/Next in Live-Treffern v1"). Ausgelagert aus `SearchScreen.swift`
/// (SwiftLint `file_length`, 400-Zeilen-Schwelle) — reiner Move, keine Logikänderung.
///
/// DES-0008: Behandlung wie die Senderliste (B-798) — die Zeile liegt auf dem Boden der Seite
/// (keine eigene `elevatedBackground`-Fläche; nur auf iPhone/iPad, tvOS bleibt), die Trennlinie beginnt in der Textspalte.
struct SearchLiveRow: View {
    let channel: CachedChannel
    let sourceName: String
    let metrics: SearchLayoutMetrics
    /// B-833: Favoriten-Stern neben dem Namen (Look wie `ChannelRow`) und im VoiceOver-Text.
    var isFavorite: Bool = false
    let onTap: () -> Void

    /// Messmarken (nur Debug): Logofeld und Textspalte für den Hosted-Test.
    static let logoMeasureID = "search-row-logo"
    static let textMeasureID = "search-row-text"

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.logoFieldClass) private var logoFieldClass

    /// Logofeld: Klasse vom Bildschirm aus seiner gemessenen Breite (`logoFieldClass`), Rolle Zeile; ab
    /// Bedienungshilfe-Größen 48 × 48 (benannte Ausnahme). Apple TV: Rolle Kompakt, feste TV-Klasse.
    private var logoSlot: ChannelLogoSlot {
        #if os(tvOS)
        return LogoFieldMetrics.slot(role: .compact, class: .tv)
        #else
        return LogoFieldMetrics.slot(
            role: dynamicTypeSize.isAccessibilitySize ? .rowAccessibility : .row, class: logoFieldClass
        )
        #endif
    }

    /// Abstand Logofeld zu Text und Beginn der Trennlinie — **eine Zahl** aus `ChannelRowMetrics` (R8a-2, Plan 6.2: 16,
    /// Apple TV 32; R8a-3).
    private var textGap: CGFloat {
        #if os(tvOS)
        ChannelRowMetrics(fieldClass: .tv).logoToText
        #else
        ChannelRowMetrics(fieldClass: logoFieldClass).logoToText
        #endif
    }

    /// Mindesthöhe der Zeile: iPhone und iPad aus `ChannelRowMetrics` (72/88), der Apple TV bleibt bei seinem Profil.
    private var minimumRowHeight: CGFloat {
        #if os(tvOS)
        metrics.liveRowMinimumHeight
        #else
        ChannelRowMetrics(fieldClass: logoFieldClass).minimumHeight
        #endif
    }

    var body: some View {
        Button(action: onTap) {
            rowLabel
        }
        .liveRowButtonStyle()
        #if os(tvOS)
        // R8a-3: Rand 80 ab Fensterkante gilt für den Knopf (Ring und Fokusrahmen), der Spalt zum Inhalt sitzt im Label.
        .padding(.horizontal, metrics.horizontalInset)
        .padding(.vertical, Spacing.s4)
        #endif
        .accessibilityLabel(accessibilityText)
    }

    private var rowLabel: some View {
        HStack(spacing: textGap) {
            logo
                .designMeasured(Self.logoMeasureID)
            VStack(alignment: .leading, spacing: Self.lineGap) {
                HStack(spacing: Self.nameStarGap) {
                    Text(channel.name)
                        .font(.headline)
                        .lineLimit(2)
                    if isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .designMeasured(Self.textMeasureID)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: minimumRowHeight, alignment: .leading)
        #if os(tvOS)
        // Apple TV: eigene erhöhte Fläche je Zeile mit dem Radius des Rings; 24 Innenabstand sind der Spalt zum Ring.
        .padding(.horizontal, Spacing.s24)
        .background(
            RoundedRectangle(cornerRadius: Radius.tv.card, style: .continuous)
                .fill(DesignTokens.elevatedBackground(for: colorScheme))
        )
        .contentShape(RoundedRectangle(cornerRadius: Radius.tv.card, style: .continuous))
        #else
        .padding(.horizontal, metrics.horizontalInset)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            DesignTokens.separator(for: colorScheme)
                .frame(height: Spacing.hairline)
                .padding(.leading, metrics.horizontalInset + logoSlot.width + textGap)
        }
        #endif
    }

    /// Abstände im Textblock auf der Skala (R12 F3a/F3b): iPhone/iPad 2 zu 4 und 6 zu 8, Apple TV nach der
    /// Regel „nie unter 8“ 2 zu 8 und 6 zu 8.
    #if os(tvOS)
    private static let lineGap = Spacing.s8
    private static let nameStarGap = Spacing.s8
    #else
    private static let lineGap = Spacing.s4
    private static let nameStarGap = Spacing.s8
    #endif

    private var subtitle: String {
        [channel.groupTitle, sourceName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var accessibilityText: Text {
        let parts = [channel.name, subtitle, isFavorite ? String(localized: "Favorit") : ""]
            .filter { !$0.isEmpty }
        return Text(verbatim: parts.joined(separator: ", "))
    }

    /// B-913: Kachel, Ladeweg, Kachelton und Initialen kommen aus `ChannelLogoView` (B-900).
    private var logo: some View {
        ChannelLogoView(urlString: channel.logoURL, name: channel.name, slot: logoSlot, epgIcon: channel.epgIconKey)
            .keyed()
    }
}

private extension View {
    /// Kanal-Zeilen-Stil: tvOS zeichnet den Fokus als Ring um die Zeile (R8a-3, statt des System-Fokusscheins von
    /// `.borderless`), iOS `.plain`.
    @ViewBuilder
    func liveRowButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.iptvTvFocus(cornerRadius: Radius.tv.card))
        #else
        buttonStyle(.plain)
        #endif
    }
}
