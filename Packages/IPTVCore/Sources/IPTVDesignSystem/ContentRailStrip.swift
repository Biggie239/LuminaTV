import SwiftUI

/// Reihentitel der Leinwand-Sprache (B-898 R2, Plan 5.3): Rolle „Reihentitel“ (Title 3, fett;
/// Apple TV 38), an der Randlinie, dazu optional ein Untertitel (Rolle Meta, sekundär) für die
/// Quell-Kategorie. Reiner Text, für VoiceOver eine Überschrift: Die Reihenübersicht öffnet die
/// „Alle anzeigen“-Kachel am Reihenende (B-965, `RailSeeAllTile`).
public struct RailTitle: View {
    public let label: String
    public let subtitle: String?

    @Environment(\.colorScheme) private var colorScheme

    public init(label: String, subtitle: String? = nil) {
        self.label = label
        self.subtitle = subtitle
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text(label)
                .font(TextRole.rowTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            if let subtitle {
                Text(subtitle)
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Kartenart einer Reihe (Plan 4.3): Plakat 2:3 oder Querkarte 16:9.
public enum RailCardKind: Sendable {
    case poster
    case landscape
}

/// Reihe mit **n ganzen Karten und einer halben** (B-898 R2, Plan 4.3): Die halbe Karte ist der
/// Scroll-Hinweis. Breiten kommen ungerundet aus `GridMetrics` und werden hier **einmal je Reihe**
/// gerechnet, nicht je Zelle; gerundet zeichnet erst das System auf das Pixelraster. Die Reihe
/// rastet an der linken Randlinie ein (`viewAligned` mit Inhaltsrand = Rand), am Anfang und am
/// Ende steht die äußerste Karte genau am Rand. Der Aufrufer legt **keinen** eigenen Rand um die
/// Reihe: Die Reihe läuft über die volle Fensterbreite und trägt Rand und Titel selbst.
///
/// Generisch: Aufrufer mit echten Daten tragen ihre eigene Identität
/// neben dem Anzeige-Wert (z. B. `HomeScreen`s Karte mit Kanal) — die Auswahl liefert den ganzen
/// Eintrag zurück, kein Rück-Lookup über generierte Anzeige-IDs.
public struct ContentRailStrip<Entry: Identifiable, Menu: View>: View {
    public let label: String
    /// Zweite Zeile unter dem Reihentitel (B-965: Quell-Kategorie der Entdecken-Reihen).
    public let subtitle: String?
    public let entries: [Entry]
    public let kind: RailCardKind
    /// Raster der Fensterbreite — vom Aufrufer **einmal je Fensterbreite** gerechnet.
    public let grid: GridMetrics
    /// Abstand zur vorherigen Sektion; Vorgabe ist „Reihe zu nächstem Reihentitel“ (Plan 4.4).
    public let topSpacing: CGFloat
    /// Live-Badge-Kontext (Mock-Rail „live") — nur dort zeigt eine Live-Karte ihre Marke.
    public let showsLiveBadge: Bool
    /// Textloser Poster-Look für den Start-Tab (B-445) — unterdrückt den Overlay-Titel im
    /// Plakat-Zweig (Karten ohne echtes Poster behalten ihn trotzdem, siehe `ContentPosterCard`).
    public let hidesCardTitle: Bool
    /// Zeigt unter jedem Plakat Titel und Meta in reservierter Höhe. Nur für Plakat-Reihen;
    /// die Querkarte trägt ihren Text immer.
    public let showsCardText: Bool
    /// Reserviert unter Plakaten eine Unterzeile für `caption` (Weiterschauen: „Noch 31 Min“).
    public let showsCaption: Bool
    /// B-602: Entscheidet je Eintrag, ob die Karte die „NEU"-Marke trägt. Als Closure, weil die
    /// Antwort vom EINZELNEN Eintrag abhängt. Default „nie" hält alle Bestands-Aufrufer unverändert.
    public let showsNewBadge: (Entry) -> Bool
    /// B-833: Favoriten-Marke je Eintrag — Closure aus demselben Grund wie `showsNewBadge`.
    public let showsFavoriteBadge: (Entry) -> Bool
    /// B-783: Wertungs-Marke je Eintrag.
    public let ratingText: (Entry) -> String?
    /// B-780 PR 3: Rangziffer je Eintrag.
    public let rankText: (Entry) -> String?
    public let item: (Entry) -> CatalogItem
    public var onSelect: (Entry) -> Void
    /// Optionales Per-Karten-Kontextmenü (B-436): Default `EmptyView` = kein Menü — ein leeres
    /// `.contextMenu` präsentiert SwiftUI nicht.
    @ViewBuilder public var menu: (Entry) -> Menu
    /// Öffnet die Reihenübersicht (B-442/B-443) über die „Alle anzeigen“-Kachel am Reihenende
    /// (B-965): `nil` = keine Kachel.
    public let onSeeAll: (() -> Void)?
    /// Optionale Unterzeile je Karte (Restzeit). Default liefert `nil`.
    public var caption: (Entry) -> String?
    /// Ein Plakat hat nichts geliefert (B-753, `ContentPosterCard.onPosterUnavailable`). Nur für Plakat-Reihen.
    public let onPosterUnavailable: ((Entry, String, PosterFailureKind) -> Void)?
    /// Kennung für die Messtests (nur Debug): Die Karten melden ihren Rahmen als `<Kennung>.card.<n>`.
    public let measureID: String?

    public init(
        label: String,
        subtitle: String? = nil,
        entries: [Entry],
        kind: RailCardKind = .poster,
        grid: GridMetrics,
        topSpacing: CGFloat? = nil,
        showsLiveBadge: Bool = false,
        hidesCardTitle: Bool = false,
        showsCardText: Bool = false,
        showsCaption: Bool = false,
        showsNewBadge: @escaping (Entry) -> Bool = { _ in false },
        showsFavoriteBadge: @escaping (Entry) -> Bool = { _ in false },
        ratingText: @escaping (Entry) -> String? = { _ in nil },
        rankText: @escaping (Entry) -> String? = { _ in nil },
        item: @escaping (Entry) -> CatalogItem,
        onSelect: @escaping (Entry) -> Void = { _ in },
        onPosterUnavailable: ((Entry, String, PosterFailureKind) -> Void)? = nil,
        onSeeAll: (() -> Void)? = nil,
        caption: @escaping (Entry) -> String? = { _ in nil },
        measureID: String? = nil,
        @ViewBuilder menu: @escaping (Entry) -> Menu
    ) {
        self.label = label
        self.subtitle = subtitle
        self.entries = entries
        self.kind = kind
        self.grid = grid
        self.topSpacing = topSpacing ?? grid.rowToNextRowTitle
        self.showsLiveBadge = showsLiveBadge
        self.hidesCardTitle = hidesCardTitle
        self.showsCardText = showsCardText
        self.showsCaption = showsCaption
        self.showsNewBadge = showsNewBadge
        self.showsFavoriteBadge = showsFavoriteBadge
        self.ratingText = ratingText
        self.rankText = rankText
        self.item = item
        self.onSelect = onSelect
        self.onPosterUnavailable = onPosterUnavailable
        self.onSeeAll = onSeeAll
        self.caption = caption
        self.measureID = measureID
        self.menu = menu
    }

    /// Größe einer Karte dieser Reihe, ungerundet (Plan 4.3).
    public var cardSize: CGSize {
        switch kind {
        case .poster: grid.posterRailCardSize
        case .landscape: grid.landscapeRailCardSize
        }
    }

    public var body: some View {
        let size = cardSize
        VStack(alignment: .leading, spacing: grid.rowTitleToCards) {
            RailTitle(label: label, subtitle: subtitle)
                .padding(.horizontal, grid.margin)

            ScrollView(.horizontal, showsIndicators: false) {
                railCardStack {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        card(for: entry, size: size)
                            .contextMenu { menu(entry) }
                            .modifier(OptionalMeasure(id: measureID.map { "\($0).card.\(index)" }))
                    }
                    if let onSeeAll {
                        RailSeeAllTile(title: label, subtitle: subtitle, size: size, onSelect: onSeeAll)
                            .modifier(OptionalMeasure(id: measureID.map { "\($0).seeAll" }))
                    }
                }
                #if !os(tvOS)
                .scrollTargetLayout()
                #endif
            }
            // Rand links und rechts als Inhaltsrand: Die erste Karte steht auf der Randlinie, das
            // Einrasten (`viewAligned`) richtet jede Karte an derselben Linie aus, und am Ende
            // der Reihe steht die letzte Karte wieder genau am Rand.
            .contentMargins(.horizontal, grid.margin, for: .scrollContent)
            #if !os(tvOS)
            .scrollTargetBehavior(.viewAligned)
            #endif
            .modifier(OptionalMeasure(id: measureID.map { "\($0).scroll" }))
        }
        .padding(.top, topSpacing)
    }

    /// B-472 Phase 2: iOS baut die Karten lazy (große, scrollende Kataloge) — Karten inkl.
    /// Poster-Bild entstehen erst beim horizontalen Sichtbarwerden. tvOS behält den eager `HStack`:
    /// die Reihen sind dort bounded (≤ Deckel), der Lazy-Gewinn gering, und `LazyHStack` kann auf
    /// tvOS Fokus-Nebenwirkungen haben (Off-Screen-Karten existieren noch nicht, der Fokus
    /// erreicht sie erst nach dem Scrollen).
    @ViewBuilder
    private func railCardStack<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        #if os(tvOS)
        HStack(alignment: .top, spacing: grid.columnGap) { content() }
            .padding(.vertical, Spacing.s4)
        #else
        LazyHStack(alignment: .top, spacing: grid.columnGap) { content() }
        #endif
    }

    @ViewBuilder
    private func card(for entry: Entry, size: CGSize) -> some View {
        let catalogItem = item(entry)
        switch kind {
        case .landscape:
            ContentLandscapeCard(
                item: catalogItem, width: size.width, height: size.height, caption: caption(entry)
            ) {
                onSelect(entry)
            }
        case .poster:
            ContentPosterCard(
                item: catalogItem,
                width: size.width,
                height: size.height,
                showMeta: showsCardText,
                isLive: catalogItem.kind == .live && showsLiveBadge,
                showsNewBadge: showsNewBadge(entry),
                isFavorite: showsFavoriteBadge(entry),
                showsTitleOverlay: !hidesCardTitle,
                ratingText: ratingText(entry),
                rankText: rankText(entry),
                caption: caption(entry),
                reservesCaptionLine: showsCaption,
                onSelect: {
                    onSelect(entry)
                },
                onPosterUnavailable: onPosterUnavailable.map { report in { report(entry, $0, $1) } }
            )
        }
    }
}

/// Meldet den Rahmen nur, wenn eine Kennung gesetzt ist (Debug-Messtests).
private struct OptionalMeasure: ViewModifier {
    let id: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let id {
            content.designMeasured(id)
        } else {
            content
        }
    }
}

public extension ContentRailStrip where Menu == EmptyView {
    /// Bequemer Konstruktor für Aufrufer ohne Kontextmenü (B-436) — Swift kann `Menu` aus einem
    /// reinen Default-Argument nicht ableiten, deshalb wie bei SwiftUI ein eigener,
    /// `Menu == EmptyView`-beschränkter Init.
    init(
        label: String,
        subtitle: String? = nil,
        entries: [Entry],
        kind: RailCardKind = .poster,
        grid: GridMetrics,
        topSpacing: CGFloat? = nil,
        showsLiveBadge: Bool = false,
        hidesCardTitle: Bool = false,
        showsCardText: Bool = false,
        showsCaption: Bool = false,
        showsNewBadge: @escaping (Entry) -> Bool = { _ in false },
        showsFavoriteBadge: @escaping (Entry) -> Bool = { _ in false },
        ratingText: @escaping (Entry) -> String? = { _ in nil },
        rankText: @escaping (Entry) -> String? = { _ in nil },
        item: @escaping (Entry) -> CatalogItem,
        onSelect: @escaping (Entry) -> Void = { _ in },
        onPosterUnavailable: ((Entry, String, PosterFailureKind) -> Void)? = nil,
        onSeeAll: (() -> Void)? = nil,
        caption: @escaping (Entry) -> String? = { _ in nil },
        measureID: String? = nil
    ) {
        self.init(
            label: label,
            subtitle: subtitle,
            entries: entries,
            kind: kind,
            grid: grid,
            topSpacing: topSpacing,
            showsLiveBadge: showsLiveBadge,
            hidesCardTitle: hidesCardTitle,
            showsCardText: showsCardText,
            showsCaption: showsCaption,
            showsNewBadge: showsNewBadge,
            showsFavoriteBadge: showsFavoriteBadge,
            ratingText: ratingText,
            rankText: rankText,
            item: item,
            onSelect: onSelect,
            onPosterUnavailable: onPosterUnavailable,
            onSeeAll: onSeeAll,
            caption: caption,
            measureID: measureID,
            menu: { _ in EmptyView() }
        )
    }
}
