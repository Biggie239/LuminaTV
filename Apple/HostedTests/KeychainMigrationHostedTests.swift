import Foundation
import Security
import Testing
import IPTVPresence
import IPTVPresenceCloud
@testable import IPTVSync

/// **Die Wanderung der Bestandsdaten auf die neue Lesbarkeits-Stufe** (B-746, PR 2).
///
/// **Warum app-gehostet.** Hier wird eine echte Keychain angefasst; im Paket-Testbündel scheitert
/// jeder Zugriff mit -34018, und die Tests würden still übersprungen statt zu laufen (B-705). Die
/// reine Einordnung der Lesefehler steht deshalb weiterhin im Paket, dieser Teil hier nicht.
///
/// **Diese Datei beantwortet die Frage, die der Architekturplan offen gelassen hat:** Lässt sich
/// `kSecAttrAccessible` per `SecItemUpdate` ändern, **ohne** den Wert erneut mitzuliefern? Wäre die
/// Antwort nein, müsste die Wanderung das Secret lesen und mitschreiben — ein anderer Zuschnitt mit
/// einem anderen Risiko. Statt das zu vermuten, steht es hier als Test.
@Suite struct KeychainMigrationHostedTests {

    /// **Ein eigener Service JE TEST**.
    ///
    /// Nicht der Produktions-Service: Diese Tests laufen auf einem Gerät, auf dem echte
    /// Zugangsdaten liegen können, und eine Enumeration mit anschließendem Schreiben gehört nicht
    /// in fremde Daten.
    ///
    /// Und **nicht ein gemeinsamer** für alle: Swift Testing führt die Tests einer Suite parallel
    /// aus, und mehrere von ihnen leeren ihren Bereich vollständig. Mit einem geteilten Namen
    /// könnte das Aufräumen des einen das gerade angelegte Item des anderen entfernen — und
    /// ausgerechnet der zentrale Wanderungs-Nachweis wäre dann manchmal grün und manchmal nicht.
    /// Ein eindeutiger Name je Test isoliert wirklich, statt die Suite zu serialisieren und die
    /// Ursache nur zu verdecken.
    private func neuerService() -> String {
        "de.lokalwerk.iptv.credentials.migrationtests." + UUID().uuidString
    }

