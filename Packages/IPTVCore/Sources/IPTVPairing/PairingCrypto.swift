import Foundation
import CryptoKit

/// Ephemeres X25519-Schlüsselpaar für die lokale QR-Kopplung (B-520).
public struct PairingKeyPair: Sendable {
    public let privateKey: Curve25519.KeyAgreement.PrivateKey
    public var publicKeyRaw: Data { privateKey.publicKey.rawRepresentation }
    public init(privateKey: Curve25519.KeyAgreement.PrivateKey) { self.privateKey = privateKey }
}

public enum PairingCryptoError: Error, Equatable { case badKey, sealFailed, openFailed, authFailed }

/// Kennzeichnet den Zweck einer authentifizierten Kontroll-Nachricht (Sicherheits-Audit) —
/// aktuell nur `.ack`. Fließt als Domain-Separator in den HMAC-Kontext ein (s. `controlContext`),
/// damit ein für einen Kontroll-Typ gültiger Tag nicht versehentlich für einen anderen wiederverwendet
/// werden kann, falls das Protokoll um weitere Kontroll-Nachrichten wächst.
public enum PairingControlKind: String, Sendable { case ack }

/// X25519-ECDH + HKDF-SHA256 + ChaChaPoly (alles CryptoKit). Der Sender verschlüsselt auf den
/// ephemeren Empfänger-Public-Key aus dem QR; nur die Apple TV, die den QR gezeigt hat, kann öffnen.
public enum PairingCrypto {
    public static func makeKeyPair() -> PairingKeyPair {
        PairingKeyPair(privateKey: Curve25519.KeyAgreement.PrivateKey())
    }

    /// AAD für ChaChaPoly: bindet nur Version + Session — schlanker als das HKDF-`sharedInfo`
    /// unten, weil die AEAD-Authentifizierung nur sitzungs-/versionsübergreifende Wiederverwendung
    /// verhindern muss.
    private static func aad(version: UInt8, sessionID: UUID) -> Data {
        var bytes = Data([version])
        withUnsafeBytes(of: sessionID.uuid) { bytes.append(contentsOf: $0) }
        return bytes
    }

    /// HKDF-`sharedInfo` bindet zusätzlich BEIDE rohen Public Keys (W2, HPKE/RFC-9180-Muster) —
    /// Domain-Separation, damit derselbe ECDH-Rohwert nie über verschiedene Schlüssel-Kombinationen
    /// hinweg denselben Sitzungsschlüssel ableiten kann. Geprüft in `openFailsWhenSenderPublicKeyIsSwapped`.
    private static func hkdfInfo(
        version: UInt8, sessionID: UUID, receiverPublicKey: Data, senderPublicKey: Data
    ) -> Data {
        var info = aad(version: version, sessionID: sessionID)
        info.append(receiverPublicKey)
        info.append(senderPublicKey)
        return info
    }

