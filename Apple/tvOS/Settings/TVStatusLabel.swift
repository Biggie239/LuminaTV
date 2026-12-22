import SwiftUI
import IPTVDesignSystem

/// Zustandszeile der Apple-TV-Flächen (Kopplung, Quellen, Kategorien, Zugangsdaten): Zeichen und Text, neutral. Nur ein
/// echter Fehler färbt das **Zeichen** in Statusrot (`DesignTokens.statusRed`, Statusregel), der Text bleibt in der
/// Rolle des Aufrufers. Das Zeichen ist Beiwerk des `Label`s; die Aussage trägt der Text.
struct TVStatusLabel: View {
    let text: Text
    let symbol: String
    var isError = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Label {
            text
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(
                    isError ? DesignTokens.statusRed(for: colorScheme) : DesignTokens.secondaryText(for: colorScheme)
                )
        }
    }
}