    /// Legt ein Item mit einer ausdrücklich ALTEN Stufe an — so sehen die Bestandsdaten aus.
    private func legeAltesItemAn(
        account: String, service: String, synchronizable: Bool = false,
        accessible: CFString = kSecAttrAccessibleWhenUnlocked
    ) throws {
        var add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data("bestandspasswort".utf8),
            kSecAttrAccessible as String: accessible
        ]
        if synchronizable { add[kSecAttrSynchronizable as String] = kCFBooleanTrue as Any }
        let status = SecItemAdd(add as CFDictionary, nil)
        try #require(status == errSecSuccess, "SecItemAdd lieferte \(status)")
    }

    /// Die Abfrage auf **eine bestimmte** Variante. `synchronizable: nil` heißt „egal" und ist der
    /// Regelfall; nur der Doppelvarianten-Test muss die beiden auseinanderhalten.
    private func abfrage(
        account: String, service: String, synchronizable: Bool?
    ) -> [String: Any] {
        var query = KeychainServiceWideDeletion.query(service: service)
        query[kSecAttrAccount as String] = account
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if let synchronizable {
            query[kSecAttrSynchronizable as String] = synchronizable
        }
        return query
    }

    private func stufe(
        of account: String, service: String, synchronizable: Bool? = nil
    ) -> String? {
        var query = abfrage(account: account, service: service, synchronizable: synchronizable)
        query[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let attributes = item as? [String: Any] else { return nil }
        return attributes[kSecAttrAccessible as String] as? String
    }

    private func wert(
        of account: String, service: String, synchronizable: Bool? = nil
    ) -> Data? {
        var query = abfrage(account: account, service: service, synchronizable: synchronizable)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    private func raeumeAuf(service: String) {
        SecItemDelete(KeychainServiceWideDeletion.query(service: service) as CFDictionary)
    }

    // MARK: - Die offene Frage aus dem Plan

    @Test func dieStufeLaesstSichOhneNeuschreibenDesWertesAendern() throws {
        let service = neuerService()
        defer { raeumeAuf(service: service) }
        let account = UUID().uuidString
        try legeAltesItemAn(account: account, service: service)
        #expect(stufe(of: account, service: service) == (kSecAttrAccessibleWhenUnlocked as String))

        let ergebnis = KeychainAccessibilityMigration.run(service: service)

        #expect(ergebnis.failure == nil)
        #expect(ergebnis.inspected == 1)
        #expect(ergebnis.migrated == 1)
        #expect(ergebnis.failedItems == 0)
        #expect(stufe(of: account, service: service) == KeychainAccessibilityMigration.deviceOnlyTarget)
        // **Der Wert ist unangetastet geblieben** — das ist die eigentliche Zusage dieser
        // Wanderung. Ein Delete+Add hätte hier ein Fenster ohne Secret gehabt.
        #expect(wert(of: account, service: service) == Data("bestandspasswort".utf8))
    }

    @Test func einZweiterLaufAendertNichtsMehr() throws {
        let service = neuerService()
        defer { raeumeAuf(service: service) }
        let account = UUID().uuidString
        try legeAltesItemAn(account: account, service: service)

        _ = KeychainAccessibilityMigration.run(service: service)
        let zweiter = KeychainAccessibilityMigration.run(service: service)

        // Idempotent: gesehen ja, angefasst nein.
        #expect(zweiter.inspected == 1)
        #expect(zweiter.migrated == 0)
        #expect(zweiter.failedItems == 0)
        #expect(stufe(of: account, service: service) == KeychainAccessibilityMigration.deviceOnlyTarget)
    }

    @Test func einGeraetelokalesItemAufDerBackupStufeWirdGeraetegebunden() throws {
        // **B-950, der Bestandsfall.** Bis zu diesem Fix hob die Wanderung auch gerätelokale Items auf
        // `…AfterFirstUnlock` — die Stufe, mit der ein verschlüsseltes Backup sie auf ein anderes Gerät
        // trägt (etwa die Geräte-Kennung der Präsenz). Genau so liegen sie heute auf den Geräten. Der
        // nächste Start muss sie auf `…ThisDeviceOnly` setzen, ohne den Wert anzufassen; ein
        // synchronisiertes Item auf `…AfterFirstUnlock` bleibt dagegen, wo es ist.
        let service = neuerService()
        defer { raeumeAuf(service: service) }
        let lokal = UUID().uuidString
        let synchron = UUID().uuidString
        for (account, sync) in [(lokal, false), (synchron, true)] {
            try legeAltesItemAn(
                account: account, service: service, synchronizable: sync,
                accessible: kSecAttrAccessibleAfterFirstUnlock
            )
        }

        let ergebnis = KeychainAccessibilityMigration.run(service: service)

        #expect(ergebnis.inspected == 2)
        #expect(ergebnis.migrated == 1)
        #expect(ergebnis.failedItems == 0)
        #expect(stufe(of: lokal, service: service) == KeychainAccessibilityMigration.deviceOnlyTarget)
        #expect(stufe(of: synchron, service: service) == KeychainAccessibilityMigration.target)
        #expect(wert(of: lokal, service: service) == Data("bestandspasswort".utf8))
        // Idempotent: Ein zweiter Start hebt das gerätelokale Item nicht wieder an.
        let zweiter = KeychainAccessibilityMigration.run(service: service)
        #expect(zweiter.migrated == 0)
        #expect(stufe(of: lokal, service: service) == KeychainAccessibilityMigration.deviceOnlyTarget)
    }

    @Test func einSynchronisiertesSecretBehaeltDieSynchronisierbareStufe() throws {
        // Gegenprobe zu B-950 am echten Speicher: Der iOS-Regelfall (synchronisierte Playlist-Zugänge)
        // bleibt auf der Stufe, die die iCloud-Keychain trägt.
        let store = KeychainCredentialStore(synchronizable: true)
        let ref = UUID()
        defer { store.delete(credentialRef: ref) }
        try store.save(credentialRef: ref, secret: Data("frisch".utf8))

        #expect(
            stufe(of: ref.uuidString, service: KeychainServiceWideDeletion.productionService, synchronizable: true)
                == KeychainAccessibilityMigration.target
        )
    }

    @Test func dieGeraeteKennungDerPraesenzBleibtAufDiesemGeraet() throws {
        // **B-950, der eigentliche Anlass.** Kennung, Schlüssel und Revision des Geräteabgleichs sind
        // gerätelokal. Auf der backup-fähigen Stufe trüge ein aus dem Backup eingerichtetes iPhone die
        // Kennung des alten — zwei Geräte mit derselben Kennung. Neu geschrieben tragen alle drei
        // `…ThisDeviceOnly`; ein Bestandsitem auf `…AfterFirstUnlock` wird beim nächsten Schreiben
        // mitgezogen, und die Wanderung des Starts hebt nichts wieder an.
        let service = neuerService()
        defer { raeumeAuf(service: service) }
        try legeAltesItemAn(
            account: PresenceIdentityAccount.key, service: service, accessible: kSecAttrAccessibleAfterFirstUnlock
        )
        // Vorbedingung belegen: Das Bestandsitem liegt wirklich auf der backup-fähigen Stufe.
        try #require(stufe(of: PresenceIdentityAccount.key, service: service) == KeychainAccessibilityMigration.target)
        let store = KeychainPresenceIdentityStore(service: service)
        let id = PresenceDeviceID()

        try store.saveDeviceID(id)
        try store.saveKey(Data(repeating: 7, count: 32))
        try store.saveRevision(3)

        for account in PresenceIdentityAccount.all {
            #expect(stufe(of: account, service: service) == KeychainAccessibilityMigration.deviceOnlyTarget)
        }
        #expect(try store.loadDeviceID() == id)
        #expect(try store.loadKey() == Data(repeating: 7, count: 32))
        #expect(KeychainAccessibilityMigration.run(service: service).migrated == 0)
    }

    @Test func einLeererServiceIstKeinFehler() {
        let service = neuerService()
        defer { raeumeAuf(service: service) }
        let ergebnis = KeychainAccessibilityMigration.run(service: service)
        #expect(ergebnis.failure == nil)
        #expect(ergebnis.inspected == 0)
        #expect(ergebnis.migrated == 0)
    }

    @Test func auchDieSynchronisierbareVarianteWandert() throws {
        // Der Regelfall auf iOS: Die Zugangsdaten liegen synchronisierbar. Adressiert wird beim
        // Update mit dem Flag DIESES Items — ein Sammel-Update über `…Any` träfe im ungünstigen
        // Fall den falschen von zwei Einträgen derselben Referenz.
        let service = neuerService()
        defer { raeumeAuf(service: service) }
        let account = UUID().uuidString
        try legeAltesItemAn(account: account, service: service, synchronizable: true)

        let ergebnis = KeychainAccessibilityMigration.run(service: service)

        #expect(ergebnis.migrated == 1)
        #expect(stufe(of: account, service: service) == KeychainAccessibilityMigration.target)
    }

    @Test func beideVariantenDerselbenReferenzWandernGetrennt() throws {
        // Die Wanderung behauptet, den lokalen und den
        // synchronisierbaren Eintrag DERSELBEN Referenz je einzeln anzufassen — adressiert mit dem
        // Flag des jeweiligen Items statt mit `…Any`. Belegt war das bisher nur je für sich: ein
        // Test mit einem lokalen Item, einer mit einem synchronisierbaren. Der eigentlich
        // heikle Fall — beide gleichzeitig unter einem Konto — kam in keinem vor. Genau dort
        // träfe ein Sammel-Update den falschen von zweien, und niemand wüsste hinterher welchen.
        let service = neuerService()
        defer { raeumeAuf(service: service) }
        let account = UUID().uuidString
        try legeAltesItemAn(account: account, service: service, synchronizable: false)
        try legeAltesItemAn(account: account, service: service, synchronizable: true)

        let ergebnis = KeychainAccessibilityMigration.run(service: service)

        #expect(ergebnis.inspected == 2)
        #expect(ergebnis.migrated == 2)
        #expect(ergebnis.failedItems == 0)
        // Beide tragen die Zielstufe …
        #expect(
            stufe(of: account, service: service, synchronizable: false)
                == KeychainAccessibilityMigration.deviceOnlyTarget
        )
        #expect(
            stufe(of: account, service: service, synchronizable: true)
                == KeychainAccessibilityMigration.target
        )
        // … und beide haben ihren Wert behalten. Ohne diese zweite Hälfte bliebe offen, ob das
        // Update den einen Eintrag über den anderen geschrieben hat.
        #expect(
            wert(of: account, service: service, synchronizable: false)
                == Data("bestandspasswort".utf8)
        )
        #expect(
            wert(of: account, service: service, synchronizable: true)
                == Data("bestandspasswort".utf8)
        )
    }

    // MARK: - Die Falle, die den Fix in sein Gegenteil verkehrt hätte

    @Test func einBestandsitemMitAlterStufeBleibtAuffindbar() throws {
        // **Der wichtigste Test dieser Datei.** Stünde `kSecAttrAccessible` in `baseQuery`, wirkte
        // es dort als **Suchfilter** — und `load` fände jedes Item mit alter Stufe nicht mehr. Der
        // Fix erzeugte damit exakt den Fehler, den er beheben soll, und zwar für alle
        // Bestandsnutzer gleichzeitig. Dieser Test hält die Trennung fest.
        let store = KeychainCredentialStore(synchronizable: false)
        let ref = UUID()
        defer { store.delete(credentialRef: ref) }
        try legeAltesItemAn(
            account: ref.uuidString, service: KeychainServiceWideDeletion.productionService
        )

        #expect(try store.load(credentialRef: ref) == Data("bestandspasswort".utf8))
    }

    @Test func einFrischGespeichertesSecretTraegtDieStufeSofort() throws {
        // Die zweite Hälfte der Abdeckung: Was ohnehin neu geschrieben wird, wandert nebenbei.
        let store = KeychainCredentialStore(synchronizable: false)
        let ref = UUID()
        defer { store.delete(credentialRef: ref) }
        try store.save(credentialRef: ref, secret: Data("frisch".utf8))

        #expect(
            stufe(of: ref.uuidString, service: KeychainServiceWideDeletion.productionService)
                == KeychainAccessibilityMigration.deviceOnlyTarget
        )
    }

    @Test func einUeberschriebenesSecretWandertEbenfalls() throws {
        // Der Update-Zweig von `save`, nicht der Add-Zweig: Ein Bestandsitem mit alter Stufe, das
        // die Nutzerin ohnehin neu eingibt, muss dabei mitwandern — sonst bliebe ausgerechnet der
        // Fall zurück, in dem jemand sein Passwort gerade korrigiert hat.
        let store = KeychainCredentialStore(synchronizable: false)
        let ref = UUID()
        defer { store.delete(credentialRef: ref) }
        try legeAltesItemAn(
            account: ref.uuidString, service: KeychainServiceWideDeletion.productionService
        )

        try store.save(credentialRef: ref, secret: Data("neues-passwort".utf8))

        #expect(try store.load(credentialRef: ref) == Data("neues-passwort".utf8))
        #expect(
            stufe(of: ref.uuidString, service: KeychainServiceWideDeletion.productionService)
                == KeychainAccessibilityMigration.deviceOnlyTarget
        )
    }
}
