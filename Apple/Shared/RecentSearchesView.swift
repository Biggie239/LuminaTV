import SwiftUI
import IPTVDesignSystem

/// „Zuletzt gesucht" (B-460 Phase 5, Mockup 3e — Suche-Leerzustand): reine Darstellung, ausgelagert
/// aus `SearchScreen.swift` (SwiftLint `file_length`, 400-Zeilen-Schwelle). Datenhaltung
/// (`recentSearches`-`@State`, `RecentSearchStore`-I/O) bleibt bei `SearchScreen` — diese View
/// bekommt nur die fertige Liste + zwei Aktions-Closures.
struct RecentSearchesSection: View {
    let terms: [String]
    let metrics: SearchLayoutMetrics
    let onSelect: (String) -> Void
    let onRemove: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s8) {
            Text("Zuletzt gesucht")
                .font(TextRole.rowTitle.font)
                .foregroundStyle(RecentSearchStyle.primary(colorScheme))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, metrics.horizontalInset)
            VStack(spacing: 0) {
                ForEach(terms, id: \.self) { term in
                    RecentSearchRow(
                        term: term,
                        metrics: metrics,
                        onSelect: { onSelect(term) },
                        onRemove: { onRemove(term) }
                    )
                    if term != terms.last {
                        DesignTokens.separator(for: colorScheme)
                            .frame(height: Spacing.hairline)
                            .padding(.horizontal, metrics.horizontalInset)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .background(DesignTokens.elevatedBackground(for: colorScheme))
            .clipShape(RoundedRectangle(cornerRadius: metrics.recentCardRadius, style: .continuous))
            .padding(.horizontal, metrics.horizontalInset)
        }
        // Nur Debug: Messmarke für den gehosteten Test (Abstand unter dem Suchfeld); in Release ein Durchreicher.
        .designMeasured("recent-section")
        .padding(.top, metrics.sectionSpacing)
    }
}

/// Zeile eines Verlauf-Eintrags: Uhr-Icon, Begriff, „X" zum Entfernen. Zwei GLEICHRANGIGE Buttons
/// statt eines verschachtelten (Auswählen vs. Entfernen sind unabhängige Ziele) — Muster
/// `SearchScreen.SearchLiveRow`/`liveRowButtonStyle` für den tvOS-Fokusring.
private struct RecentSearchRow: View {
    let term: String
    let metrics: SearchLayoutMetrics
    let onSelect: () -> Void
    let onRemove: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: Spacing.s12) {
            Button(action: onSelect) {
                HStack(spacing: Spacing.s12) {
                    Image(systemName: "clock")
                        .foregroundStyle(RecentSearchStyle.secondary(colorScheme))
                        .frame(width: metrics.recentIconSlot)
                        .accessibilityHidden(true)
                    Text(term)
                        .font(TextRole.body.font)
                        .foregroundStyle(RecentSearchStyle.primary(colorScheme))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: metrics.recentRowMinimumHeight)
                .contentShape(Rectangle())
            }
            .recentSearchRowButtonStyle()
            .accessibilityLabel(Text(term))
            .accessibilityHint(Text("Erneut suchen"))

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(TextRole.meta.font.weight(.semibold))
                    .foregroundStyle(RecentSearchStyle.secondary(colorScheme))
                    .frame(width: metrics.removeButtonSize, height: metrics.removeButtonSize)
                    .contentShape(Rectangle())
            }
            .recentSearchRowButtonStyle()
            .accessibilityLabel(Text("\(String(term)) aus Verlauf entfernen"))
        }
        .padding(.horizontal, metrics.horizontalInset)
    }
}

/// Textfarben des Verlaufs: iPhone und iPad aus den Tokens; auf dem Apple TV bleibt die System-Farbe, die dort mit dem
/// Fokus wechselt (R7d übernimmt auf dem Apple TV nur die Schriftrollen).
private enum RecentSearchStyle {
    static func primary(_ scheme: ColorScheme) -> AnyShapeStyle {
        #if os(tvOS)
        AnyShapeStyle(.primary)
        #else
        AnyShapeStyle(DesignTokens.primaryText(for: scheme))
        #endif
    }

    static func secondary(_ scheme: ColorScheme) -> AnyShapeStyle {
        #if os(tvOS)
        AnyShapeStyle(.secondary)
        #else
        AnyShapeStyle(DesignTokens.secondaryText(for: scheme))
        #endif
    }
}

private extension View {
    /// Kanal-/Verlauf-Zeilen-Stil (B-208-Muster, siehe `SourceChannelListView.channelRowButtonStyle`):
    /// tvOS `.borderless` behält den System-Fokus-Schein, iOS `.plain`.
    @ViewBuilder
    func recentSearchRowButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.borderless)
        #else
        buttonStyle(.plain)
        #endif
    }
}
