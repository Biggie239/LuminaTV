import Foundation
import Testing
@testable import IPTVPresence

private let sample = PresencePayload(
    deviceID: PresenceDeviceID(UUID(uuidString: "00000000-0000-0000-0000-0000000000BB")!),
    deviceName: "Apple TV",
    activity: PresenceActivity(
        playback: PresenceClaim(accounts: ["x"], startedAt: Date(timeIntervalSince1970: 1_800_000_000.5)),
        download: nil
    ),
    revision: 1
)

@Test func codecRoundTripsAllMessages() throws {
    let messages: [PresenceMessage] = [
        .presence(sample),
        .yieldRequest(account: "x", reason: .playback),
        .yieldReply(.granted),
        .yieldReply(.refused),
        .yieldReply(.notApplicable),
    ]
    for message in messages {
        #expect(try PresenceMessageCodec.decode(PresenceMessageCodec.encode(message)) == message)
    }
}

@Test func codecRejectsNewerVersion() throws {
    let data = try PresenceMessageCodec.encode(.yieldReply(.granted), version: PresenceProtocol.currentVersion + 1)
    #expect(throws: PresenceCodecError.unsupportedVersion(PresenceProtocol.currentVersion + 1)) {
        try PresenceMessageCodec.decode(data)
    }
}

@Test func codecRejectsUnknownKind() {
    let data = Data(#"{"version":2,"kind":"teleport"}"#.utf8)
    #expect(throws: PresenceCodecError.unknownKind("teleport")) { try PresenceMessageCodec.decode(data) }
}

@Test func codecRejectsMissingFieldsAndGarbage() {
    #expect(throws: PresenceCodecError.malformed) {
        try PresenceMessageCodec.decode(Data(#"{"version":2,"kind":"yieldRequest"}"#.utf8))
    }
    #expect(throws: PresenceCodecError.malformed) { try PresenceMessageCodec.decode(Data("nope".utf8)) }
}

@Test func framingRoundTripAndLimits() throws {
    let body = Data("hallo".utf8)
    let framed = try PresenceFraming.frame(body)
    #expect(framed.count == 4 + body.count)
    #expect(try PresenceFraming.bodyLength(header: framed.prefix(4)) == body.count)
    #expect(framed.suffix(from: framed.startIndex + 4) == body)

    #expect(throws: PresenceCodecError.invalidFrame) { try PresenceFraming.frame(Data()) }
    #expect(throws: PresenceCodecError.frameTooLarge) {
        try PresenceFraming.frame(Data(count: PresenceFraming.maxFrameLength + 1))
    }
    #expect(throws: PresenceCodecError.invalidFrame) { try PresenceFraming.bodyLength(header: Data([0, 0, 0, 0])) }
    #expect(throws: PresenceCodecError.invalidFrame) { try PresenceFraming.bodyLength(header: Data([0, 0])) }
    #expect(throws: PresenceCodecError.frameTooLarge) {
        try PresenceFraming.bodyLength(header: Data([0xFF, 0xFF, 0xFF, 0xFF]))
    }
}

@Test func payloadCodableKeepsDeviceIDAndDates() throws {
    let data = try JSONEncoder().encode(sample)
    #expect(try JSONDecoder().decode(PresencePayload.self, from: data) == sample)
}

@Test func codecRejectsPayloadVersionProblems() throws {
    var newer = sample
    newer.protocolVersion = PresenceProtocol.currentVersion + 1
    #expect(throws: PresenceCodecError.unsupportedVersion(PresenceProtocol.currentVersion + 1)) {
        try PresenceMessageCodec.decode(PresenceMessageCodec.encode(.presence(newer)))
    }
    var invalid = sample
    invalid.protocolVersion = 0
    #expect(throws: PresenceCodecError.invalidVersion(0)) {
        try PresenceMessageCodec.decode(PresenceMessageCodec.encode(.presence(invalid)))
    }
}

@Test func codecRejectsInnerOuterVersionMismatch() throws {
    // Umschlag nennt Version 1, die Nutzlast behauptet etwas anderes. Mit currentVersion == 1 ist
    // das nur über eine Nutzlast mit anderer Version erreichbar, die oben schon abgewiesen wird;
    // hier prüfen wir die zentrale Regel direkt.
    #expect(PresenceVersionCheck.validate(inner: 1, outer: 2) == .mismatch(outer: 2, inner: 1))
    #expect(PresenceVersionCheck.validate(inner: 1, outer: 1) == .ok)
}

@Test func codecRejectsTheOldVersionOneFormat() throws {
    let data = try PresenceMessageCodec.encode(.yieldReply(.granted), version: 1)
    #expect(throws: PresenceCodecError.unsupportedVersion(1)) {
        try PresenceMessageCodec.decode(data)
    }
}
