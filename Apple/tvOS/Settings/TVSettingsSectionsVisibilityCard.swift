import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// B-877: Die Karte „Bereiche" im tvOS-Darstellung-Pane — vier Häkchen-Zeilen für Start, Filme,
/// Serien und LiveTV (Häkchen-Zeilen-Muster). Der letzte sichtbare Bereich ist gesperrt:
/// Die Zeile bleibt **fokussierbar** (ein deaktivierter Knopf risse den Fokus weg, sobald er ihn
/// trägt), tut aber nichts, ist auf 55 % abgedunkelt und trägt den Grund als Hinweis.
struct TVSettingsSectionsVisibilityCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(ContentSectionVisibility.revisionKey) private var revision = 0

    var body: some View {
        // `revision` im Body lesen macht die Ableitung reaktiv.
        _ = revision
        return VStack(alignment: .leading, spacing: Spacing.s16) {
            Text("Bereiche")
                .font(TextRole.small.font)
                .tracking(TextRole.smallTracking)
                .textCase(.uppercase)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .accessibilityAddTraits(.isHeader)
            ForEach(ContentSection.allCases, id: \.self) { section in
                row(for: section)
            }
            // swiftlint:disable:next line_length
            Text("Ausgeblendete Bereiche verschwinden aus der Tab-Leiste, von der Startseite und aus der Suche. Einer der Bereiche Filme, Serien und Live-TV bleibt immer sichtbar. Gilt nur auf diesem Apple TV.")
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .padding(.top, Spacing.s8)
        }
        .padding(.bottom, Spacing.s12)
    }

    private func row(for section: ContentSection) -> some View {
        let isVisible = ContentSectionVisibility.isVisible(section)
        let isLocked = isVisible && !ContentSectionVisibility.canHide(section)
        return Button {
            ContentSectionVisibility.setVisible(!isVisible, for: section)
        } label: {
            // Zustand nie nur über Farbe (A11y-Vorgabe): Der Haken rechts ist das Signal.
            TVSelectionRowLabel(title: Text(AppTab(section).title), isSelected: isVisible)
                .opacity(isLocked ? DesignTokens.disabledCardOpacity : 1)
        }
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text(AppTab(section).title))
        .accessibilityValue(isVisible ? Text("Ein") : Text("Aus"))
        .accessibilityHint(
            isLocked
                ? Text("Einer der Bereiche Filme, Serien und Live-TV muss sichtbar bleiben.")
                : Text("Blendet den Bereich auf diesem Apple TV ein oder aus.")
        )
    }
}
