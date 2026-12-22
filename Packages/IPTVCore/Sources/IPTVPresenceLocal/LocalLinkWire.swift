import Foundation
import IPTVPresence

// Draht-Formate des Links (Entwurf Abschnitt 4). Klartext sind ausschließlich `version`, `nonce`, `deviceID`
// (im Hello) sowie `kind`, `seq` und die `keyID` des Umschlags (in den Rahmen).

/// Rolle einer Verbindung. Sie bestimmt die Richtung in den zusätzlichen authentifizierten Daten.
enum LocalLinkRole: Sendable {
    /// Wir haben verbunden.
    case initiator
    /// Wir haben angenommen.
    case listener
}

/// Schritt 1: Hello im Klartext, beide Seiten sofort nach dem Verbindungsaufbau.
struct LocalHello: Codable, Equatable {
    var version: Int
    var nonce: Data
    var deviceID: PresenceDeviceID

    static let nonceLength = 16

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) -> LocalHello? {
        guard let hello = try? JSONDecoder().decode(LocalHello.self, from: data),
              hello.nonce.count == nonceLength else { return nil }
        return hello
    }
}

/// Schritt 2: ein versiegelter Rahmen. `kind` und `seq` stehen im Klartext, weil der Empfänger beides für
/// die AAD braucht; das verrät die Nachrichtenart (akzeptiert).
struct LocalFrame: Codable, Equatable {
    var kind: PresenceMessageKind
    var seq: UInt32
    var sealed: SealedPresence

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) -> LocalFrame? {
        try? JSONDecoder().decode(LocalFrame.self, from: data)
    }
}

enum LocalLinkAAD {
    /// `Richtung(1 B) ‖ N_listener ‖ N_initiator ‖ senderDeviceID(16 B) ‖ seq(4 B BE)`.
    /// Die Richtung ist die des **Absenders**: 1 = Initiator→Listener, 2 = Listener→Initiator. Die beiden
    /// Zufallswerte binden den Rahmen an genau diese Verbindung, Richtung und Absender verhindern das
    /// Zurückspielen eigener Rahmen, `seq` die Wiederholung. `PresenceSealing` präfixiert jede Länge.
    static func make(
        senderRole: LocalLinkRole, listenerNonce: Data, initiatorNonce: Data, sender: PresenceDeviceID, seq: UInt32
    ) -> Data {
        var aad = Data([senderRole == .initiator ? 1 : 2])
        aad.append(listenerNonce)
        aad.append(initiatorNonce)
        withUnsafeBytes(of: sender.rawValue.uuid) { aad.append(contentsOf: $0) }
        var sequence = seq.bigEndian
        withUnsafeBytes(of: &sequence) { aad.append(contentsOf: $0) }
        return aad
    }
}

enum LocalLinkWireError: Error {
    case closed
    case oversized
}

/// Liest gerahmte Nachrichten aus beliebig geschnittenen Blöcken („Exakt-Lesen“, eigenständig statt aus
/// `IPTVPairing`). Die deklarierte Länge wird geprüft, **bevor** Speicher für den Rumpf bereitgestellt
/// oder weitere Bytes gelesen werden.
struct LocalFrameReader {
    private var buffer = Data()

    /// - Parameter maximumBody: strengere Obergrenze als der Deckel von `PresenceFraming` (Hello: 1 KiB).
    mutating func next(from channel: any LocalLinkChannel, maximumBody: Int) async throws -> Data {
        while buffer.count < PresenceFraming.headerLength {
            buffer.append(try await channel.receive())
        }
        let length: Int
        do {
            length = try PresenceFraming.bodyLength(header: Data(buffer.prefix(PresenceFraming.headerLength)))
        } catch {
            throw LocalLinkWireError.oversized
        }
        guard length <= maximumBody else { throw LocalLinkWireError.oversized }
        let total = PresenceFraming.headerLength + length
        while buffer.count < total {
            buffer.append(try await channel.receive())
        }
        let body = Data(buffer[buffer.startIndex + PresenceFraming.headerLength ..< buffer.startIndex + total])
        buffer = Data(buffer.dropFirst(total))
        return body
    }
}
