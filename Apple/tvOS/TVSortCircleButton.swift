import IPTVDesignSystem
import IPTVSync
import SwiftUI

/// Sortier-Knopf der tvOS-Poster-Grids (B-578, Gerätetest 2026-07-27).
///
/// Ersetzt das frühere `Menu` in der Kopfzeile. Drei Gründe, alle am Gerät gefunden:
///
/// 1. **Funktion:** Um den Fokus selbst zeichnen zu können, lag ein `.focusable()` über dem
///    `Menu`. Damit wurde der Container fokussiert statt des Menüs — ein Klick blieb folgenlos,
///    es ließ sich gar nicht mehr sortieren.
/// 2. **Optik:** Der `Menu`-Trigger bringt auf tvOS sein eigenes Chrome und den System-Fokuseffekt
///    mit. Zusammen mit der Glas-Fläche darunter las sich das als „Icon im Icon", und der Fokus
///    vergrößerte den Knopf sichtbar — beides hat der User verworfen.
/// 3. **Kontrolle:** Ein `Button` plus `confirmationDialog` gehört uns vollständig. Der Fokus
///    kommt über `iptvTvChipFocus`: weißer Ring, KEINE Vergrößerung (Produktentscheid, dieselbe
///    Regel wie bei den Sprach-Pillen).
///
/// Der Ring ist eine `Capsule` — auf der quadratischen 64-pt-Fläche (`ControlMetrics.tv.glassCircle`, B-898 R7e) ist
/// das exakt ein Kreis.
///
/// **Seit B-903 über die Option generisch:** Die Live-Senderliste nutzt denselben Knopf mit
/// `LiveChannelSortOrder`. Die beiden Katalog-Aufrufer bleiben über den Komfort-Init unten unverändert.
struct TVSortCircleButton<Option: Hashable>: View {
    let current: Option
    let options: [Option]
    let label: (Option) -> LocalizedStringKey
    let onSelect: (Option) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isPresentingOptions = false

    /// Maße und Schrift der Leinwand-Skala: Glaskreis 64, Symbol in der Rolle Zeilentitel. Die zweite Darstellung
    /// (`.legacy`: 60 pt, Symbol 26 pt) ist mit R8a-3 entfallen.
    private var diameter: CGFloat { ControlMetrics.tv.glassCircle }

    private var symbolFont: Font { TextRole.lineTitle.font(isTV: true) }

    var body: some View {
        Button {
            isPresentingOptions = true
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(symbolFont)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(DesignTokens.elevatedBackground(for: colorScheme)))
        }
        .buttonStyle(.iptvTvChipFocus)
        .accessibilityLabel(Text("Sortieren"))
        .accessibilityValue(Text(label(current)))
        .confirmationDialog(
            "Sortieren", isPresented: $isPresentingOptions, titleVisibility: .visible
        ) {
            ForEach(options, id: \.self) { option in
                Button {
                    onSelect(option)
                } label: {
                    // Häkchen wie im früheren Menü, damit die aktive Sortierung erkennbar bleibt.
                    if option == current {
                        Label(label(option), systemImage: "checkmark")
                    } else {
                        Text(label(option))
                    }
                }
            }
        }
    }

}

extension TVSortCircleButton where Option == CatalogSortOrder {
    /// Katalog-Fassung (Filme/Serien) — Optionen und Beschriftungen wie vor B-903.
    init(current: CatalogSortOrder, onSelect: @escaping (CatalogSortOrder) -> Void) {
        self.init(
            current: current, options: CatalogSortOrder.allCases, label: Self.catalogLabel,
            onSelect: onSelect
        )
    }

    /// Identisch zu `sortLabel` in den beiden Grid-Screens — hier gebündelt, damit der Knopf ohne
    /// Rückgriff auf den jeweiligen Screen funktioniert.
    static func catalogLabel(_ sort: CatalogSortOrder) -> LocalizedStringKey {
        switch sort {
        case .nameAsc: "A–Z"
        case .nameDesc: "Z–A"
        case .recentlyAdded: "Neueste zuerst"
        case .oldestAdded: "Älteste zuerst"
        }
    }
}
