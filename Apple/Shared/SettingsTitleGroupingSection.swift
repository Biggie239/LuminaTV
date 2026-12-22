import SwiftUI
import IPTVDesignSystem
import IPTVModels

/// **„Titel“: der Schalter „Doppelte Titel zusammenfassen“** (B-908 P7-1, Plan §31.2 A, A11).
///
/// Der Schalter ist gerätelokal (`TitleGroupingUserSetting`, Schlüssel `titleGroupingEnabled`, ab Werk an) und schreibt
/// nur diesen einen `UserDefaults`-Schlüssel, und zwar über `TitleGroupingUserSetting.setEnabled` (dort zählt die Wechsel-Epoche);
/// `@AppStorage` liest nur und zeichnet bei einem Wechsel neu. Kein Datenbankschreiber hängt an ihm: Die Leser lesen
/// ihn selbst (Start, Favoriten, Suche, Katalogkopf beobachten ihn und laden neu).
///
/// Ob die Zeile angeboten wird, entscheidet die umgebende Seite über das Lese-Tor (`TitleGroupingReadGate`); im Release
/// ist sie seit der Freischaltung (P7-5b) in jedem Build zu sehen.
struct SettingsTitleGroupingSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(TitleGroupingUserSetting.key) private var isOn = TitleGroupingUserSetting.defaultValue

    var body: some View {
        Section {
            Toggle("Doppelte Titel zusammenfassen", isOn: Binding(get: { isOn }, set: { TitleGroupingUserSetting.setEnabled($0) }))
                .tint(DesignTokens.adaptiveAccent)
        } header: {
            Text("Titel")
        } footer: {
            Text("Fassungen desselben Films oder derselben Serie erscheinen einmal. Die Fassung wählst du auf der Detailseite. Gilt nur auf diesem Gerät.")
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }
}
