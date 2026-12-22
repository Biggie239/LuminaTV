import Foundation
import Security

/// **Zieht bereits abgelegte Zugangsdaten auf die neue Lesbarkeits-Stufe nach** (B-746, PR 2).
///
/// **Warum es sie überhaupt braucht.** Ein `kSecAttrAccessible` gilt nicht rückwirkend: Wer die
/// App seit Monaten benutzt, hat seine Zugangsdaten unter der alten Stufe liegen, und die
/// Neuschreibung in `KeychainCredentialStore.save` erreicht sie erst, wenn jemand das Passwort
/// ohnehin ändert. Ohne diese Wanderung bliebe B-746 für genau die Nutzer bestehen, die am
/// längsten dabei sind.
///
/// **Update statt Delete+Add — dieselbe Begründung wie an `save`.** Zu keinem Zeitpunkt darf ein
/// Item weg sein. Ein Delete+Add, das nach dem Löschen scheitert, hinterließe eine Quelle, die auf
/// eine Referenz ohne Secret zeigt; die Nutzerin müsste ihre Zugangsdaten neu eingeben, und der
/// Auslöser wäre ausgerechnet eine Verbesserung gewesen. Der Wert wird hier gar nicht angefasst.
///
/// **Kein persistierter Erledigt-Merker, mit Absicht.** Läuft die Wanderung, während das Gerät
/// gesperrt ist, gibt der Schlüsselbund nichts heraus — sie sieht dann null Items. Ein Häkchen
/// „erledigt" schriebe diesen Fehlschlag für immer fest, und der Nutzer bliebe auf der alten Stufe
/// sitzen, obwohl niemand je etwas migriert hat. Ohne Merker heilt der nächste Anlauf. Der Preis
/// ist ein Enumerations-Aufruf je Start; bei einer Handvoll Items ist das nichts.
///
/// **Idempotent durch „nur bei Abweichung".** Ein zweiter Lauf findet nichts mehr zu tun und
/// schreibt auch nichts.
///
/// **Das Service-Literal steht weiterhin an genau einer Stelle** — die Abfrage kommt aus
/// `KeychainServiceWideDeletion.query(service:)`, derselben, die der Reset benutzt. Zwei Kopien
/// desselben Namens sind die Fehlerklasse, gegen die jener Typ ausdrücklich gebaut wurde.
///
/// **Nicht betroffen:** `KeychainAppResetStateStore`. Er liegt in einem disjunkten Service, setzt
/// seine Stufe schon selbst und hat eine andere Anforderung — er muss eine App-Löschung überleben
/// und bleibt bewusst gerätelokal.
public enum KeychainAccessibilityMigration {

    /// Die Zielstufe **synchronisierbarer** Items: lesbar ab dem ersten Entsperren seit dem Einschalten.
    /// Gerätelokale Items tragen `deviceOnlyTarget` (B-950); die Wahl trifft `target(synchronizable:)`.
    ///
    /// **Die einzige Stufe, die beides kann** — bei gesperrtem Bildschirm lesbar **und**
    /// über die iCloud-Keychain synchronisierbar. Alle `…ThisDeviceOnly`-Varianten sind mit
    /// `kSecAttrSynchronizable` unvereinbar, und genau diese Synchronisierung ist die Zusage, mit
    /// der Quellen auf einem zweiten Gerät ankommen.
    ///
    /// Der Preis ist benannt und angenommen (Nutzerentscheid 2026-08-28): Zwischen dem ersten
    /// Entsperren nach dem Booten und dem nächsten Neustart sind die Secrets auch bei gesperrtem
    /// Bildschirm entschlüsselbar. Frisch gebootet bleibt alles zu.
    ///
    /// **Als `String` und nicht als `CFString`:** Swift 6 lässt einen globalen `CFString` nicht
    /// zu (nicht `Sendable`). Der Umweg über `@preconcurrency` oder `nonisolated(unsafe)` wäre
    /// eine Beruhigung des Compilers ohne Aussage; der Bridging-Typ trägt denselben Wert und ist
    /// für die SecItem-Wörterbücher gleichwertig.
    static let target = kSecAttrAccessibleAfterFirstUnlock as String

    /// Was ein Lauf vorgefunden und getan hat — für die Diagnose und für die Tests.
    ///
    /// `failure` trägt den Status des **Enumerations**-Aufrufs. Ein einzelnes Item, das sich nicht
    /// aktualisieren lässt, hält den Lauf nicht an: Die übrigen sollen trotzdem wandern, und der
    /// nächste Start versucht es erneut.
    public struct Outcome: Equatable, Sendable {
        public let inspected: Int
        public let migrated: Int
        public let failedItems: Int
        public let failure: OSStatus?

        public var didAnything: Bool { migrated > 0 }
    }

