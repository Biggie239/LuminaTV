/// B-717 / B-718: Wann ein Nachbar-Befehl (Wisch, VoiceOver, Fernbedienung) angenommen wird.
///
/// iPhone/iPad: unabhängig von sichtbaren Knöpfen — die Geste darf nicht unter dem Overlay
/// verschwinden. Apple TV: nur bei ausgeblendeten Knöpfen, sonst gehören Links/Rechts der
/// Fokusnavigation. Der Schalter sperrt jede Plattform.
public enum PlayerZapNavigationAvailability: Sendable {
    public static func allowsNeighborCommand(
        sessionReady: Bool,
        settingEnabled: Bool,
        controlsVisible: Bool,
        requiresHiddenControls: Bool
    ) -> Bool {
        guard sessionReady, settingEnabled else { return false }
        if requiresHiddenControls { return controlsVisible == false }
        return true
    }
}
