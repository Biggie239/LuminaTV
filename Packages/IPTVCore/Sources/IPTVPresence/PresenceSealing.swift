import CryptoKit
import Foundation

/// Art einer Nachricht. Sie ist Teil der authentifizierten Daten: Ein versiegelter Inhalt lässt sich
/// nicht als andere Nachrichtenart ausgeben.
public enum PresenceMessageKind: String, Sendable, Codable, CaseIterable {
    case presence
    case yieldRequest
    case yieldReply

    fileprivate var aadTag: UInt8 {
        switch self {
        case .presence: 1
        case .yieldRequest: 2
        case .yieldReply: 3
        }
    }
}

/// Fehler beim Versiegeln und Öffnen.
public enum PresenceSealingError: Error, Equatable, Sendable {
    /// Die `keyID` des Umschlags passt nicht zum Schlüssel. Das Gerät muss den Serverschlüssel nachholen.
    case keyIDMismatch
    /// Falscher Schlüssel, falsche zusätzliche Daten oder verändertes Chiffrat.
    case authenticationFailed
    /// Umschlag oder Chiffrat sind nicht lesbar.
    case malformed
    /// Der Umschlag stammt aus einer neueren Protokollversion.
    case unsupportedVersion(Int)
    case encodingFailed
    /// Die Version in der Nutzlast ist kleiner als 1.
    case invalidPayloadVersion(Int)
    /// Die Version in der Nutzlast weicht von der des Umschlags ab.
    case versionMismatch(outer: Int, inner: Int)
}

/// Kennung eines gemeinsamen Schlüssels, im Klartext neben dem Chiffrat. Sie verrät den Schlüssel
/// nicht (8 Byte eines SHA-256), reicht aber, um einen Schlüsselwechsel zu erkennen.
public enum PresenceKeyID {
    public static func make(for key: SymmetricKey) -> String {
        let digest = key.withUnsafeBytes { SHA256.hash(data: Data($0)) }
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// Versiegelter Umschlag: Klartext sind nur Version und `keyID`, alles andere liegt im Chiffrat.
public struct SealedPresence: Hashable, Sendable, Codable {
    public var version: Int
    public var keyID: String
    /// ChaChaPoly „combined“: Nonce (12) + Chiffrat + Tag (16).
    public var combined: Data

    public init(version: Int, keyID: String, combined: Data) {
        self.version = version
        self.keyID = keyID
        self.combined = combined
    }
}

/// ChaChaPoly-Versiegelung der Präsenz (und später der Nachrichten im lokalen Netz).
///
/// Zusätzliche authentifizierte Daten (AAD) binden Protokollversion, Nachrichtenart und `keyID`. Für
/// den Handschlag im lokalen Netz (PR 3) nimmt `extraAAD` weitere Bytes auf, etwa die beiden
/// 16-Byte-Zufallswerte und die Absenderkennung. Alle Teile werden mit Längenpräfix verkettet,
/// damit Grenzen nicht verschiebbar sind.
public enum PresenceSealing {
    private static let domain = Data("LuminaTV.presence".utf8)

    static func associatedData(version: Int, kind: PresenceMessageKind, keyID: String, extra: Data) -> Data {
        var aad = Data()
        func append(_ part: Data) {
            var length = UInt32(part.count).bigEndian
            withUnsafeBytes(of: &length) { aad.append(contentsOf: $0) }
            aad.append(part)
        }
        append(domain)
        append(Data([UInt8(truncatingIfNeeded: version), kind.aadTag]))
        append(Data(keyID.utf8))
        append(extra)
        return aad
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }

    public static func seal<Value: Encodable>(
        _ value: Value,
        kind: PresenceMessageKind,
        key: SymmetricKey,
        extraAAD: Data = Data(),
        version: Int = PresenceProtocol.currentVersion
    ) throws -> SealedPresence {
        let keyID = PresenceKeyID.make(for: key)
        let plaintext: Data
        do { plaintext = try encoder.encode(value) } catch { throw PresenceSealingError.encodingFailed }
        let aad = associatedData(version: version, kind: kind, keyID: keyID, extra: extraAAD)
        do {
            let box = try ChaChaPoly.seal(plaintext, using: key, authenticating: aad)
            return SealedPresence(version: version, keyID: keyID, combined: box.combined)
        } catch {
            throw PresenceSealingError.encodingFailed
        }
    }

    public static func open<Value: Decodable>(
        _ type: Value.Type,
        from sealed: SealedPresence,
        kind: PresenceMessageKind,
        key: SymmetricKey,
        extraAAD: Data = Data()
    ) throws -> Value {
        guard sealed.version <= PresenceProtocol.currentVersion, sealed.version >= PresenceProtocol.minimumVersion else {
            throw PresenceSealingError.unsupportedVersion(sealed.version)
        }
        guard sealed.keyID == PresenceKeyID.make(for: key) else { throw PresenceSealingError.keyIDMismatch }
        let box: ChaChaPoly.SealedBox
        do { box = try ChaChaPoly.SealedBox(combined: sealed.combined) } catch { throw PresenceSealingError.malformed }
        let aad = associatedData(version: sealed.version, kind: kind, keyID: sealed.keyID, extra: extraAAD)
        let plaintext: Data
        do { plaintext = try ChaChaPoly.open(box, using: key, authenticating: aad) } catch {
            throw PresenceSealingError.authenticationFailed
        }
        do { return try decoder.decode(type, from: plaintext) } catch { throw PresenceSealingError.malformed }
    }

    /// Bequemlichkeit für die Präsenz selbst.
    public static func seal(
        _ payload: PresencePayload, key: SymmetricKey, extraAAD: Data = Data()
    ) throws -> SealedPresence {
        try seal(payload, kind: .presence, key: key, extraAAD: extraAAD)
    }

    public static func openPresence(
        _ sealed: SealedPresence, key: SymmetricKey, extraAAD: Data = Data()
    ) throws -> PresencePayload {
        let payload = try open(PresencePayload.self, from: sealed, kind: .presence, key: key, extraAAD: extraAAD)
        switch PresenceVersionCheck.validate(inner: payload.protocolVersion, outer: sealed.version) {
        case .ok: return payload
        case .unsupported(let version): throw PresenceSealingError.unsupportedVersion(version)
        case .invalid(let version): throw PresenceSealingError.invalidPayloadVersion(version)
        case .mismatch(let outer, let inner): throw PresenceSealingError.versionMismatch(outer: outer, inner: inner)
        }
    }
}