    /// Führt die Wanderung aus. **Wirft nicht** — sie ist eine Verbesserung, kein Vertrag: Ein
    /// gescheiterter Lauf darf den App-Start nicht anhalten, und der nächste holt ihn nach.
    @discardableResult
    public static func run(
        service: String = KeychainServiceWideDeletion.productionService
    ) -> Outcome {
        var query = KeychainServiceWideDeletion.query(service: service)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return Outcome(inspected: 0, migrated: 0, failedItems: 0, failure: nil)
        }
        guard status == errSecSuccess, let rows = item as? [[String: Any]] else {
            return Outcome(inspected: 0, migrated: 0, failedItems: 0, failure: status)
        }

        var migrated = 0
        var failed = 0
        for row in rows where shouldMigrate(row) {
            if update(row, service: service) { migrated += 1 } else { failed += 1 }
        }
        return Outcome(
            inspected: rows.count, migrated: migrated, failedItems: failed, failure: nil
        )
    }

    /// **Die Stufe gerätelokaler Items** (B-950): lesbar ab dem ersten Entsperren, aber nur auf diesem
    /// Gerät. Ein `…ThisDeviceOnly`-Item reist nicht über ein verschlüsseltes Backup auf ein anderes
    /// Gerät. Für alles, was ohnehin nicht über die iCloud-Keychain synchronisiert wird, ist das die
    /// richtige Zusage: Geräte-Kennung und Schlüssel der Präsenz, EPG-Vermerke, gerätelokale
    /// EPG-Fassungen und Kopf-Adressen, der zentral geholte Metadaten-Schlüssel, auf dem Apple TV
    /// außerdem Playlist-Zugänge und MDBList-Schlüssel.
    static let deviceOnlyTarget = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String

    /// **Die eine Regel, aus der jede Stufe des Dienstes folgt** (B-950, als Klasse statt Namensliste):
    /// synchronisierbar → `target`, gerätelokal → `deviceOnlyTarget`. Die beiden Hälften schließen
    /// sich ohnehin aus: `…ThisDeviceOnly` ist mit `kSecAttrSynchronizable` unvereinbar, und ein
    /// gerätelokales Item auf der backup-fähigen Stufe widerspräche seinem Zweck. Jeder Schreiber im
    /// Dienst setzt die Stufe über diese Funktion; die Wanderung beim Start prüft gegen dieselbe.
    /// **Der einzige öffentliche Einstieg**: Die beiden Konstanten bleiben intern, damit
    /// ein künftiger Schreiber in einem anderen Modul nicht versehentlich die backup-fähige Stufe greift.
    public static func target(synchronizable: Bool) -> String {
        synchronizable ? target : deviceOnlyTarget
    }

    /// Das Synchronizable-Flag einer Ergebniszeile. Fehlt die Angabe, gilt das Item als gerätelokal —
    /// so legt der Schlüsselbund es an, wenn niemand etwas anderes sagt.
    static func isSynchronizable(_ row: [String: Any]) -> Bool {
        (row[kSecAttrSynchronizable as String] as? Bool) ?? false
    }

    /// Die Stufe, die dieses Item tragen soll.
    static func expectedLevel(_ row: [String: Any]) -> String {
        target(synchronizable: isSynchronizable(row))
    }

    /// Die Entscheidung der Wanderung je Item: Trägt es eine andere als die für sein Flag gültige Stufe?
    ///
    /// Ein Item **ohne** Angabe zählt als migrationsbedürftig: Genau so sehen die Bestandsdaten
    /// aus, um die es geht.
    ///
    /// **B-950:** Bis hierher kannte die Wanderung nur `target` und hob damit auch gerätelokale Items
    /// auf die backup-fähige Stufe (ausgenommen waren nur die Kopf-Adressen per Namensliste). Jetzt
    /// folgt die Zielstufe dem Flag des Items; eine Namensliste gibt es nicht mehr, und ein künftiges
    /// gerätelokales Konto ist ohne Zutun richtig eingeordnet.
    static func shouldMigrate(_ row: [String: Any]) -> Bool {
        (row[kSecAttrAccessible as String] as? String) != expectedLevel(row)
    }

    /// Setzt die Stufe eines einzelnen Items. `false` heißt: dieses eine ist liegengeblieben.
    ///
    /// **Adressiert wird mit dem Synchronizable-Flag DIESES Items**, nicht mit `…Any`. Ein
    /// Sammel-Update über beide Varianten träfe im ungünstigen Fall zwei verschiedene Einträge
    /// derselben Referenz — die lokale und die synchronisierte —, und welcher davon gemeint war,
    /// wüsste hinterher niemand mehr.
    private static func update(_ row: [String: Any], service: String) -> Bool {
        guard let account = row[kSecAttrAccount as String] as? String else { return false }
        var pinned = KeychainServiceWideDeletion.query(service: service)
        pinned[kSecAttrAccount as String] = account
        pinned[kSecAttrSynchronizable as String] = isSynchronizable(row)
        let changed = SecItemUpdate(
            pinned as CFDictionary, [kSecAttrAccessible as String: expectedLevel(row)] as CFDictionary
        )
        return changed == errSecSuccess
    }
}
