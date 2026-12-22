#if DEBUG
import IPTVDesignSystem
import SwiftUI

/// Kettenprobe der drei Dialog-Träger (B-898 R9-1, nur DEBUG): Die echten Träger hängen in `PlayerScreenContent` an
/// Sitzungszuständen (`pauseDownloadRequest`, `foreignStartRequest`, `.displaced`), die nur das Sitzungspaket setzen
/// kann — der Prüfstand darf die Sitzung nicht anfassen. Diese Probe bildet deshalb **nur die Kette nach**: dunkles
/// Farbschema auf dem Inhalt, die Dialog-Träger (`.background { Color.clear.alert … .tint }`) danach, außerhalb davon.
/// Sie beweist, ob dieser Platz die System-Dialoge vom Wurzel-Schema ausnimmt; sie ersetzt die echten Träger nicht.
/// Texte sind erfundene (`verbatim`) und stehen nicht in der Sprachtabelle.
struct PlayerStageDialogProbe: View {
    enum Kind {
        case download, device, displaced

        init?(_ state: PlayerStageFixture.State) {
            switch state {
            case .dialogDownload: self = .download
            case .dialogGeraet: self = .device
            case .dialogVerdraengt: self = .displaced
            default: return nil
            }
        }

        var title: String {
            switch self {
            case .download: "Download läuft (Probe)"
            case .device: "Anderes Gerät (Probe)"
            case .displaced: "Verdrängt (Probe)"
            }
        }

        var actions: (primary: String, secondary: String) {
            switch self {
            case .download: ("Abspielen", "Abbrechen")
            case .device: ("Abspielen", "Abbrechen")
            case .displaced: ("Hier weiterschauen", "Schließen")
            }
        }
    }

    let kind: Kind
    @State private var isPresented = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Text(verbatim: "Player-Fläche (Probe)")
                .foregroundStyle(DesignTokens.primaryText(for: .dark))
        }
        // Wie `PlayerScreenContent`: dunkel einmal am Inhalt …
        .environment(\.colorScheme, .dark)
        // … und die Träger danach, damit sie außerhalb der Umgebung liegen.
        .background {
            Color.clear
                .alert(Text(verbatim: kind.title), isPresented: $isPresented) {
                    Button(role: .none) {} label: { Text(verbatim: kind.actions.primary) }
                    Button(role: .cancel) {} label: { Text(verbatim: kind.actions.secondary) }
                } message: {
                    Text(verbatim: "Erfundener Text der Kettenprobe.")
                }
                .tint(DesignTokens.accent(for: .dark))
        }
    }
}
#endif
