import Foundation
import Security
import IPTVModels

// `Equatable` seit B-746: Die Einordnung der Lesefehler ist eine reine Funktion, und ein Test
// darf ihr Ergebnis direkt vergleichen, statt es über einen Umweg zu erschnüffeln.
public enum KeychainCredentialStoreError: Error, Sendable, Equatable {
    case saveFailed(OSStatus)
    /// Der Schlüsselbund hat **beantwortet**, dass es dieses Item nicht gibt. Endgültig.
    case notFound
    /// Das Item war da, sein Wert ist aber keine Nutzlast. Ebenfalls endgültig — ein zweiter
    /// Versuch fände dieselben Bytes vor.
    case decodeFailed
    /// **Der Schlüsselbund war vorübergehend nicht zu lesen** (B-746). Keine Aussage darüber, ob
    /// das Item existiert — nur, dass gerade niemand nachsehen konnte. Ein späterer Versuch kann
    /// gelingen.
    ///
    /// Der Status reist als Nutzlast mit, damit ein Aufrufer ihn protokollieren kann; er trägt
    /// keine Adresse und kein Secret (ADR 0002).
    case unavailable(OSStatus)
    /// **Dauerhaft nicht zu lesen** (B-746). Ein späterer Versuch fände dieselbe Lage
    /// vor — etwa ein beschädigtes Item oder eine fehlende Berechtigung. Muss sichtbar scheitern
    /// statt still wiederholt zu werden.
    case readFailed(OSStatus)
}

/// **Wie eine erfolglose Keychain-Abfrage einzuordnen ist** (B-746).
///
/// **Warum diese Einordnung eine eigene, reine Funktion ist.** Sie entscheidet, ob ein Download
/// später erneut anläuft oder sichtbar scheitert — und sie ist die einzige Stelle im Haus, die
/// `OSStatus`-Wissen tragen darf. Alles darüber fragt nur noch „wiederholbar oder endgültig?".
/// Als reine Funktion ist sie außerdem ohne echte Keychain prüfbar; die gehosteten Tests aus
/// B-705 braucht sie nicht.
///
/// **Die Liste ist bewusst positiv, nicht negativ.** Die erste Fassung dieses PRs drehte es um —
/// alles außer „nicht gefunden" galt als vorübergehend — und hätte damit auch dauerhafte Zustände
/// wie ein beschädigtes Item oder eine fehlende Berechtigung in eine stille Endlos-Wiederholung
/// geschickt, ohne der Nutzerin je einen Fehler zu zeigen. Wer eine Ausnahme hinzufügt, muss
/// belegen können, dass sie von selbst vergeht.
///
/// **Am Gerät belegt (2026-08-28, 20:08:36):** Ein gesperrtes iPhone liefert `-25308`, also
/// `errSecInteractionNotAllowed` — genau den einen Eintrag der Liste. Die Zeile blieb dabei am
/// Leben, 30 Sekunden später kam derselbe Status erneut, und fünf Sekunden nach dem Entsperren
/// lief der Download von allein an. Vorher war das Apples Dokumentation; jetzt ist es gemessen.
/// Der Status steht weiterhin im Protokoll (`dl-noStart outcome=credentialsUnreadable:<status>`) —
/// er ist der Beleg, den jede künftige Erweiterung dieser Liste mitbringen muss.
enum KeychainReadClassification {

    /// Vorübergehend — und damit wiederholbar. **Genau ein Eintrag.**
    ///
    /// `errSecInteractionNotAllowed` heißt: Das Gerät ist gesperrt, die geschützten Daten sind
    /// nicht entschlüsselbar. Dieser Zustand vergeht mit dem nächsten Entsperren, ohne dass jemand
    /// eingreifen müsste — und nur das rechtfertigt eine unbegrenzte Wiederholung.
    ///
    /// **`errSecNotAvailable` stand hier und ist wieder rausgeflogen** (PR #419).
    /// Die Begründung war „derselbe Grund, nur früher im Ablauf" — eine Annahme, kein Beleg.
    /// Apples Header sagt etwas anderes: „kein Schlüsselbund verfügbar; ein Neustart kann nötig
    /// sein." Ein Neustart ist kein Abklingen von selbst, und die Zeile hätte in genau der stillen
    /// Endlos-Wiederholung gewartet, gegen die diese Liste angetreten ist — nur in engerer Form.
    /// Der Status gilt deshalb bis auf Weiteres als dauerhaft und scheitert sichtbar.
    ///
    /// **Wer ihn zurückholen will, braucht einen Gerätebefund**, keine Plausibilität: Der Status
    /// steht seit diesem PR in `dl-noStart`, ein Lauf mit gesperrtem Gerät nennt ihn also beim
    /// Namen. Das ist auch der einzige ehrliche Weg, die verbleibende Unsicherheit aufzulösen —
    /// sollte ein gesperrtes iPhone wider Erwarten `errSecNotAvailable` liefern, greift dieser Fix
    /// nicht, und das Protokoll sagt es beim ersten Versuch.
    static func isTemporary(_ status: OSStatus) -> Bool {
        status == errSecInteractionNotAllowed
    }

    /// Der Fehler, der zu diesem Status gehört. `errSecItemNotFound` ist die einzige **Auskunft
    /// über das Item** und bleibt davon unberührt.
    static func failure(for status: OSStatus) -> KeychainCredentialStoreError {
        if status == errSecItemNotFound { return .notFound }
        return isTemporary(status) ? .unavailable(status) : .readFailed(status)
    }
}

