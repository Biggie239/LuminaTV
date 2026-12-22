import Foundation
import IPTVModels

/// **Das eigene Tor des Nachstempelns** (B-908 P7-3a-1, Plan §31.2 Grundsatz 6, Nutzerentscheid E43): Das Nachstempeln
/// gibt alten Zeilen ihre Kennung nach. Ein Stempel ist nicht rückholbar (Grenze 7); deshalb hat es neben dem Schreib-Tor
/// (`TitleGroupingReleaseGate`) ein eigenes Tor, das erst nach dem Mischtest G3 öffnet. Die Freischaltung (P7-5b) öffnete
/// Lesen, Abspiel-Stempel und Titel-Stern, dieses Tor öffnete erst P7-6.
///
/// Rangfolge: `testOverride` ?? Debug-Öffner ?? `buildIsOpen`. Nachstempeln läuft nur, wenn **alle drei** offen sind:
/// Schreib-Tor, dieses Tor und der Nutzerschalter (`TitleGroupingUserSetting`, E42).
public enum TitleStampingReleaseGate {
    /// Der Build-Wert. Seit P7-6 `true`; Rückweg: `false` samt umgestelltem Wächter-Test und neu ausgeliefertem Build (Rollout-Liste). Wächter-Test: `TitleStampingReleaseGateTests`.
    public static let buildIsOpen = true

    /// Testnaht (Muster `TitleGroupingReleaseGate.testOverride`): Nur Tests binden sie. Produktionscode setzt sie nie.
    @TaskLocal public static var testOverride: Bool?

    public static var isOpen: Bool {
        if let testOverride { return testOverride }
        #if DEBUG
        return debugOpened ?? buildIsOpen
        #else
        return buildIsOpen
        #endif
    }
}

#if DEBUG
/// **Der Debug-Öffner** (nur Debug-Builds): Startargument `-debugTitleStampingGate YES`, **einmal je Prozess festgehalten**.
///
/// - Ein **Ja** wirkt nur, solange der Debug-Schreib-Öffner (`-debugTitleGroupingWriteGate YES`) das Schreib-Tor öffnet.
///   Das ist zugleich der Umgebungsnachweis (CloudKit-Umgebung Development, B12): `CloudKitSigningEvidence` ist modulintern
///   in `IPTVModels`, dort öffnet der Schreib-Öffner nur mit Nachweis. Hier wird nichts nachgelesen und keine zweite Regel
///   gebaut; öffnet das Schreib-Tor aus anderem Grund (Build-Wert, Testnaht), gilt das Ja **nicht** — die sichere Richtung.
/// - Ein **Nein** gilt immer.
extension TitleStampingReleaseGate {
    static let debugKey = "debugTitleStampingGate"

    /// Der festgehaltene Wert (`nil` = nicht gesetzt).
    private static let debugRawValue: Bool? = {
        guard UserDefaults.standard.object(forKey: debugKey) != nil else { return nil }
        return UserDefaults.standard.bool(forKey: debugKey)
    }()

    /// Die Entscheidung (rein): Ja nur mit bewiesenem Umgebungsnachweis, Nein immer, sonst `nil`.
    static func resolveDebug(raw: Bool?, evidenceProven: Bool) -> Bool? {
        guard let raw else { return nil }
        guard raw else { return false }
        return evidenceProven ? true : nil
    }

    fileprivate static var debugOpened: Bool? {
        // Der Schreib-Öffner ist aktiv, wenn das Tor offen ist, ohne dass Testnaht oder Build-Wert es öffnen.
        let writeOpenerActive = TitleGroupingReleaseGate.isOpen && !TitleGroupingReleaseGate.isOpenWithoutDebug
        return resolveDebug(raw: debugRawValue, evidenceProven: writeOpenerActive)
    }
}
#endif
