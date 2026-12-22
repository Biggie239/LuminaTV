import CryptoKit
import Foundation
import Testing
@testable import IPTVPresence

private let sample = PresencePayload(
    deviceID: PresenceDeviceID(UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!),
    deviceName: "iPhone",
    activity: .playing(accounts: ["abc"], startedAt: Date(timeIntervalSince1970: 1_800_000_000)),
    revision: 1
)

private let fixedKey = SymmetricKey(data: Data(repeating: 7, count: 32))

@Test func sealOpenRoundTrip() throws {
    let sealed = try PresenceSealing.seal(sample, key: fixedKey)
    #expect(sealed.keyID == PresenceKeyID.make(for: fixedKey))
    #expect(try PresenceSealing.openPresence(sealed, key: fixedKey) == sample)
}

@Test func ciphertextHidesAccountDigest() throws {
    let sealed = try PresenceSealing.seal(sample, key: fixedKey)
    #expect(sealed.combined.range(of: Data("abc".utf8)) == nil)
    #expect(sealed.combined.range(of: Data("iPhone".utf8)) == nil)
}

@Test func keyIDDerivationIsStable() {
    // Festwert: 8 Byte von SHA-256(0x07 * 32), hex.
    let expected = SHA256.hash(data: Data(repeating: 7, count: 32)).prefix(8).map { String(format: "%02x", $0) }.joined()
    #expect(PresenceKeyID.make(for: fixedKey) == expected)
    #expect(PresenceKeyID.make(for: fixedKey).count == 16)
    #expect(PresenceKeyID.make(for: SymmetricKey(data: Data(repeating: 8, count: 32))) != expected)
}

@Test func wrongKeyIsRejectedAsKeyIDMismatch() throws {
    let sealed = try PresenceSealing.seal(sample, key: fixedKey)
    let other = SymmetricKey(size: .bits256)
    #expect(throws: PresenceSealingError.keyIDMismatch) { try PresenceSealing.openPresence(sealed, key: other) }
}

@Test func forgedKeyIDWithWrongKeyFailsAuthentication() throws {
    let other = SymmetricKey(size: .bits256)
    var sealed = try PresenceSealing.seal(sample, key: other)
    sealed.keyID = PresenceKeyID.make(for: fixedKey)
    #expect(throws: PresenceSealingError.authenticationFailed) { try PresenceSealing.openPresence(sealed, key: fixedKey) }
}

@Test func wrongExtraAADFails() throws {
    let sealed = try PresenceSealing.seal(sample, key: fixedKey, extraAAD: Data([1, 2, 3]))
    #expect(try PresenceSealing.openPresence(sealed, key: fixedKey, extraAAD: Data([1, 2, 3])) == sample)
    #expect(throws: PresenceSealingError.authenticationFailed) {
        try PresenceSealing.openPresence(sealed, key: fixedKey, extraAAD: Data([1, 2, 4]))
    }
    #expect(throws: PresenceSealingError.authenticationFailed) {
        try PresenceSealing.openPresence(sealed, key: fixedKey)
    }
}

@Test func wrongMessageKindFails() throws {
    let sealed = try PresenceSealing.seal(sample, kind: .presence, key: fixedKey)
    #expect(throws: PresenceSealingError.authenticationFailed) {
        try PresenceSealing.open(PresencePayload.self, from: sealed, kind: .yieldReply, key: fixedKey)
    }
}

@Test func tamperedCiphertextFails() throws {
    var sealed = try PresenceSealing.seal(sample, key: fixedKey)
    sealed.combined[sealed.combined.count / 2] ^= 0x01
    #expect(throws: PresenceSealingError.authenticationFailed) { try PresenceSealing.openPresence(sealed, key: fixedKey) }
}

@Test func tamperedVersionFails() throws {
    // Version 1 -> künstlich 0 wird abgewiesen, höhere Version als unterstützt ebenso.
    var sealed = try PresenceSealing.seal(sample, key: fixedKey)
    sealed.version = PresenceProtocol.currentVersion + 1
    #expect(throws: PresenceSealingError.unsupportedVersion(PresenceProtocol.currentVersion + 1)) {
        try PresenceSealing.openPresence(sealed, key: fixedKey)
    }
}

@Test func truncatedCiphertextIsMalformed() throws {
    var sealed = try PresenceSealing.seal(sample, key: fixedKey)
    sealed.combined = Data(sealed.combined.prefix(5))
    #expect(throws: PresenceSealingError.malformed) { try PresenceSealing.openPresence(sealed, key: fixedKey) }
}

@Test func sealedEnvelopeSurvivesJSON() throws {
    let sealed = try PresenceSealing.seal(sample, key: fixedKey)
    let decoded = try JSONDecoder().decode(SealedPresence.self, from: JSONEncoder().encode(sealed))
    #expect(try PresenceSealing.openPresence(decoded, key: fixedKey) == sample)
}

@Test func openPresenceRejectsPayloadVersionProblems() throws {
    let cases: [(Int, PresenceSealingError)] = [
        (PresenceProtocol.currentVersion + 1, .unsupportedVersion(PresenceProtocol.currentVersion + 1)),
        (0, .invalidPayloadVersion(0)),
        (-3, .invalidPayloadVersion(-3)),
    ]
    for (innerVersion, expected) in cases {
        var payload = sample
        payload.protocolVersion = innerVersion
        let sealed = try PresenceSealing.seal(payload, key: fixedKey)
        #expect(throws: expected) { try PresenceSealing.openPresence(sealed, key: fixedKey) }
    }
}

@Test func perAccountStartTimesSurviveSealing() throws {
    let payload = PresencePayload(
        deviceID: sample.deviceID, deviceName: "iPad",
        activity: PresenceActivity(playback: PresenceClaim(startedAtByAccount: [
            "x": Date(timeIntervalSince1970: 1_800_000_100), "y": Date(timeIntervalSince1970: 1_800_000_300)
        ])),
        revision: 2
    )
    let opened = try PresenceSealing.openPresence(PresenceSealing.seal(payload, key: fixedKey), key: fixedKey)
    #expect(opened.activity.playback?.startedAt(for: "x") == Date(timeIntervalSince1970: 1_800_000_100))
    #expect(opened.activity.playback?.startedAt(for: "y") == Date(timeIntervalSince1970: 1_800_000_300))
}

@Test func messagesInTheOldVersionOneFormatAreRejected() throws {
    let sealed = try PresenceSealing.seal(sample, kind: .presence, key: fixedKey, version: 1)
    #expect(throws: PresenceSealingError.unsupportedVersion(1)) {
        try PresenceSealing.openPresence(sealed, key: fixedKey)
    }
}
