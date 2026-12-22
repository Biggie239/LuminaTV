import CryptoKit
import Foundation
import IPTVModels
import IPTVSync

/// Wo der persönliche MDBList-Schlüssel des Nutzers liegt (B-909, ADR 0014). Muster:
/// `TMDBKeyConfiguration`, aber mit **Schlüssel des Nutzers** statt zentral ausgeliefert.
///
/// **Schlüsselbund (Regel 4):** ein fester Platz mit eigener UUID. iPhone und iPad: synchronisierter
/// iCloud-Schlüsselbund. Apple TV: **ausdrücklich gerätelokal** (`synchronizable: false`) — nicht
/// `SourceCredentialStore.live()`, dessen Rückfall auch einen synchronisierten Eintrag läse und
/// löschte (Plan 17 Punkt 4). Nie in CloudKit, SwiftData oder `UserDefaults`.
///
/// **Drei Lesezustände:** `present`, `absent` und `unavailable` (Schlüsselbund gerade nicht
/// lesbar). Nur `absent` heißt „nicht verbunden“; `unavailable` ist keine Aussage — nichts löschen,
/// nichts abrufen (Plan 17 Punkt 5).
///
/// **Generation:** Speichern und Entfernen zählen `keyGenerationKey` hoch, aber nur bei einem echten
/// Wechsel und nur über `ResetGate.writeUnlessResetting`.
///
/// **Kein Logger in diesem Typ** — der Schlüssel gibt vollen Zugriff auf das MDBList-Konto und darf
/// niemals geloggt werden (ADR 0002).
public enum MDBListKeyConfiguration {
    /// Zählt echte Wechsel des abgelegten Schlüssels. Kein Geheimnis. Gerätelokal und beim
    /// quellenbezogenen Zurücksetzen erhalten (`SourceScopedDefaultsReset.preservedKeys`).
    public static let keyGenerationKey = "mdblistKeyGeneration"

    /// Höchstlänge einer Eingabe nach dem Entfernen von Leerraum.
    public static let maximumKeyLength = 128

    /// Schlüsselbund-Platz des MDBList-Schlüssels.
    public static var keyRef: UUID {
        guard let ref = UUID(uuidString: "344E8BAD-9D3F-41F2-8DC3-60D64F9A1D1D") else {
            preconditionFailure("MDBListKeyConfiguration.keyRef ist keine gültige UUID-Konstante.")
        }
        return ref
    }

    /// Der produktive Speicher: iPhone/iPad synchronisiert, Apple TV gerätelokal.
    public static var liveStore: any CredentialStoring {
        #if os(tvOS)
        KeychainCredentialStore(synchronizable: false)
        #else
        KeychainCredentialStore(synchronizable: true)
        #endif
    }

    /// Ein gelesener Schlüssel samt Abdruck. `description` verdeckt den Schlüssel.
    public struct StoredKey: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        let apiKey: String
        public let fingerprint: String

        init(apiKey: String) {
            self.apiKey = apiKey
            self.fingerprint = MDBListKeyConfiguration.fingerprint(of: apiKey)
        }

