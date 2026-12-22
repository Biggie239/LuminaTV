import Foundation
import CryptoKit

public enum PairingDecodingError: Error, Equatable { case malformed; case unsupportedVersion(UInt8) }

/// Wire-Struct des QR-Payloads: lint-konform lange Property-Namen, aber kurze JSON-Schlüssel
/// (v/k/s/id) über `CodingKeys`, damit die codierte QR-Nutzlast möglichst klein bleibt.
/// Bewusst nicht in `QRHandshakeInfo` verschachtelt, um SwiftLints Nesting-Regel (max. 1 Ebene)
/// einzuhalten (die eigene `CodingKeys` zählt bereits als eine Verschachtelungsebene).
private struct QRHandshakeWire: Codable {
    let version: UInt8
    let keyBase64: String
    let serviceName: String
    let sessionID: UUID

    enum CodingKeys: String, CodingKey {
        case version = "v"
        case keyBase64 = "k"
        case serviceName = "s"
        case sessionID = "id"
    }
}

/// Inhalt des von der Apple TV angezeigten QR-Codes (B-520). Trägt den ephemeren TV-Public-Key
/// (out-of-band-Schlüsselaustausch), den Bonjour-Instanznamen zum Auffinden und eine Session-ID.
public struct QRHandshakeInfo: Sendable, Equatable {
    public let version: UInt8
    public let receiverPublicKey: Data
    public let serviceName: String
    public let sessionID: UUID

    public init(version: UInt8, receiverPublicKey: Data, serviceName: String, sessionID: UUID) {
        self.version = version; self.receiverPublicKey = receiverPublicKey
        self.serviceName = serviceName; self.sessionID = sessionID
    }

    public func encodedString() throws -> String {
        let wire = QRHandshakeWire(version: version, keyBase64: receiverPublicKey.base64EncodedString(),
                                    serviceName: serviceName, sessionID: sessionID)
        return try JSONEncoder().encode(wire).base64EncodedString()
    }

    /// - Parameter acceptedVersions: welche QR-Versionen dieser Aufruf akzeptiert. Default bleibt
    ///   `[PairingProtocol.version]` (nur v1) — JEDER bestehende Call-Site (kein zweites Argument)
    ///   verhält sich dadurch byte-identisch zum Vor-B-525-Task-6-Stand: ein v2-Draft-QR scheitert
    ///   dort weiterhin an `.unsupportedVersion(2)`, exakt wie ein alter Client, der `acceptedVersions`
    ///   noch nicht kennt (s. `PairingDraftTests.oldStandRejectsDraftVersionAsUnsupported`). Neue
    ///   Aufrufer (`CredentialPairingScanView`, Task 6) übergeben explizit `[PairingProtocol.version,
    ///   PairingProtocol.draftVersion]`, um zusätzlich Draft-QRs zu akzeptieren.
    public static func decoded(
        from string: String, acceptedVersions: Set<UInt8> = [PairingProtocol.version]
    ) throws -> QRHandshakeInfo {
        guard let outer = Data(base64Encoded: string),
              let wire = try? JSONDecoder().decode(QRHandshakeWire.self, from: outer),
              let key = Data(base64Encoded: wire.keyBase64), key.count == 32
        else { throw PairingDecodingError.malformed }
        guard acceptedVersions.contains(wire.version) else {
            throw PairingDecodingError.unsupportedVersion(wire.version)
        }
        return QRHandshakeInfo(version: wire.version, receiverPublicKey: key,
                                serviceName: wire.serviceName, sessionID: wire.sessionID)
    }

    /// Menschlich lesbarer, aus `sessionID` deterministisch abgeleiteter Kurz-Code (B-525 Task 6) —
    /// REINE Anzeige zum Gegenchecken zwischen TV und iPhone (Handoff: „aus `sessionID` abgeleiteter
    /// Kurz-Code"), KEIN Protokollfeld — beide Seiten leiten ihn unabhängig aus derselben
    /// `sessionID` ab, die bereits offen im QR steht (kein zusätzliches Geheimnis, keine
    /// zusätzliche Netz-Nachricht). Bewusst über SHA-256 statt `UUID.hashValue`: Swifts
    /// Standard-Hash ist pro Prozess zufällig gesalzen (DoS-Härtung, dokumentiert) und würde auf TV
    /// und iPhone unterschiedliche Werte liefern — SHA-256 ist plattform-/prozessunabhängig stabil.
    public static func shortCode(for sessionID: UUID) -> String {
        let digest = SHA256.hash(data: Data(sessionID.uuidString.utf8))
        let value = digest.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return String(format: "%04d", value % 10_000)
    }
}
