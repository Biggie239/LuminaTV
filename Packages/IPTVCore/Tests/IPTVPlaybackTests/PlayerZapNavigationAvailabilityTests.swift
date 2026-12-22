import Testing
@testable import IPTVPlayback

/// B-717: Am iPhone gilt der Nachbar-Befehl auch bei sichtbaren Knöpfen.
/// B-718: Aus im Schalter sperrt ihn überall.
struct PlayerZapNavigationAvailabilityTests {
    @Test func iPhoneAllowsZapWhileControlsAreVisible() {
        #expect(PlayerZapNavigationAvailability.allowsNeighborCommand(
            sessionReady: true,
            settingEnabled: true,
            controlsVisible: true,
            requiresHiddenControls: false
        ))
    }

    @Test func appleTVRequiresHiddenControls() {
        #expect(PlayerZapNavigationAvailability.allowsNeighborCommand(
            sessionReady: true,
            settingEnabled: true,
            controlsVisible: true,
            requiresHiddenControls: true
        ) == false)
        #expect(PlayerZapNavigationAvailability.allowsNeighborCommand(
            sessionReady: true,
            settingEnabled: true,
            controlsVisible: false,
            requiresHiddenControls: true
        ))
    }

    @Test func disabledSettingBlocksEveryPlatform() {
        #expect(PlayerZapNavigationAvailability.allowsNeighborCommand(
            sessionReady: true,
            settingEnabled: false,
            controlsVisible: false,
            requiresHiddenControls: false
        ) == false)
        #expect(PlayerZapNavigationAvailability.allowsNeighborCommand(
            sessionReady: true,
            settingEnabled: false,
            controlsVisible: false,
            requiresHiddenControls: true
        ) == false)
    }

    @Test func missingSessionBlocksEvenWhenSettingIsOn() {
        #expect(PlayerZapNavigationAvailability.allowsNeighborCommand(
            sessionReady: false,
            settingEnabled: true,
            controlsVisible: false,
            requiresHiddenControls: false
        ) == false)
    }
}

/// **Die beiden Verwendungen dürfen nicht wieder zusammenfallen**.
///
/// `requiresHiddenControls` gehört ausschließlich zur Fernbedienung: Links/Rechts konkurriert bei
/// sichtbaren Knöpfen mit der Fokusnavigation. Wisch und VoiceOver-Aktionen tun das nicht — hingen
/// sie an derselben Bedingung, verschwänden die Aktionen auf der Apple TV genau dann, wenn
/// VoiceOver-Nutzer sich durch sichtbare Elemente bewegen.
struct PlayerZapNavigationAvailabilitySeparationTests {
    private func allows(requiresHiddenControls: Bool, controlsVisible: Bool) -> Bool {
        PlayerZapNavigationAvailability.allowsNeighborCommand(
            sessionReady: true,
            settingEnabled: true,
            controlsVisible: controlsVisible,
            requiresHiddenControls: requiresHiddenControls
        )
    }

    @Test func befehlsErlaubnisIgnoriertDieSichtbarkeit() {
        // Der Pfad für Wisch und VoiceOver: beide Sichtbarkeiten müssen erlaubt sein.
        #expect(allows(requiresHiddenControls: false, controlsVisible: true))
        #expect(allows(requiresHiddenControls: false, controlsVisible: false))
    }

    @Test func fernbedienungsRegelUnterscheidetDieSichtbarkeit() {
        // Nur dieser Pfad darf bei sichtbaren Knöpfen abweisen.
        #expect(allows(requiresHiddenControls: true, controlsVisible: true) == false)
        #expect(allows(requiresHiddenControls: true, controlsVisible: false))
    }

    /// Genau hier lag der Fund: Wären beide Verwendungen gleich, wäre der Unterschied leer.
    @Test func dieBeidenVerwendungenUnterscheidenSichWirklich() {
        #expect(
            allows(requiresHiddenControls: false, controlsVisible: true)
                != allows(requiresHiddenControls: true, controlsVisible: true)
        )
    }
}
