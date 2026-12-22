import Foundation

/// Die Reset-Schritte in der Reihenfolge, in der sie laufen müssen (B-728, erweitert in B-743).
///
/// Die Folge ist eine reine Funktion von `AppResetPlan` — ohne Store, ohne Datei, ohne
/// Schlüsselbund. So bleibt sie testbar, und ein Absturz ändert nichts an der Reihenfolge.
///
/// **Die Rohwerte sind ein Vertrag.** Sie stehen im Marker auf der Platte; ein umbenannter Fall
/// macht den Fortschritt eines Nutzers unlesbar, der beim Update mitten im Reset steckt.
public enum AppResetStep: String, Codable, Sendable, CaseIterable, Equatable {
    // --- B-803: ausschließlich gerätelokaler Reset ---

    /// Schreibt die gerätelokale Sync-Sperre als ersten, absturzsicheren Schritt.
    case disableCloudSync
    /// Löscht nur nicht synchronisierbare Zugangsdaten dieses Geräts.
    case deleteLocalKeychain
    /// Leert die Einstellungs-Domain und stellt die Sync-Sperre anschließend wieder her.
    case deleteUserDefaultsKeepingSyncDisabled
    /// Verwirft die lokalen SwiftData-Stores, ohne objektweise Cloud-Löschungen zu erzeugen.
    case eraseLocalStores

    case deleteSynced
    case deleteLocal
    case deleteFiles
    case deleteKeychain
    case deleteUserDefaults
    /// Wiederholt die beiden Löschläufe, bevor der Marker fällt.
    ///
    /// **Warum es diesen Schritt gibt.** Zwischen der Sperrprüfung eines Schreib-Trichters
    /// und seinem `save()` kann die Sperre zufallen; ein Schreibvorgang, der die Prüfung
    /// gerade passiert hatte, landet dann trotzdem. Statt dieses Fenster zu behaupten,
    /// wird es hier zur Nachbedingung: Was während des Resets doch noch angelegt wurde,
    /// ist weg, bevor der Fortschritt gelöscht wird. Auf leeren Tabellen kostet das
    /// eine Abfrage je Typ.
    case sweep

    // --- B-743 ---

    /// Schreibt die Nachricht an die anderen Geräte. **Nur im eigenen Lauf**, und dort als
    /// letzter Schritt: „Aufgeben" muss heißen, dass anderswo nichts passiert ist (Entscheid 6).
    case broadcast

    /// Nur der **Katalog**-Teil der lokalen Tabellen — ohne Downloads.
    ///
    /// Die Aufräum-Variante eines ferngesteuerten Resets lässt Downloads stehen; `deleteLocal`
    /// löscht beide Partitionen und ist deshalb hier nicht verwendbar.
    case deleteCatalogCaches

    /// Nur der **Poster-Cache** im Dateisystem — ohne die Downloads-Wurzel.
    case deleteCatalogFiles

    /// Verwaiste Zugänge im Credentials-Schlüsselbund — **ohne** den TMDB-Eintrag.
    ///
    /// Nach `deleteSynced` sind alle Quellen weg, also sind alle Quell-Refs verwaist. Der
    /// TMDB-Schlüssel ist quellenunabhängig und zählt zu den allgemeinen Einstellungen, die die
    /// Aufräum-Variante erhält (Entscheid 4).
    case deleteOrphanedKeychain

    /// Nur die **quellenbezogenen** Einstellungen — nicht die ganze Domain.
    case deleteSourceScopedDefaults

    // --- B-860 ---

    /// Löscht die CloudKit-Zone `Presence` (Gerätepräsenz und gemeinsamer Schlüssel, ADR 0008).
    /// **Nur im eigenen Cloud-Lauf**, direkt vor `.broadcast`: Die Zone ist kein lokaler Bestand,
    /// den die Zählung des Nachfegens kennt, und der Broadcast bleibt der letzte Schritt. Eine
    /// nicht vorhandene Zone zählt als Erfolg; ohne verdrahteten Port ist der Schritt ein No-op.
    case deletePresenceZone

    // --- B-876 ---

    /// Löscht Jugendschutz-PIN, Fehlversuchszähler und Sperrliste dieses Geräts (ADR 0010).
    /// **Nur im eigenen Lauf** (`.ownLocal`, `.own`), und dort als **letzter Löschschritt**:
    /// Die PIN fällt erst, wenn Zugangsdaten und Stores dieses Geräts weg sind — sonst öffnete
    /// „Aufgeben" mitten im Lauf die Inhalte ohne PIN. Ferngesteuerte Läufe lassen sie stehen.
    /// Im Cloud-Lauf steht er vor `.broadcast`, weil der Broadcast der letzte Schritt bleibt
    /// (Entscheid 6). Ohne verdrahteten Port ist der Schritt ein No-op.
    case deleteParentalControl
}

