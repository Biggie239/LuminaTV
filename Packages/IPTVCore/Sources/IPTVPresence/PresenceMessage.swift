import Foundation

public enum PresenceYieldReason: String, Sendable, Codable {
    case playback
}

public enum PresenceYieldResult: String, Sendable, Codable {
    case granted
    case refused
    case notApplicable
}

/// Nachrichten des späteren Protokolls im lokalen Netz (nur Typen und Kodierung, kein Netz).
public enum PresenceMessage: Equatable, Sendable {
    case presence(PresencePayload)
    case yieldRequest(account: String, reason: PresenceYieldReason)
    case yieldReply(PresenceYieldResult)

    public var kind: PresenceMessageKind {
        switch self {
        case .presence: .presence
        case .yieldRequest: .yieldRequest
        case .yieldReply: .yieldReply
        }
    }
}

public enum PresenceCodecError: Error, Equatable, Sendable {
    case unsupportedVersion(Int)
    case unknownKind(String)
    case malformed
    case invalidVersion(Int)
    case versionMismatch(outer: Int, inner: Int)
    case frameTooLarge
    case invalidFrame
}

/// Flache Draht-Form: Version zuerst, damit auch unbekannte Versionen und Arten erkennbar bleiben.
private struct PresenceWire: Codable {
    var version: Int
    var kind: String
    var payload: PresencePayload?
    var account: String?
    var reason: PresenceYieldReason?
    var result: PresenceYieldResult?
}

private struct PresenceWireHeader: Decodable {
    var version: Int
    var kind: String
}

public enum PresenceMessageCodec {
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

    public static func encode(
        _ message: PresenceMessage, version: Int = PresenceProtocol.currentVersion
    ) throws -> Data {
        var wire = PresenceWire(version: version, kind: message.kind.rawValue)
        switch message {
        case .presence(let payload):
            wire.payload = payload
        case .yieldRequest(let account, let reason):
            wire.account = account
            wire.reason = reason
        case .yieldReply(let result):
            wire.result = result
        }
        do { return try encoder.encode(wire) } catch { throw PresenceCodecError.malformed }
    }

    private static func validateVersion(of payload: PresencePayload, outer: Int) throws {
        switch PresenceVersionCheck.validate(inner: payload.protocolVersion, outer: outer) {
        case .ok: return
        case .unsupported(let version): throw PresenceCodecError.unsupportedVersion(version)
        case .invalid(let version): throw PresenceCodecError.invalidVersion(version)
        case .mismatch(let outer, let inner): throw PresenceCodecError.versionMismatch(outer: outer, inner: inner)
        }
    }

    public static func decode(_ data: Data) throws -> PresenceMessage {
        let header: PresenceWireHeader
        do {
            header = try decoder.decode(PresenceWireHeader.self, from: data)
        } catch {
            throw PresenceCodecError.malformed
        }
        guard header.version >= PresenceProtocol.minimumVersion, header.version <= PresenceProtocol.currentVersion else {
            throw PresenceCodecError.unsupportedVersion(header.version)
        }
        guard let kind = PresenceMessageKind(rawValue: header.kind) else {
            throw PresenceCodecError.unknownKind(header.kind)
        }
        let wire: PresenceWire
        do { wire = try decoder.decode(PresenceWire.self, from: data) } catch { throw PresenceCodecError.malformed }
        switch kind {
        case .presence:
            guard let payload = wire.payload else { throw PresenceCodecError.malformed }
            try validateVersion(of: payload, outer: header.version)
            return .presence(payload)
        case .yieldRequest:
            guard let account = wire.account, let reason = wire.reason else { throw PresenceCodecError.malformed }
            return .yieldRequest(account: account, reason: reason)
        case .yieldReply:
            guard let result = wire.result else { throw PresenceCodecError.malformed }
            return .yieldReply(result)
        }
    }
}

/// 4-Byte-Big-Endian-Längenpräfix mit Deckel. Eigenständig, damit `IPTVPresence` nicht an
/// `IPTVPairing` hängt.
public enum PresenceFraming {
    /// Eine Präsenznachricht ist winzig; 64 KiB reichen weit und begrenzen Speicherangriffe.
    public static let maxFrameLength = 64 * 1024
    public static let headerLength = 4

    public static func frame(_ body: Data) throws -> Data {
        guard !body.isEmpty else { throw PresenceCodecError.invalidFrame }
        guard body.count <= maxFrameLength else { throw PresenceCodecError.frameTooLarge }
        var length = UInt32(body.count).bigEndian
        var out = Data()
        withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
        out.append(body)
        return out
    }

    /// Liest die deklarierte Länge aus genau vier Header-Bytes und prüft sie, bevor jemand Speicher reserviert.
    public static func bodyLength(header: Data) throws -> Int {
        guard header.count == headerLength else { throw PresenceCodecError.invalidFrame }
        let value = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard value > 0 else { throw PresenceCodecError.invalidFrame }
        guard value <= UInt32(maxFrameLength) else { throw PresenceCodecError.frameTooLarge }
        return Int(value)
    }
}
