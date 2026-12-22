import Foundation

/// Antwort des Ausliefer-Dienstes auf `/v1` (B-902): der TMDB-Schlüssel, derselbe wie in 1.1.
///
/// **Der Wert ist ein Geheimnis und erscheint nirgends als Text.** Weder `print` noch eine
/// String-Interpolation, `dump` oder ein Testfehler schreiben ihn aus — `description`,
/// `debugDescription` und der Spiegel nennen nur die Frische.
public struct VendedKey: Sendable {
    public let apiKey: String
    /// Wie lange der Schlüssel als frisch gilt (der Dienst nennt 14 Tage). **Kein Verfallsdatum:**
    /// Ein alter Schlüssel bleibt liegen, bis ein neuer da ist — ohne Netz ist er besser als keiner.
    public let expiresIn: TimeInterval

    public init(apiKey: String, expiresIn: TimeInterval) {
        self.apiKey = apiKey
        self.expiresIn = expiresIn
    }
}

extension VendedKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "VendedKey(<verdeckt>, expiresIn: \(expiresIn))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["expiresIn": expiresIn], displayStyle: .struct) }
}

/// Die Zustände, die der Dienst unterscheidet — und die die App unterschiedlich
/// behandeln muss.
public enum KeyVendingError: Error, Sendable, Equatable {
    /// Der Nachweis hat nicht überzeugt. Begrenzt wiederholen, dann bis zum
    /// nächsten Start ruhen. Kein Dialog.
    case untrusted
    /// Diese Installation ist gesperrt. **Der einzige sichtbare Fall** — es gibt
    /// keinen Ausweg über einen eigenen Schlüssel (F3).
    case blocked
    /// Vorübergehend nicht erreichbar oder unverständliche Antwort. Still
    /// wiederholen.
    case unavailable
    /// Zu viele Anfragen. Wie `unavailable`, nur mit längerer Pause.
    case throttled
    /// Apples Echtheitsprüfung steht auf diesem Gerät nicht zur Verfügung.
    /// Endgültig für diesen Start; es gibt keinen Ausweg über einen eigenen Schlüssel.
    case unsupported
}

/// Apples Geräte-Echtheitsprüfung, hinter einer Naht.
///
/// Sie steckt hinter einem Protokoll, weil `DCAppAttestService` sich nicht
/// nachbilden lässt: Es gibt keinen Weg, im Test eine gültige Bescheinigung zu
/// erzeugen. Was sich prüfen lässt, ist alles davor und dahinter — und das ist
/// der Teil, in dem die Fehler wohnen.
public protocol AttestationProviding: Sendable {
    var isSupported: Bool { get }
    /// Erzeugt ein neues Schlüsselpaar im Secure Enclave und liefert dessen Kennung.
    func generateKey() async throws -> String
    func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data
    func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data
}

/// Der Weg zum Ausliefer-Dienst für den TMDB-Schlüssel (`/v1`, B-902).
///
/// Drei Schritte: Challenge holen, Gerät bescheinigen (`attest`) oder mit einer Assertion anfragen
/// (`requestKey`). **Ohne Ablehnungsmeldung:** `/v1` kennt das Feld `rejectedTokenFingerprint` nicht
/// und weist eine Anfrage damit ab (400). Ein von TMDB zurückgewiesener Schlüssel wird deshalb nur
/// in der App verworfen; liefert der Dienst denselben wieder, legt der Vendor ihn nicht ab und
/// wartet (`MetadataKeyVendor`).
public protocol KeyVendorTransporting: Sendable {
    func challenge() async throws -> String
    func attest(keyID: String, challenge: String, attestation: Data) async throws -> VendedKey
    func requestKey(keyID: String, challenge: String, assertion: Data) async throws -> VendedKey
}
