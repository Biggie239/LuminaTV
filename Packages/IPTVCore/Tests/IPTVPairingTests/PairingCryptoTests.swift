import Testing
import Foundation
import CryptoKit
@testable import IPTVPairing

@Test func sealOpenRoundTripsWithReceiverKeys() throws {
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let clear = Data("secret-bundle".utf8)
    let sealedResult = try PairingCrypto.seal(clear, toReceiverPublicKey: receiver.publicKeyRaw, sessionID: session)
    let opened = try PairingCrypto.open(sealed: sealedResult.sealed,
                                        senderPublicKey: sealedResult.senderPublicKey,
                                        receiver: receiver, sessionID: session)
    #expect(opened == clear)
}

@Test func openFailsWithWrongReceiver() throws {
    let receiver = PairingCrypto.makeKeyPair()
    let attacker = PairingCrypto.makeKeyPair()
    let session = UUID()
    let sealedResult = try PairingCrypto.seal(Data("x".utf8), toReceiverPublicKey: receiver.publicKeyRaw,
                                              sessionID: session)
    #expect(throws: PairingCryptoError.openFailed) {
        _ = try PairingCrypto.open(sealed: sealedResult.sealed, senderPublicKey: sealedResult.senderPublicKey,
                                   receiver: attacker, sessionID: session)
    }
}

@Test func openFailsWhenSessionIDDiffers() throws {
    let receiver = PairingCrypto.makeKeyPair()
    let sealedResult = try PairingCrypto.seal(Data("x".utf8), toReceiverPublicKey: receiver.publicKeyRaw,
                                              sessionID: UUID())
    #expect(throws: PairingCryptoError.openFailed) {
        _ = try PairingCrypto.open(sealed: sealedResult.sealed, senderPublicKey: sealedResult.senderPublicKey,
                                   receiver: receiver, sessionID: UUID())
    }
}

@Test func openFailsWhenSenderPublicKeyIsSwapped() throws {
    // Negativtest: Ein gültiger Kurvenpunkt eines DRITTEN Schlüssels an Stelle des tatsächlichen
    // Senders darf nicht öffnen. Hier scheitert `open` bereits auf ECDH-Ebene — der getauschte
    // Sender-Key ändert das gemeinsame Geheimnis selbst. Die zusätzliche HKDF-`sharedInfo`-Bindung
    // beider Public Keys (W2) ist Defense-in-Depth/Domain-Separation, aber isoliert nicht durch
    // diesen Test nachweisbar.
    let receiver = PairingCrypto.makeKeyPair()
    let attacker = PairingCrypto.makeKeyPair()
    let session = UUID()
    let sealedResult = try PairingCrypto.seal(Data("x".utf8), toReceiverPublicKey: receiver.publicKeyRaw,
                                              sessionID: session)
    #expect(throws: PairingCryptoError.openFailed) {
        _ = try PairingCrypto.open(sealed: sealedResult.sealed, senderPublicKey: attacker.publicKeyRaw,
                                   receiver: receiver, sessionID: session)
    }
}

@Test func openFailsWhenSealedCiphertextIsTampered() throws {
    // Belegt die AEAD-Schutzwirkung: Ein gekipptes Byte im Chiffrat muss die Tag-Prüfung
    // von ChaChaPoly zum Scheitern bringen, statt stillschweigend falsche Klartexte zu liefern.
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let sealedResult = try PairingCrypto.seal(Data("secret-bundle".utf8),
                                              toReceiverPublicKey: receiver.publicKeyRaw, sessionID: session)
    var tampered = sealedResult.sealed
    tampered[tampered.count - 1] ^= 0x01
    #expect(throws: PairingCryptoError.openFailed) {
        _ = try PairingCrypto.open(sealed: tampered, senderPublicKey: sealedResult.senderPublicKey,
                                   receiver: receiver, sessionID: session)
    }
}

@Test func sealFailsWithMalformedReceiverPublicKey() {
    // Ein Public Key mit falscher Byte-Länge (X25519 erwartet 32 Byte) muss beim Konstruieren
    // des Curve25519-Keys scheitern, bevor überhaupt ein ECDH versucht wird.
    #expect(throws: PairingCryptoError.badKey) {
        _ = try PairingCrypto.seal(Data("x".utf8), toReceiverPublicKey: Data(count: 16), sessionID: UUID())
    }
}