/// Phase 0 spike: iCloud Keychain credential storage keyed by credentialRef UUID.
public struct KeychainCredentialStore: CredentialStoring {
    /// **Ein Literal, eine Stelle.** Der Reset leert genau diesen Service
    /// (`KeychainServiceWideDeletion`). Stünde der Name hier ein zweites Mal, löschte ein
    /// Auseinanderlaufen der beiden Kopien lautlos nichts — und die Zugänge blieben nach einem
    /// scheinbar erfolgreichen Reset in der iCloud-Keychain liegen. Kein Test kann zwei
    /// getrennte Literale gleich halten; ein gemeinsames Symbol schon.
    private let service = KeychainServiceWideDeletion.productionService
    private let synchronizable: Bool

    public init(synchronizable: Bool = true) {
        self.synchronizable = synchronizable
    }

    // B-705: Hier stand `supportsUnitTesting` — eine Fähigkeitsprüfung, die im Produktivcode nur
    // existierte, um Tests zu gattern. Im Paket-Testbündel lieferte sie immer `false` (keine
    // Berechtigung, -34018), die fünf davon abhängigen Tests wurden also in jedem Lauf
    // übersprungen statt ausgeführt. Sie liegen jetzt app-gehostet in `Apple/Tests/` und laufen
    // ungegattert. Bewusst ersatzlos entfernt: Ein öffentliches „unterstützt Unit-Tests?" lädt
    // dazu ein, den nächsten Test wieder still zu überspringen.

    /// Legt ein Secret unter `credentialRef` an oder überschreibt es. Läuft per **In-Place-Update**
    /// (`SecItemUpdate`) statt per Delete+Add: existiert unter der Ref schon ein Eintrag, wird nur
    /// dessen Wert ersetzt — zu keinem Zeitpunkt ist das Item weg. Schlägt `SecItemAdd` beim alten
    /// Delete+Add-Muster nach einem transienten Keychain-/iCloud-Fehler fehl, wäre das funktionierende
    /// alte Secret verloren gewesen, obwohl die `Source` weiter auf die Ref zeigt. Nur wenn der
    /// Update-Versuch `errSecItemNotFound` liefert (Ref ist unbekannt), legt `SecItemAdd` neu an.
    public func save(credentialRef: UUID, secret: Data) throws {
        try ResetGate.allowOrThrow()
        let query = baseQuery(credentialRef: credentialRef)
        // B-950: gerätelokal (Apple-TV-Zugänge, Metadaten-Schlüssel) → `…ThisDeviceOnly`, sonst die
        // synchronisierbare Stufe. Dieselbe Regel prüft die Wanderung beim Start.
        let accessibility = KeychainAccessibilityMigration.target(synchronizable: synchronizable)
        // **Die Lesbarkeits-Stufe reist beim Speichern mit** (B-746 PR 2): So wandert jedes Secret
        // nebenbei, das ohnehin neu geschrieben wird — Schreiben passiert nur bei entsperrtem
        // Gerät, der Weg ist also immer gangbar. Die Wanderung der übrigen Bestandsdaten macht
        // `KeychainAccessibilityMigration`; beide zusammen decken alle Fälle ab.
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [
                kSecValueData as String: secret,
                kSecAttrAccessible as String: accessibility
            ] as CFDictionary
        )
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw KeychainCredentialStoreError.saveFailed(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData as String] = secret
        // **Nur hier und im Update oben — NIEMALS in `baseQuery`** (B-746 PR 2): In einer
        // Suchabfrage wirkt `kSecAttrAccessible` als **Filter**. Stünde es dort, fände `load` jedes
        // Bestandsitem mit alter Stufe nicht mehr — der Fix erzeugte exakt den Fehler, den er
        // behebt. Dieselbe Trennung macht `KeychainAppResetStateStore` vor.
        addQuery[kSecAttrAccessible as String] = accessibility
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw KeychainCredentialStoreError.saveFailed(addStatus) }
    }

    public func load(credentialRef: UUID) throws -> Data {
        var query = baseQuery(credentialRef: credentialRef)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        // **Vier Ausgänge statt zwei** (B-746). Vorher fielen „Schlüsselbund hat nicht geantwortet"
        // und „der Wert ist unbrauchbar" in denselben Fall — und weiter oben wurde daraus
        // „Zugangsdaten fehlen", also ein endgültiges Scheitern. Bei gesperrtem Gerät hat das jeden
        // neu startenden Download getötet, obwohl das Secret unversehrt an seinem Platz lag.
        // Welcher Fehlschlag vergeht und welcher bleibt, entscheidet `KeychainReadClassification`
        // an genau einer Stelle.
        guard status == errSecSuccess else {
            throw KeychainReadClassification.failure(for: status)
        }
        guard let data = item as? Data else { throw KeychainCredentialStoreError.decodeFailed }
        return data
    }

    public func delete(credentialRef: UUID) {
        SecItemDelete(baseQuery(credentialRef: credentialRef) as CFDictionary)
    }

    /// Wie `delete`, aber der Status ist beobachtbar: `true`, wenn der Eintrag gelöscht wurde oder nie
    /// da war.
    public func remove(credentialRef: UUID) -> Bool {
        let status = SecItemDelete(baseQuery(credentialRef: credentialRef) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Der Status entscheidet: gelöscht, nie da oder gescheitert (Plan 9b, Zeile 24).
    public func removeReporting(credentialRef: UUID) -> CredentialRemoval {
        switch SecItemDelete(baseQuery(credentialRef: credentialRef) as CFDictionary) {
        case errSecSuccess: .removed
        case errSecItemNotFound: .notFound
        default: .failed
        }
    }

    private func baseQuery(credentialRef: UUID) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: credentialRef.uuidString
        ]
        if synchronizable {
            query[kSecAttrSynchronizable as String] = kCFBooleanTrue as Any
        }
        return query
    }
}
