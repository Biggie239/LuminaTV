import SwiftUI
import IPTVDesignSystem

/// tvOS-Header der 7-spaltigen Poster-Grids (B-533 ②, Task 3, Spec 7c/8f): kleine
/// Kontext-Zeile „‹ Filme"/„‹ Serien" (26) über dem großen Kategorie-Namen (48/800), darunter
/// „<Zähler> Titel · <Sortierung>" (26) — rechts der Sortier-Knopf. Dieser Typ layoutet ihn nur;
/// Aussehen und Fokus bringt der übergebene Knopf selbst mit (`TVSortCircleButton`, B-578). Die
/// A–Z-Sprungleiste (Task 4) hängt sich NEBEN dieses Layout, nicht in diese Datei.
///
/// `countText` bleibt `nil`, wenn der Aufrufer keinen Gesamtzähler kennt (Home-Entdecken-Rail,
/// `DiscoverGroupTarget` trägt keinen `channelCount`) — die ganze Zeile entfällt dann, statt eine
/// unvollständige Zahl zu zeigen (Task-Brief-Vorgabe „sonst ausgeblendet").
struct TVPosterGridChrome<SortMenu: View>: View {
    let context: LocalizedStringKey
    let title: String
    let countText: Text?
    /// Film- und Serien-Raster haben rechts die Spur der Sprungleiste (B-898 R7e, N4): Der Kopf endet dann wie die
    /// Karten an der Spur, der Sortier-Knopf liegt über der letzten Kartenspalte und bleibt mit „Hoch" aus ihr
    /// erreichbar. Favoriten und Reihen-Übersicht haben keine Spur.
    let reservesJumpRail: Bool
    @ViewBuilder let sortMenu: () -> SortMenu

    @Environment(\.colorScheme) private var colorScheme

    /// Dieselbe Rechnung wie die Karten (`PosterGridLayout`): Kopf und Raster enden an derselben Kante.
    private var gridLayout: PosterGridLayout {
        CatalogGroupGridScreen.gridLayout(for: 1_920, reservesJumpRail: reservesJumpRail)
    }

    init(
        context: LocalizedStringKey,
        title: String,
        countText: Text?,
        reservesJumpRail: Bool = false,
        @ViewBuilder sortMenu: @escaping () -> SortMenu
    ) {
        self.context = context
        self.title = title
        self.countText = countText
        self.reservesJumpRail = reservesJumpRail
        self.sortMenu = sortMenu
    }

    var body: some View {
        HStack(alignment: .center, spacing: Spacing.s24) {
            VStack(alignment: .leading, spacing: Spacing.s8) {
                // Dekorativer Breadcrumb — KEIN echter Zurück-Button (die funktionale
                // Rückwärtsnavigation bleibt die native `NavigationStack`-Geste/Fernbedienung);
                // rein optischer Herkunfts-Hinweis, deshalb ohne eigenes Tap-Ziel. String-
                // Interpolation statt `Text` + `Text` (seit tvOS 26 deprecated).
                Text("‹ \(Text(context))")
                    .font(TextRole.meta.font(isTV: true))
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                Text(title)
                    // B-898 R7e: Rolle Seitentitel (57), Schrumpfen bis 80 % statt Kürzung.
                    .font(TextRole.pageTitle.font(isTV: true))
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(1)
                    .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
                    .accessibilityAddTraits(.isHeader)
                if let countText {
                    countText
                        .font(TextRole.meta.font(isTV: true))
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
            }
            Spacer(minLength: Spacing.s24)
            sortMenu()
        }
        // Rand 80 ab Fensterkante (`tvCanvasEdges` an den Screens), Abstände aus der Skala.
        .padding(.leading, gridLayout.edgePadding)
        .padding(.trailing, gridLayout.trailingPadding)
        .padding(.top, Spacing.s40)
        .padding(.bottom, Spacing.s24)
        .background(DesignTokens.background(for: colorScheme))
    }
}