@Test func openFailsWithMalformedSenderPublicKey() throws {
    // Analog zu `sealFailsWithMalformedReceiverPublicKey`, nur auf der Open-Seite: ein
    // fehlerhaft langer Sender-Public-Key muss vor dem ECDH als `badKey` erkannt werden.
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let sealedResult = try PairingCrypto.seal(Data("x".utf8), toReceiverPublicKey: receiver.publicKeyRaw,
                                              sessionID: session)
    #expect(throws: PairingCryptoError.badKey) {
        _ = try PairingCrypto.open(sealed: sealedResult.sealed, senderPublicKey: Data([0x00]),
                                   receiver: receiver, sessionID: session)
    }
}

// MARK: - Sicherheits-Audit: `authenticateControl`/`verifyControl` für `.ack`
//
// Analog zu den `seal`/`open`-Negativtests oben (insb. `openFailsWhenSenderPublicKeyIsSwapped`).
// Hinweis zur Abdeckung: `PairingControlKind` hat aktuell nur den einen Fall `.ack` (Basis-Scope,
// s. Backlog B-520) — ein Test für „anderer `kind`" ist damit strukturell nicht konstruierbar, ohne
// eigens einen zweiten, in der Produktion nie verwendeten Fall einzuführen. Stattdessen zusätzlich
// abgedeckt: Bindung an die Sitzungs-ID (`verifyControlFailsWhenSessionIDDiffers`), die denselben
// Domain-Separation-Zweck erfüllt wie die `kind`-Bindung im HMAC-Kontext.

@Test func verifyControlAcceptsGenuineAuthenticateControlTag() throws {
    let receiver = PairingCrypto.makeKeyPair()
    let session = UUID()
    let auth = try PairingCrypto.authenticateControl(
        kind: .ack, toReceiverPublicKey: receiver.publicKeyRaw, sessionID: session
    )
    // Wirft nicht — positiver Kontrollfall zu den drei Negativtests unten.
    try PairingCrypto.verifyControl(
        kind: .ack, senderPublicKey: auth.senderPublicKey, tag: auth.tag, receiver: receiver, sessionID: session
    )
}

@Test func verifyControlFailsWithWrongReceiver() throws {
    // Sicherheitskern: ein Angreifer, der den ECHTEN Empfänger-Public-Key (aus dem QR)
    // nicht kennt und stattdessen gegen ein EIGENES Schlüsselpaar authentifiziert (weil er nie
    // gescannt hat), kann keinen für den ECHTEN Empfänger gültigen Tag erzeugen.
    let receiver = PairingCrypto.makeKeyPair()
    let attacker = PairingCrypto.makeKeyPair()
    let session = UUID()
    let auth = try PairingCrypto.authenticateControl(
        kind: .ack, toReceiverPublicKey: attacker.publicKeyRaw, sessionID: session
    )
    #expect(throws: PairingCryptoError.authFailed) {
        try PairingCrypto.verifyControl(
            kind: .ack, senderPublicKey: auth.senderPublicKey, tag: auth.tag, receiver: receiver, sessionID: session
        )
    }
}

@Test func verifyControlFailsWhenSenderPublicKeyIsSwapped() throws {
    // Analog zu `openFailsWhenSenderPublicKeyIsSwapped`: ein gültiger Kurvenpunkt eines DRITTEN
    // Schlüssels an Stelle des tatsächlichen Senders darf nicht verifizieren — der getauschte
    // Sender-Key ändert das über ECDH gebildete gemeinsame Geheimnis selbst.
    let receiver = PairingCrypto.makeKeyPair()
    let attacker = PairingCrypto.makeKeyPair()
    let session = UUID()
    let auth = try PairingCrypto.authenticateControl(
        kind: .ack, toReceiverPublicKey: receiver.publicKeyRaw, sessionID: session
    )
    #expect(throws: PairingCryptoError.authFailed) {
        try PairingCrypto.verifyControl(
            kind: .ack, senderPublicKey: attacker.publicKeyRaw, tag: auth.tag, receiver: receiver, sessionID: session
        )
    }
}

@Test func verifyControlFailsWhenSessionIDDiffers() throws {
    // Bindet die Sitzungs-ID in den HMAC-Kontext (wie `symmetricKey`/`aad` bei `seal`/`open`) — ein
    // Tag für eine ANDERE Sitzung darf nicht verifizieren, selbst mit korrektem Empfänger-/Sender-Key.
    let receiver = PairingCrypto.makeKeyPair()
    let auth = try PairingCrypto.authenticateControl(
        kind: .ack, toReceiverPublicKey: receiver.publicKeyRaw, sessionID: UUID()
    )
    #expect(throws: PairingCryptoError.authFailed) {
        try PairingCrypto.verifyControl(
            kind: .ack, senderPublicKey: auth.senderPublicKey, tag: auth.tag, receiver: receiver, sessionID: UUID()
        )
    }
}
