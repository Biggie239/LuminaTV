import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// B-877: Welche Inhaltsbereiche (Start, Filme, Serien, LiveTV) diese App auf diesem Gerät zeigt.
/// Steht in „Darstellung" über dem Erscheinungsbild — bewusst nicht auf der Startseite: Wer den
/// Start ausblendet, käme dort nie wieder an den Schalter (anders als „Startseite anpassen", das
/// die Reihen und nicht die Bereiche steuert).
///
/// Der Speicher ist die einzige Wahrheit; `revision` macht die Anzeige reaktiv. Den letzten
/// sichtbaren Bereich sperrt die Oberfläche zusätzlich — die Regel selbst sitzt in
/// `ContentSectionVisibility.setVisible`.
struct SettingsSectionsVisibilitySection: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(ContentSectionVisibility.revisionKey) private var revision = 0

    var body: some View {
        // `revision` im Body lesen macht die Ableitung reaktiv.
        _ = revision
        return Section {
            ForEach(ContentSection.allCases, id: \.self) { section in
                row(for: section)
            }
        } header: {
            Text("Bereiche")
        } footer: {
            // swiftlint:disable:next line_length
            Text("Ausgeblendete Bereiche verschwinden aus der Tab-Leiste, von der Startseite und aus der Suche. Einer der Bereiche Filme, Serien und Live-TV bleibt immer sichtbar. Gilt nur auf diesem Gerät.")
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    private func row(for section: ContentSection) -> some View {
        let isVisible = ContentSectionVisibility.isVisible(section)
        let isLocked = isVisible && !ContentSectionVisibility.canHide(section)
        let binding = Binding(
            get: { ContentSectionVisibility.isVisible(section) },
            set: { ContentSectionVisibility.setVisible($0, for: section) }
        )
        return Toggle(AppTab(section).title, isOn: binding)
            .tint(DesignTokens.adaptiveAccent)
            .disabled(isLocked)
            // Der Grund der Sperre steht als Hinweis da, nicht nur als abgedunkelter Schalter.
            .accessibilityHint(isLocked ? Text("Einer der Bereiche Filme, Serien und Live-TV muss sichtbar bleiben.") : Text(""))
    }
}
