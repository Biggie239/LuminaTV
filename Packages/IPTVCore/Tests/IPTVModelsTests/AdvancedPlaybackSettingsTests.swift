import Testing
@testable import IPTVModels

/// B-785: Die beiden erweiterten Wiedergabe-Regler als PRODUKTBEGRIFFE — Werkseinstellung und
/// Rohwert-Robustheit. Was sie im Player bewirken, prueft `VLCPlaybackConfigurationHostedTests`
/// in der App-Schicht: Dieses Paket kennt bewusst keine VLC-Option.
@Suite struct AdvancedPlaybackSettingsTests {
    /// Der Werkszustand ist VLCs Vorgabe, nicht ein von uns gewaehlter Wert. Wer nichts umstellt,
    /// bekommt exakt die Wiedergabe, die er vorher hatte.
    @Test func werkseinstellungIstVLCsVorgabe() {
        #expect(HardwareDecodingSetting.default == .automatic)
        #expect(DeinterlaceSetting.default == .automatic)
    }

    /// Traegt den Fallback `?? .default` an den Lesestellen: Ein Rohwert aus einer aelteren oder
    /// neueren Fassung darf keine Einstellung erzeugen, die es nicht gibt.
    @Test func unbekannterRohwertErgibtNil() {
        #expect(HardwareDecodingSetting(rawValue: "turbo") == nil)
        #expect(DeinterlaceSetting(rawValue: "turbo") == nil)
    }

    /// Die Reihenfolge ist die Reihenfolge in der Oberflaeche; die Vorgabe steht vorn.
    @Test func reihenfolgeStelltDieVorgabeNachVorn() {
        #expect(HardwareDecodingSetting.allCases == [.automatic, .disabled])
        #expect(DeinterlaceSetting.allCases == [.automatic, .alwaysOn, .alwaysOff])
    }
}
