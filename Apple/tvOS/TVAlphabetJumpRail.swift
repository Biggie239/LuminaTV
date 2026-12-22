import SwiftUI
import IPTVDesignSystem

// B-745: `JumpWindowState`, `JumpVisibilityTracker` und `jumpCardHooks` sind nach
// `Apple/Shared/JumpWindowState.swift` gewandert — an ihnen war nie etwas tvOS-spezifisch, und die
// iOS-Leiste braucht dieselbe Buchhaltung. Hier bleibt nur die Leiste selbst: Fokusbedienung auf
// der Apple TV und Fingerbedienung auf dem iPhone sind zwei verschiedene Oberflächen.

/// Vertikale A–Z-Sprungleiste der tvOS-Poster-Grids (B-533 ②, Task 4, Spec 7c/8f) — rechte
/// Randspalte, erscheint NUR bei Sortierung `CatalogSortOrder.nameAsc` (Aufrufer entscheidet:
/// `CatalogGroupGridScreen`/`SeriesGroupGridScreen` + deren `+TVLayout.swift`). Reine Anzeige-/
/// Eingabe-Ebene — der Buchstaben-Index kommt fertig berechnet vom Aufrufer
/// (`AlphabetJumpIndex.build`, IPTVDesignSystem, Package-getestet in `AlphabetJumpIndexTests`);
/// diese View kennt weder Offset-Mathematik noch Repository-Sonden.
///
/// Fokus systemseitig (`.borderless`, Muster `TVCategoryCardGrid.card`): kein eigener Fokus-Ring,
/// tvOS liefert Weiß/Scale selbst. Der aktive Buchstabe (erster sichtbarer Karten-Eintrag im
/// Grid) erscheint in Amber (`DesignTokens.accent`); Zustand zusätzlich als `.isSelected`-Trait
/// (nie nur über Farbe).
///
/// `activeSymbol` wird HIER (in der eigenen `body`-Auswertung DIESER View) aus
/// `visibilityTracker.visibleAbsoluteOffsets` berechnet, statt vom Aufrufer vorberechnet
/// hereingereicht zu werden — nur so bleibt eine Sichtbarkeits-Mutation auf diese View beschränkt
/// (s. `JumpVisibilityTracker`-Doku).
struct TVAlphabetJumpRail: View {
    let letters: [AlphabetJumpIndex.Letter]
    let visibilityTracker: JumpVisibilityTracker
    let onJump: (AlphabetJumpIndex.Letter) -> Void

    @Environment(\.colorScheme) private var colorScheme

    /// B-898 R7e: Maße aus `AlphabetRailMetrics` (52 × 32, Schrift 25, ohne Zwischenabstand: 27 Zeilen = 864 pt passen in
    /// 960 pt Höhe). **Benannte Ausnahme:** Das Fokusziel ist mit 32 pt Höhe niedriger als die 64 pt der Plattform,
    /// weil 27 Ziele sonst nicht passen; der Fokusring bleibt.
    private static let metrics = AlphabetRailMetrics(windowWidth: 1_920, isTV: true)

    private var activeSymbol: String? {
        guard let firstVisible = visibilityTracker.visibleAbsoluteOffsets.min() else { return nil }
        return letters.last(where: { $0.offset <= firstVisible })?.symbol
    }

    var body: some View {
        // ScrollView als Sicherheitsnetz: bei 27 möglichen Symbolen (`#` + A–Z) kann die Leiste in
        // knapperen Layouts höher werden als der verfügbare Platz — ohne eigene Bedienung nötig,
        // da tvOS' Fokus-Engine ohnehin automatisch dorthin scrollt.
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                ForEach(letters, id: \.symbol) { letter in
                    Button {
                        onJump(letter)
                    } label: {
                        Text(letter.symbol)
                            // raster-ausnahme: feste Schrift 25 aus `AlphabetRailMetrics` (Mindestgröße der Plattform)
                            .font(.system(size: Self.metrics.fontSize, weight: .semibold))
                            .foregroundStyle(color(for: letter))
                            .frame(width: Self.metrics.width, height: Self.metrics.rowHeight)
                    }
                    .buttonStyle(.iptvTvFocus)
                    .accessibilityLabel(Text(letter.symbol))
                    .accessibilityAddTraits(letter.symbol == activeSymbol ? .isSelected : [])
                }
            }
        }
        .focusSection()
    }

    private func color(for letter: AlphabetJumpIndex.Letter) -> Color {
        letter.symbol == activeSymbol
            ? DesignTokens.accent(for: colorScheme)
            : DesignTokens.secondaryText(for: colorScheme)
    }
}
