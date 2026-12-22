import SwiftUI
import IPTVDesignSystem

// B-588: tvOS-Raster der Weiterschauen-/Favoriten-Übersicht — aus `HomeRailOverviewScreen.swift`
// ausgelagert, damit die geteilte Datei den iOS-Pfad unverändert behält (Produktentscheid des
// Users: iPhone wird nicht angefasst).
//
// **Befund (Gerätetest 2026-07-27):** kleine Karten in einer linksbündigen Reihe, die fokussierte
// Karte am linken Bildrand angeschnitten, ihre Beschriftung auf der Karte, rechts der halbe
// Bildschirm leer. **Ursache:** Die Übersicht nutzte `ContentPosterCard` ohne Größenangabe — also
// deren iPhone-Standard von 118 pt Breite — und legte diese Mini-Karte linksbündig in fünf sehr
// breite `.flexible()`-Spalten mit 18 pt Rand. Die Kategorie-Seiten rechnen ihre Kartengröße
// dagegen aus der Bühnenbreite und arbeiten mit 80 pt Rand.
//
// **Jetzt:** dasselbe Raster wie `CatalogGroupGridScreen` — Spaltenzahl, Abstand, Rand und
// Kartengröße kommen aus DESSEN Konstanten bzw. `cardSize(for:)`, damit beide Seiten nicht
// auseinanderdriften.
extension HomeRailOverviewScreen {
    /// Spalten aus den Grid-Konstanten der Kategorie-Seiten — eine Wahrheit, keine Kopie.
    private static var tvGridColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: CatalogGroupGridScreen.gridSpacing),
            count: CatalogGroupGridScreen.gridColumnsCount
        )
    }

    var tvGrid: some View {
        GeometryReader { proxy in
            let size = CatalogGroupGridScreen.cardSize(for: proxy.size.width)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Kopfzeile IM Scrollinhalt (B-578): Aus dem Scrollbereich in einen
                    // darüberliegenden `safeAreaInset`-Layer zu navigieren ist auf tvOS nicht
                    // verlässlich steuerbar. Ohne Sortier-Knopf — den gibt es hier nicht, und ein
                    // fokussierbares Element im Kopf würde den Erstfokus von der ersten Karte
                    // wegziehen.
                    TVPosterGridChrome(
                        // NICHT das Literal „Start" — der Schlüssel hat
                        // keine englische Entsprechung, die Brotkrume fiele im englischen Betrieb
                        // auf den deutschen Text zurück. `AppTab.home.title` ist derselbe
                        // Schlüssel, den die Tab-Leiste zeigt: Beide bleiben damit per
                        // Konstruktion gleich, und eine spätere Übersetzung wirkt an beiden
                        // Stellen. Dass die Übersetzung heute fehlt, ist ein eigener Fund
                        // (Tab-Leiste betroffen, nicht Teil von B-588).
                        context: AppTab.home.title,
                        title: title,
                        countText: Text(CountedText.titles(cards.count)),
                        sortMenu: { EmptyView() }
                    )
                    grid(size: size)
                }
            }
        }
    }

    private func grid(size: CGSize) -> some View {
        LazyVGrid(columns: Self.tvGridColumns, spacing: CatalogGroupGridScreen.gridSpacing) {
            ForEach(cards) { card in
                TVFocusPosterCard(
                    item: displayItem(for: card),
                    width: size.width,
                    height: size.height,
                    // Kein Stern-Badge: In der Favoriten-Übersicht IST jede Karte ein Favorit,
                    // das Abzeichen wäre reines Rauschen.
                    isFavorite: false,
                    // Weiterschauen reicht hier „Noch X Min" durch; Favoriten haben keine
                    // Unterschrift. Der Slot zeigt sie wie Titel und Meta erst bei Fokus
                    // (Produktentscheid des Users) und nimmt sie ins VoiceOver-Label auf.
                    metaLine: card.caption,
                    showsNewBadge: showsNewBadge(card),
                    onSelect: { onSelect(card) },
                    onPosterUnavailable: { markPosterUnavailable($0, kind: $1, for: card) }
                )
                .contextMenu { menu(card) }
                // B-480: On-Demand-Poster pro sichtbarer Karte, Store-Identität als Task-ID —
                // initial sichtbare Zellen können VOR der Store-Erzeugung rendern.
                .task(id: cardFaces.loadIdentity(for: card, store: artworkStore)) {
                    await loadPoster(for: card)
                }
            }
        }
        // GENAU EIN `.focusSection()` auf dem ganzen Raster (B-530: eine Sektion je Karte erzeugt
        // einen AttributeGraph-Zyklus). Das Raster bleibt damit eine zusammenhängende Fokusregion.
        .focusSection()
        .padding(.horizontal, CatalogGroupGridScreen.gridEdgePadding)
        .padding(.top, Spacing.s12)
        .padding(.bottom, Spacing.s24)
    }
}
