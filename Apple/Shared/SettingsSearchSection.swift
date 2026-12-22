import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// „Suche"-Sektion der iOS-/iPadOS-Einstellungen (B-838): ein Schalter, der Erwachseneninhalte aus
/// der Suche nimmt. **Ab Werk an**, gerätelokal (`@AppStorage`, kein CloudKit) und **nur für die
/// Suche** — Kategorie-Listen und Startseite bleiben unverändert. Die Erkennung arbeitet je
/// Kategorie und ist nicht lückenlos; das sagt die Fußnote offen, statt mehr zu versprechen.
///
/// Der tvOS-Pfad (`TVSettingsSearchPane`) trägt dieselben Texte; beide lesen denselben Schlüssel.
struct SettingsSearchSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AdultSearchFilterSetting.key) private var excludesAdult = AdultSearchFilterSetting.defaultValue

    var body: some View {
        Section {
            Toggle("Erwachseneninhalte in der Suche ausblenden", isOn: $excludesAdult)
        } header: {
            Text("Suche")
        } footer: {
            Text(
                "Blendet Kategorien aus, die als Erwachseneninhalt gekennzeichnet oder am Namen erkennbar sind. Nur für die Suche. Erkennung nicht lückenlos."
            )
            .font(.footnote)
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }
}
