import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// **Neutrale Abdeckung für den App-Umschalter** (B-876 PR 6, Plan Abschnitt 3, Zeile
/// „App-Umschalter"): Sobald die Szene nicht mehr aktiv ist und die Sitzung offen war, liegt eine
/// einfarbige Fläche über der App. Das System macht seinen Schnappschuss beim Übergang nach
/// `.inactive`/`.background` — ohne die Abdeckung zeigte der Umschalter freigegebene Inhalte, obwohl
/// die Sitzung im Hintergrund längst wieder gesperrt ist.
///
/// - **Entscheidung beim Verlassen von `.active`:** Zu diesem Zeitpunkt ist die Sitzung noch offen
///   (die Sperre folgt erst mit `.background`). Die Abdeckung bleibt danach bis `.active` stehen,
///   auch wenn die Sitzung inzwischen gesperrt ist.
/// - **Ohne PIN, ohne Build-Schalter oder bei gesperrter Sitzung: nichts.** Kein Eingriff, solange es
///   nichts zu verbergen gibt.
/// - **Neutral:** nur ein Schloss auf der Hintergrundfarbe, kein Titel, kein Bild.
struct ParentalAppSwitcherCover: ViewModifier {
    /// Reine Regel für Tests: Beim Wechsel der Szenenphase entscheidet allein der Zustand der Sitzung
    /// und die neue Phase, ob die Abdeckung erscheint, bleibt oder verschwindet.
    static func isCovered(
        phase: ScenePhase, sessionIsOpen: Bool, wasCovered: Bool
    ) -> Bool {
        switch phase {
        case .active: false
        case .inactive, .background: wasCovered || sessionIsOpen
        @unknown default: wasCovered
        }
    }

    @Environment(ParentalControlModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @State private var isCovered = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isCovered {
                    ZStack {
                        DesignTokens.background(for: colorScheme).ignoresSafeArea()
                        Image(systemName: "lock.fill")
                            .font(.largeTitle)
                            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    }
                    .accessibilityHidden(true)
                }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                isCovered = Self.isCovered(phase: phase, sessionIsOpen: model.isSessionOpen, wasCovered: isCovered)
            }
    }
}

extension View {
    func parentalAppSwitcherCover() -> some View { modifier(ParentalAppSwitcherCover()) }
}
