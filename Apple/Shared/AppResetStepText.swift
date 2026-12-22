import SwiftUI
import IPTVSync

/// Alltagssprachliche Beschriftung je Reset-Schritt (B-728, Plan 3.5) — EINE Pflegestelle für die
/// Fortschrittsanzeige des Vollbilds.
enum AppResetStepText {
    static func label(for step: AppResetStep) -> LocalizedStringKey {
        localResetLabel(for: step) ?? fullResetLabel(for: step) ?? scopedResetLabel(for: step)
    }

    private static func localResetLabel(for step: AppResetStep) -> LocalizedStringKey? {
        switch step {
        case .disableCloudSync: "iCloud-Abgleich wird auf diesem Gerät ausgeschaltet"
        case .deleteLocalKeychain: "Lokale Zugänge werden gelöscht"
        case .deleteUserDefaultsKeepingSyncDisabled: "Lokale Einstellungen werden gelöscht"
        case .eraseLocalStores: "Lokaler Datenbestand wird geleert"
        default: nil
        }
    }

    /// Die Schritte des eigenen und des vollen ferngesteuerten Laufs.
    ///
    /// Bewusst als zweite Funktion und nicht als ein langer `switch`: Elf Fälle in einem Zweig
    /// reißen die Komplexitätsgrenze des Projekts, und die beiden Gruppen sind ohnehin zwei
    /// Geschichten — „alles weg" und „nur der Quellen-Anteil weg".
    private static func fullResetLabel(for step: AppResetStep) -> LocalizedStringKey? {
        switch step {
        case .deleteSynced: "Synchronisierte Daten werden gelöscht"
        case .deleteLocal: "Lokale Daten werden gelöscht"
        case .deleteFiles: "Dateien werden gelöscht"
        case .deleteKeychain: "Gespeicherte Zugänge werden gelöscht"
        case .deleteUserDefaults: "Einstellungen werden gelöscht"
        case .sweep: "Bestand wird abschließend geprüft"
        default: nil
        }
    }

    /// B-743: die Schritte des Aufräum-Wegs und der Broadcast.
    ///
    /// Bewusst schlichte Texte — die endgültige Wortwahl für den ferngesteuerten Ablauf gehört
    /// zur Oberfläche von PR 2. Hier steht nur, was gerade passiert.
    private static func scopedResetLabel(for step: AppResetStep) -> LocalizedStringKey {
        switch step {
        case .broadcast: "Andere Geräte werden benachrichtigt"
        case .deletePresenceZone: "Geräteabgleich in iCloud wird gelöscht"
        case .deleteParentalControl: "Jugendschutz wird zurückgesetzt"
        case .deleteCatalogCaches: "Katalog wird gelöscht"
        case .deleteCatalogFiles: "Plakate werden gelöscht"
        case .deleteOrphanedKeychain: "Verwaiste Zugänge werden gelöscht"
        case .deleteSourceScopedDefaults: "Quellenbezogene Einstellungen werden gelöscht"
        default: "Bestand wird abschließend geprüft"
        }
    }
}