    private static func symmetricKey(
        shared: SharedSecret, version: UInt8, sessionID: UUID, receiverPublicKey: Data, senderPublicKey: Data
    ) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data("LuminaTV-B520".utf8),
            sharedInfo: hkdfInfo(version: version, sessionID: sessionID,
                                receiverPublicKey: receiverPublicKey, senderPublicKey: senderPublicKey),
            outputByteCount: 32
        )
    }

    public static func seal(
        _ payload: Data, toReceiverPublicKey receiverPublicKey: Data, sessionID: UUID,
        version: UInt8 = PairingProtocol.version
    ) throws -> (senderPublicKey: Data, sealed: Data) {
        guard let receiverPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: receiverPublicKey) else {
            throw PairingCryptoError.badKey
        }
        let sender = Curve25519.KeyAgreement.PrivateKey()
        let senderPublicKey = sender.publicKey.rawRepresentation
        guard let shared = try? sender.sharedSecretFromKeyAgreement(with: receiverPub) else {
            throw PairingCryptoError.sealFailed
        }
        let key = symmetricKey(shared: shared, version: version, sessionID: sessionID,
                               receiverPublicKey: receiverPublicKey, senderPublicKey: senderPublicKey)
        let aadData = aad(version: version, sessionID: sessionID)
        guard let box = try? ChaChaPoly.seal(payload, using: key, authenticating: aadData) else {
            throw PairingCryptoError.sealFailed
        }
        return (senderPublicKey, box.combined)
    }

    public static func open(
        sealed: Data, senderPublicKey: Data, receiver: PairingKeyPair, sessionID: UUID,
        version: UInt8 = PairingProtocol.version
    ) throws -> Data {
        guard let senderPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: senderPublicKey) else {
            throw PairingCryptoError.badKey
        }
        guard let shared = try? receiver.privateKey.sharedSecretFromKeyAgreement(with: senderPub) else {
            throw PairingCryptoError.openFailed
        }
        let key = symmetricKey(shared: shared, version: version, sessionID: sessionID,
                               receiverPublicKey: receiver.publicKeyRaw, senderPublicKey: senderPublicKey)
        let aadData = aad(version: version, sessionID: sessionID)
        guard let box = try? ChaChaPoly.SealedBox(combined: sealed),
              let clear = try? ChaChaPoly.open(box, using: key, authenticating: aadData) else {
            throw PairingCryptoError.openFailed
        }
        return clear
    }

    /// HMAC-Kontext für authentifizierte Kontroll-Nachrichten: identisch zum ChaChaPoly-`aad`
    /// oben (Version + Sitzungs-ID), zusätzlich um `kind.rawValue` erweitert — Domain-Separation
    /// zwischen verschiedenen Kontroll-Nachrichtentypen (aktuell nur `.ack`).
    private static func controlContext(kind: PairingControlKind, version: UInt8, sessionID: UUID) -> Data {
        var bytes = aad(version: version, sessionID: sessionID)
        bytes.append(contentsOf: kind.rawValue.utf8)
        return bytes
    }

    /// **Sicherheits-Audit:** authentifiziert eine Kontroll-Nachricht (aktuell nur `.ack`) mit
    /// einem frischen, EPHEMEREN X25519-Schlüsselpaar gegen den Empfänger-Public-Key AUS DEM QR-CODE
    /// (`QRHandshakeInfo.receiverPublicKey`) — dieser Schlüssel geht nie über den Draht. Die
    /// HKDF-Ableitung ist identisch zu `symmetricKey` oben (bindet BEIDE rohen Public Keys + Version +
    /// Sitzungs-ID); der resultierende Schlüssel dient hier als HMAC- statt als AEAD-Schlüssel.
    ///
    /// **Sicherheitskern:** ein Angreifer OHNE `receiverPublicKey` (kein QR-Scan) kann den
    /// ECDH-Shared-Secret nicht bilden — er bräuchte `eigenerPrivateKey · receiverPublicKey` — und
    /// damit auch keinen gültigen Tag berechnen. Genau das schließt die beiden DoS-Lücken der
    /// vorherigen Klartext-`.ack` (Teardown VOR der echten iPhone-Antwort, Slot-Belegung durch
    /// Echo-dann-Schweigen — s. `PairingMessage.ack`-Doku).
    public static func authenticateControl(
        kind: PairingControlKind, toReceiverPublicKey receiverPublicKey: Data, sessionID: UUID,
        version: UInt8 = PairingProtocol.version
    ) throws -> (senderPublicKey: Data, tag: Data) {
        guard let receiverPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: receiverPublicKey) else {
            throw PairingCryptoError.badKey
        }
        let sender = Curve25519.KeyAgreement.PrivateKey()
        let senderPublicKey = sender.publicKey.rawRepresentation
        guard let shared = try? sender.sharedSecretFromKeyAgreement(with: receiverPub) else {
            throw PairingCryptoError.authFailed
        }
        let key = symmetricKey(shared: shared, version: version, sessionID: sessionID,
                               receiverPublicKey: receiverPublicKey, senderPublicKey: senderPublicKey)
        let context = controlContext(kind: kind, version: version, sessionID: sessionID)
        let tag = Data(HMAC<SHA256>.authenticationCode(for: context, using: key))
        return (senderPublicKey, tag)
    }

    /// Gegenstück zu `authenticateControl` auf Empfängerseite: bildet denselben HKDF-Schlüssel über
    /// ECDH(`receiver.privateKey`, `senderPublicKey`) und vergleicht den HMAC KONSTANTZEITIG
    /// (`HMAC.isValidAuthenticationCode`, kein manueller Byte-Vergleich). Wirft bei jedem Fehlschlag
    /// (ungültiger Public Key, falscher Tag) — der Aufrufer (`ReceiverCoordinator.negotiate`) behandelt
    /// das identisch zu jedem anderen Phase-1-Fehler: diese Verbindung überspringen, Sitzung läuft
    /// weiter bis zur Deadline.
    public static func verifyControl(
        kind: PairingControlKind, senderPublicKey: Data, tag: Data, receiver: PairingKeyPair, sessionID: UUID,
        version: UInt8 = PairingProtocol.version
    ) throws {
        guard let senderPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: senderPublicKey) else {
            throw PairingCryptoError.badKey
        }
        guard let shared = try? receiver.privateKey.sharedSecretFromKeyAgreement(with: senderPub) else {
            throw PairingCryptoError.authFailed
        }
        let key = symmetricKey(shared: shared, version: version, sessionID: sessionID,
                               receiverPublicKey: receiver.publicKeyRaw, senderPublicKey: senderPublicKey)
        let context = controlContext(kind: kind, version: version, sessionID: sessionID)
        guard HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: context, using: key) else {
            throw PairingCryptoError.authFailed
        }
    }
}
