import SwiftUI

/// Die waagerechte Chip-Reihe der Sprachfilter und — auf dem Apple TV — der Senderlisten-Filter und -Ansichten.
///
/// Jeder Chip ist ein `.leinwandChip(isSelected:)` (32 hoch, 12 Innenabstand, 8 Abstand; Apple TV 56 / 24 / 16): gewählt =
/// Text primär als Fläche, Boden als Schrift, nie Amber, kein Glas. Die Maße kommen vollständig aus dem Chip-Stil. Die
/// zweite Darstellung (`.legacy`: Amber-Verlauf, Glas-Container) ist mit R8a-3 entfallen — die Senderliste auf dem Apple
/// TV war ihr letzter Aufrufer.
public struct GenreChipRow: View {
    @Binding public var selection: String
    public let genres: [String]
    public let horizontalPadding: CGFloat
    public let verticalPadding: CGFloat
    /// tvOS (B-878 D): Zählt der Aufrufer hoch, holt die Reihe den Fokus auf die **gewählte** Pille —
    /// etwa die Menü-Taste im EPG-Raster („erster Druck: zurück zum Umschalter"). Additiv mit
    /// Default 0; auf iOS ohne Wirkung.
    public let focusRequest: Int
    /// Ist der Inhalt unter der Reihe gerade leer (Apple TV, Senderliste: Filter ohne Treffer)? Nur dann hält die Reihe den
    /// Fokus auf dem geklickten Chip (`ChipFocusHold`). Additiv mit Default `false`; auf iOS ohne Wirkung.
    public let contentIsEmpty: Bool
    /// Haltung des Fokus (`ChipFocusHold`), vom Aufrufer gehalten — **die Aktivierung der Fokushaltung**: Nur eine Reihe mit diesem
    /// Binding hält den Fokus; alle anderen (Ansicht, Sprachen) tragen keinen Zustand. Beim Tausch des Inhalts verliert die Reihe
    /// ihren eigenen Zustand (gemessen, R8a-3), deshalb liegt er beim Bildschirm.
    public let focusHold: Binding<ChipFocusHold?>?

    public init(
        selection: Binding<String>,
        genres: [String] = CatalogData.genreFilters,
        horizontalPadding: CGFloat,
        verticalPadding: CGFloat,
        focusRequest: Int = 0,
        contentIsEmpty: Bool = false,
        focusHold: Binding<ChipFocusHold?>? = nil
    ) {
        _selection = selection
        self.genres = genres
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.focusRequest = focusRequest
        self.contentIsEmpty = contentIsEmpty
        self.focusHold = focusHold
    }

    @Environment(\.colorScheme) private var colorScheme
    #if os(tvOS)
    /// Der tvOS-Fokus-Stil legt einen 4 pt breiten Ring um den Chip. Dieser Innenabstand gehört
    /// zum Scroll-Inhalt, damit der erste und letzte Chip ihn nicht am Clip-Rand verlieren.
    /// (B-754: Der frühere Text sprach von einem Anheben — das hatte schon B-575 entfernt.)
    private static let tvFocusOverflowInset: CGFloat = Spacing.s16
    @FocusState private var focusedGenre: String?
    #endif

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            chips
            #if os(tvOS)
            .focusSection()
            #endif
            #if os(tvOS)
            .padding(.horizontal, horizontalPadding + Self.tvFocusOverflowInset)
            .padding(.vertical, verticalPadding + Self.tvFocusOverflowInset)
            #else
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            #endif
        }
        #if os(tvOS)
        // B-862: `.userInitiated`, damit der Fokus bei Rückkehr aus dem Raster auf die GEWÄHLTE Pille
        // fällt (Werkszustand „Alle" = erste), nicht auf die geometrisch nächste.
        .defaultFocus($focusedGenre, selection, priority: .userInitiated)
        // Nur ein Fokus INNERHALB der Reihe folgt einer Auswahl, die sich von außen ändert. Nach
        // einem Klick steht der Fokus schon auf dem gewählten Chip — ein erneutes Setzen holte ihn
        // zurück, wenn man sofort weiter nach unten drückte (der erste Druck ging verloren,
        // Fokusprotokoll B-878, 2026-11-14). Ohne Fokus in der Reihe wird nichts angezogen.
        .onChange(of: selection) { _, newValue in
            guard let focusedGenre, focusedGenre != newValue else { return }
            self.focusedGenre = newValue
        }
        .onChange(of: focusRequest) {
            focusedGenre = selection
        }
        // R8a-3: Tauscht der Bildschirm nach dem Klick die Liste gegen den Leerzustand, vergibt das System den Fokus neu und
        // setzt ihn auf die erste Pille. Kommt er so innerhalb der Frist auf einem anderen Chip an, geht er zurück auf den
        // geklickten Chip (Begründung und Messwerte an `ChipFocusHold`). **Genau eine Schreibstelle** für die Korrektur: Sie prüft
        // Halter, Frist und Leerstand mit den aktuellen Werten und verbraucht den Halter vor dem Schreiben; eine Wiederholung gibt es
        // nicht (gemessen: nicht nötig, `testHDRundgang`/`testStarDirekt`).
        .onChange(of: focusedGenre) { _, arrived in
            guard let held = focusHold?.wrappedValue else { return }
            if let target = held.target(arrivedAt: arrived, contentIsEmpty: contentIsEmpty, now: .now) {
                focusHold?.wrappedValue = nil
                focusedGenre = target
            } else if arrived == held.chip || held.isExpired(now: .now) {
                focusHold?.wrappedValue = nil
            }
        }
        #endif
    }

    /// Auswahl, Fokus und Trait hängen an `leinwandChip(for:)`.
    private var chips: some View {
        HStack(spacing: GridMetrics(windowWidth: 0, isTV: CardMetrics.isTV).chip.gap) {
            ForEach(genres, id: \.self) { genre in
                leinwandChip(for: genre)
            }
        }
    }

    @ViewBuilder
    private func leinwandChip(for genre: String) -> some View {
        let isSelected = selection == genre
        Button {
            #if os(tvOS)
            // Nur mit übergebenem Halter (die Filter-Reihe der Senderliste); sonst bleibt die Reihe ohne Zustand.
            focusHold?.wrappedValue = ChipFocusHold.arm(
                clicked: genre, selection: selection, contentIsEmpty: contentIsEmpty, now: .now
            )
            #endif
            selection = genre
        } label: {
            Text(genre)
        }
        .buttonStyle(.leinwandChip(isSelected: isSelected))
        // Nur Debug: Messmarke je Chip für den Messtest der Kategorienliste (Randlinie). Sie sitzt am Knopf, damit
        // sie die Kapsel misst und nicht nur den Text darin.
        .designMeasured("genre-chip.\(genre)")
        #if os(tvOS)
        .focused($focusedGenre, equals: genre)
        #endif
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