        public var description: String { "MDBListKeyConfiguration.StoredKey(<verdeckt>, fingerprint: \(fingerprint))" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: ["fingerprint": fingerprint], displayStyle: .struct) }
    }

    public enum Reading: Sendable, Equatable {
        case present(StoredKey)
        /// Der Schlüsselbund hat geantwortet: Hier liegt kein Schlüssel.
        case absent
        /// Der Schlüsselbund war gerade nicht zu lesen (gesperrt, Fehler) — keine Aussage über den Schlüssel.
        case unavailable
    }

    public enum SaveError: Error, Sendable, Equatable {
        /// Die Eingabe besteht die Prüfung nicht (`normalizedKey`). Es wurde nichts gespeichert.
        case invalidKey
    }

    // MARK: - Eingabeprüfung

    /// Leerraum außen entfernen; `nil`, wenn das Ergebnis leer ist, länger als 128 Zeichen oder wenn ein
    /// Zeichen nicht druckbares ASCII ohne Leerzeichen ist (0x21 bis 0x7E). Die beobachtete Form (25
    /// Zeichen, Kleinbuchstaben und Ziffern) ist ein Einzelfall und keine Regel; gültig oder nicht
    /// entscheidet der kostenlose Kontoabruf.
    public static func normalizedKey(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.unicodeScalars.count <= maximumKeyLength,
              trimmed.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) })
        else { return nil }
        return trimmed
    }

    /// **Empfangsprüfung an der Vertrauensgrenze** (B-909 PR 4, Plan 8.2): Ein per Kopplung eintreffender
    /// Schlüssel muss **genau** so aussehen, wie `normalizedKey` ihn ablegen würde — UTF-8, 1 bis 128 Zeichen,
    /// nur druckbares ASCII ohne Leerzeichen, **ohne** stillschweigend Leerraum zu entfernen (was der
    /// Absender schickt, ist schon sauber; alles andere ist Müll oder ein Angriff). Erst danach darf der
    /// Kontoabruf (`MDBListService.connect`) laufen; ungeprüft wird nie gespeichert. Gibt den Schlüssel oder
    /// `nil` zurück; der Fehlerfall verrät nichts über den Inhalt.
    public static func receivedKey(from data: Data) -> String? {
        guard data.count <= maximumKeyLength, let text = String(data: data, encoding: .utf8),
              normalizedKey(text) == text
        else { return nil }
        return text
    }

    /// Die Bytes, die die Kopplung für einen Schlüssel versendet (UTF-8) — Gegenstück zu `receivedKey`.
    public static func transferData(for key: String) -> Data? {
        guard let normalized = normalizedKey(key), normalized == key else { return nil }
        return key.data(using: .utf8)
    }

    // MARK: - Lesen, Speichern, Entfernen

    public static func read(store: any CredentialStoring = liveStore) -> Reading {
        do {
            let data = try store.load(credentialRef: keyRef)
            guard let key = String(data: data, encoding: .utf8), !key.isEmpty else { return .absent }
            return .present(StoredKey(apiKey: key))
        } catch KeychainCredentialStoreError.notFound {
            return .absent
        } catch {
            return .unavailable
        }
    }

    /// Legt einen **geprüften** Schlüssel ab. Die Generation steigt nur bei einem echten Wechsel
    /// (vorher kein oder ein anderer Schlüssel); war der Schlüsselbund nicht lesbar, lässt sich ein
    /// Wechsel nicht ausschließen, und sie steigt ebenfalls.
    ///
    /// - Parameter inAdmittedSection: `true` nur aus einem bereits zugelassenen Schreibabschnitt
    ///   (`ActivityQuiesce.performGuardedWrite`) des `MDBListService`. Dann wird die Generation **verbindlich**
    ///   fortgeschrieben: Ein Reset, der nach der Zulassung die Sperre setzt, wartet auf diesen Abschnitt und
    ///   darf die Zählung nicht verschlucken, während Schlüssel und Abdruck schon geschrieben sind.
    public static func save(
        _ input: String, store: any CredentialStoring = liveStore, defaults: UserDefaults = .standard,
        inAdmittedSection: Bool = false
    ) throws {
        guard let key = normalizedKey(input), let data = key.data(using: .utf8) else { throw SaveError.invalidKey }
        if case .present(let stored) = read(store: store), stored.apiKey == key { return }
        try store.save(credentialRef: keyRef, secret: data)
        bumpGeneration(defaults: defaults, inAdmittedSection: inAdmittedSection)
    }

    /// Entfernt den Schlüssel und **prüft den Erfolg durch erneutes Lesen**. `true` nur, wenn der Platz
    /// danach nachweislich leer ist. Bei `false` bleibt alles andere (Speicher, Anzeige) unangetastet.
    /// Die Generation steigt nur, wenn vorher etwas (oder nicht Lesbares) dort lag.
    /// `inAdmittedSection` wie bei `save`.
    @discardableResult
    public static func remove(
        store: any CredentialStoring = liveStore, defaults: UserDefaults = .standard, inAdmittedSection: Bool = false
    ) -> Bool {
        let before = read(store: store)
        store.delete(credentialRef: keyRef)
        guard read(store: store) == .absent else { return false }
        if before != .absent { bumpGeneration(defaults: defaults, inAdmittedSection: inAdmittedSection) }
        return true
    }

    /// Abdruck eines Schlüssels — nie der Schlüssel selbst (wie beim TMDB-Schlüssel).
    public static func fingerprint(of key: String) -> String {
        TMDBKeyConfiguration.fingerprint(of: key)
    }

    public static func keyGeneration(defaults: UserDefaults = .standard) -> Int {
        defaults.integer(forKey: keyGenerationKey)
    }

    /// Für `MDBListService.reconcile`: Ein Schlüssel ist über iCloud erschienen, verschwunden oder
    /// ausgetauscht worden, ohne dass `save`/`remove` dieses Geräts beteiligt waren.
    /// Nur aus einem zugelassenen Schreibabschnitt aufrufen; die Generation wird verbindlich fortgeschrieben.
    static func recordObservedKeyChange(defaults: UserDefaults = .standard) {
        bumpGeneration(defaults: defaults, inAdmittedSection: true)
    }

    /// Außerhalb eines zugelassenen Abschnitts über `ResetGate` (ein laufender Reset verwirft die Zählung,
    /// zusammen mit allem anderen); innerhalb verbindlich, weil der Abschnitt selbst die Reset-Zusage trägt.
    private static func bumpGeneration(defaults: UserDefaults, inAdmittedSection: Bool) {
        let next = defaults.integer(forKey: keyGenerationKey) + 1
        if inAdmittedSection {
            defaults.set(next, forKey: keyGenerationKey)
        } else {
            ResetGate.writeUnlessResetting(next, forKey: keyGenerationKey, defaults: defaults)
        }
    }
}
