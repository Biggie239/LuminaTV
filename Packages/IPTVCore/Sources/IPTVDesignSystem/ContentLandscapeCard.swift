import SwiftUI

/// Das Bild einer Querkarte (16:9) ohne Text und ohne Taste: Szenenbild füllt, sonst das Plakat
/// eingepasst in der Mitte auf der flachen Fläche 2 (Regel: `LandscapeCardImagePlan`) — **ohne Unschärfe**, weil Zellen keine
/// Live-Unschärfe tragen (Plan 9; die unscharfe Fassung gibt es nur einmal je Screen im Kopf).
/// Fortschritt als 4-pt-Balken (Apple TV 8 pt) in Amber am unteren Bildrand.
///
/// Öffentlich, weil die Apple-TV-Weiterschauen-Karte (`TVContinueWatchingCard`) ihren eigenen
/// Knopf mit Fokusring um dieses Bild legt.
public struct LandscapeCardArtwork: View {
    public let item: CatalogItem
    public let width: CGFloat
    public let height: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    /// Endgültig gescheiterte Adressen dieser Karte — der nächste Kandidat rückt nach.
    @State private var failed: Set<String> = []

    public init(item: CatalogItem, width: CGFloat, height: CGFloat) {
        self.item = item
        self.width = width
        self.height = height
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            image
            if let progress = item.watchProgress {
                CardProgressBar(progress: progress)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: CardMetrics.radius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: CardMetrics.radius, style: .continuous))
    }

    /// Bildkandidaten aus `LandscapeCardImagePlan` (dieselbe Regel wie beim Vorwärmen): Szenenbild
    /// füllt, Plakat steht eingepasst auf Fläche 2, zuletzt die Titelfläche. Ein endgültig toter
    /// Kandidat (`onUnavailable` mit `.definitive`) rückt zum nächsten weiter. Ein vorübergehender
    /// Fehler (offline, Frist) sperrt die Adresse nicht; sie bleibt über den normalen
    /// Wiederholungsweg des Bildladers erreichbar.
    @ViewBuilder
    private var image: some View {
        if let candidate = LandscapeCardImagePlan.first(for: item, isUnavailable: { failed.contains($0) }),
           let url = candidate.url {
            let target = candidate.targetSize(cardWidth: width, cardHeight: height)
            switch candidate.mode {
            case .fill:
                CachedPosterImage(
                    url: url, targetSize: target,
                    onUnavailable: { kind in
                        if LandscapeCardImagePlan.excludes(after: kind) { failed.insert(candidate.urlString) }
                    },
                    fillsTarget: true,
                    content: {
                        $0.resizable().scaledToFill()
                            .frame(width: width, height: height)
                            .clipped()
                    },
                    placeholder: { flatSurface }
                )
                .id(url)
            case .fit:
                // Plakat scharf und eingepasst auf flacher Fläche, nie beschnitten.
                CachedPosterImage(
                    url: url, targetSize: target,
                    onUnavailable: { kind in
                        if LandscapeCardImagePlan.excludes(after: kind) { failed.insert(candidate.urlString) }
                    },
                    content: {
                        $0.resizable().scaledToFit()
                            .frame(width: width, height: height)
                    },
                    placeholder: { flatSurface }
                )
                .id(url)
                .frame(width: width, height: height)
                .background(DesignTokens.surface2(for: colorScheme))
            }
        } else {
            flatSurface
        }
    }

    private var flatSurface: some View {
        DesignTokens.surface2(for: colorScheme)
            .frame(width: width, height: height)
            .overlay(alignment: .bottomLeading) {
                Text(item.title)
                    .font(TextRole.description.font.weight(.semibold))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(2)
                    .padding(Spacing.s12)
            }
    }
}

/// Querkarte (16:9) mit Fortschritt und Restzeit (B-898 R2, Plan 4.3/6.1): Weiterschauen, Folgen,
/// Szenenbilder. Unter dem Bild steht der Titel einzeilig und die Restzeit (oder Meta) einzeilig in
/// reservierter Höhe — alle Karten einer Reihe stehen auf einer Linie.
public struct ContentLandscapeCard: View {
    public let item: CatalogItem
    public let width: CGFloat
    public let height: CGFloat
    /// Restzeit, z. B. „Noch 31 Min“ — fertig formatiert vom Aufrufer. Ohne Wert steht die
    /// Meta-Zeile (Genre · Jahr) an ihrer Stelle.
    public var caption: String?
    public var onSelect: () -> Void

    public init(
        item: CatalogItem,
        width: CGFloat,
        height: CGFloat,
        caption: String? = nil,
        onSelect: @escaping () -> Void = {}
    ) {
        self.item = item
        self.width = width
        self.height = height
        self.caption = caption
        self.onSelect = onSelect
    }

    public var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: CardMetrics.cardToText) {
            Button(action: onSelect) { artwork }
                .buttonStyle(.iptvTvFocus(cornerRadius: CardMetrics.radius))
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue(accessibilityValue)
            textBlock.accessibilityHidden(true)
        }
        .frame(width: width, alignment: .leading)
        #else
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: CardMetrics.cardToText) {
                artwork
                textBlock
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        #endif
    }

    private var artwork: some View {
        LandscapeCardArtwork(item: item, width: width, height: height)
    }

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: CardMetrics.textLines) {
            PosterCardText(text: item.title, style: .title, width: width)
            PosterCardText(text: caption ?? PosterMetaLine.text(parts: [item.genre, item.year]), style: .meta, width: width)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// Ein Element je Karte: Titel, Meta und Restzeit im Label, der Fortschritt als Wert
    /// (`CardAccessibility`); der Balken ist stumm.
    private var accessibilityLabel: Text {
        Text(verbatim: CardAccessibility.label(parts: [
            item.title, PosterMetaLine.text(parts: [item.genre, item.year]), caption
        ]))
    }

    private var accessibilityValue: Text {
        Text(verbatim: CardAccessibility.progressValue(item.watchProgress) ?? "")
    }
}