/// Wofür ein Lauf läuft (B-743).
///
/// Steht im Marker, damit ein Absturz mitten im Lauf beim nächsten Start mit dem **richtigen**
/// Plan und der richtigen Nummer fortgesetzt wird. Additives Codable-Feld: Ein Altmarker ohne
/// Scope liest als `nil` und läuft die Alt-Folge.
public enum AppResetScope: Sendable, Equatable, Codable {
    /// B-803: Nur dieses Gerät leeren. iCloud-Bestand und andere Geräte bleiben unberührt.
    case ownLocal
    /// Der Nutzer hat auf diesem Gerät zurückgesetzt. Nur dieser Scope broadcastet.
    /// `broadcastWipesDeviceState` ist die Stellung des Schalters „Andere Geräte vollständig
    /// zurücksetzen" (nach ausdrücklicher Cloud-Auswahl, ab Werk aus, merkt sich nichts).
    case own(broadcastWipesDeviceState: Bool)
    /// Ferngesteuert, volle Wirkung: dieselbe Folge wie der eigene Reset, aber **ohne**
    /// Broadcast — ein ferngesteuerter Lauf erzeugt nie eine neue Nachricht, sonst entstünde
    /// eine Kaskade.
    case remoteFull(number: Int)
    /// Ferngesteuert, aufräumende Wirkung: Katalog, Poster, quellenbezogene Einstellungen und
    /// verwaiste Zugänge. Downloads und allgemeine Einstellungen bleiben.
    case remoteCleanup(number: Int)

    /// Die Nummer, auf die der Cursor am Ende springt — `nil` beim eigenen Lauf, der seine
    /// Nummer erst im Broadcast-Schritt vergibt.
    public var remoteNumber: Int? {
        switch self {
        case .ownLocal, .own: nil
        case .remoteFull(let number), .remoteCleanup(let number): number
        }
    }
}

public enum AppResetPlan: Sendable {
    /// Die Folge vor B-743 — und weiterhin die Folge eines **Altmarkers ohne Scope**.
    ///
    /// Ein Nutzer, der beim Update mitten im Reset steckt, hat den Schalter nie gesehen; für ihn
    /// eine Nachricht an andere Geräte zu erfinden wäre eine Zusage größer als sein Auftrag.
    public static let legacySteps: [AppResetStep] = [
        .deleteSynced, .deleteLocal, .deleteFiles, .deleteKeychain, .deleteUserDefaults, .sweep
    ]

    /// Rückwärtskompatibler Name. Aufrufer ohne Scope bekommen die Alt-Folge.
    public static var steps: [AppResetStep] { legacySteps }

    public static func steps(for scope: AppResetScope?) -> [AppResetStep] {
        switch scope {
        case .none:
            legacySteps
        case .ownLocal:
            [
                .disableCloudSync,
                .deleteFiles,
                .deleteLocalKeychain,
                .deleteUserDefaultsKeepingSyncDisabled,
                .eraseLocalStores,
                // B-876: zuletzt — die PIN fällt erst, wenn alles andere dieses Geräts weg ist.
                .deleteParentalControl
            ]
        case .own:
            // Die Präsenz-Zone vor dem Broadcast: Er bleibt der letzte Schritt (Entscheid 6),
            // und „Aufgeben" an der Zonenlöschung soll heißen, dass anderswo nichts passiert ist.
            // B-876: Die PIN fällt nach dem Nachfegen und der Zonenlöschung, aber vor dem
            // Broadcast, der der letzte Schritt bleibt.
            legacySteps + [.deletePresenceZone, .deleteParentalControl, .broadcast]
        case .remoteFull:
            legacySteps
        case .remoteCleanup:
            [
                // Konvergenz: Das erneute Löschen bereits serverseitig gelöschter Zeilen ist
                // unschädlich und fängt den Fall ab, dass der Spiegel noch nicht durch ist.
                .deleteSynced,
                .deleteCatalogCaches,
                .deleteCatalogFiles,
                .deleteOrphanedKeychain,
                .deleteSourceScopedDefaults,
                .sweep
            ]
        }
    }

    /// Was nach einem bereits abgeschlossenen Schritt noch aussteht.
    /// `nil` heißt: noch nichts abgeschlossen, also die ganze Folge.
    public static func remaining(
        after completed: AppResetStep?, scope: AppResetScope? = nil
    ) -> [AppResetStep] {
        let folge = steps(for: scope)
        guard let completed, let index = folge.firstIndex(of: completed) else {
            return folge
        }
        return Array(folge[(index + 1)...])
    }

    public static func next(
        after completed: AppResetStep?, scope: AppResetScope? = nil
    ) -> AppResetStep? {
        remaining(after: completed, scope: scope).first
    }
}
