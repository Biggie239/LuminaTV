import SwiftUI
import IPTVEPG
import IPTVPresentation

/// **Zweitaktion einer laufenden Rasterzelle** (B-890): Antippen startet weiter den Sender,
/// Gedrückthalten (Apple TV: Auswahltaste halten) öffnet ein Menü mit „Informationen zur Sendung“
/// und „Sender starten“.
///
/// **Eigene Datei, am Zellenknopf der Spur** — nicht in `EPGGridCell`: Die Zelle ist
/// `.equatable()` und trägt nur Anzeigewerte, Aktionen gehören dem Knopf (Plan B-890).
///
/// **Ob die Zweitaktion gilt, entscheidet `EPGGridCellPresentation.secondaryActivation`** — die
/// Oberfläche fragt nicht selbst nach dem Laufzustand. Das Menü und die VoiceOver-Aktion sind
/// **immer angehängt** und füllen sich nur bei `.showInfo`: Ein Zweig im `body` würde die Identität
/// des Knopfes wechseln, sobald eine Sendung zu laufen beginnt, und auf Apple TV den Fokus kosten.
/// Ein leeres Menü öffnet sich nicht.
struct EPGGridCellInfoActions: ViewModifier {
    let secondary: EPGGridCellPresentation.Activation
    let onShowInfo: () -> Void
    let onStart: () -> Void

    func body(content: Content) -> some View {
        content
            .contextMenu {
                if secondary == .showInfo {
                    Button("Informationen zur Sendung", systemImage: "info.circle", action: onShowInfo)
                    Button("Sender starten", systemImage: "play.fill", action: onStart)
                }
            }
            .accessibilityActions {
                if secondary == .showInfo {
                    Button("Informationen zur Sendung", action: onShowInfo)
                }
            }
    }
}

extension View {
    /// Siehe `EPGGridCellInfoActions`. `programme` ist die Sendung der Zelle (`nil` bei Lücken).
    func epgGridCellInfoActions(
        _ secondary: EPGGridCellPresentation.Activation, row: EPGGridRow, programme: GridProgramme?,
        onActivate: @escaping (EPGGridActivation) -> Void
    ) -> some View {
        modifier(EPGGridCellInfoActions(
            secondary: secondary,
            onShowInfo: { if let programme { onActivate(.showInfo(row, programme)) } },
            onStart: { onActivate(.startChannel(row)) }
        ))
    }
}
