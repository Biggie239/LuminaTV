import Testing
import Foundation
@testable import IPTVPairing

@Test func frameEncodesABigEndianLengthPrefixFollowedByTheBody() throws {
    let framed = try LengthPrefixFraming.frame(Data("hello".utf8))
    let length = LengthPrefixFraming.decodeLength(framed.prefix(4))
    #expect(length == 5)
    #expect(framed.dropFirst(4) == Data("hello".utf8))
}

/// `frame()` darf keine ungültige Länge stillschweigend erzeugen,
/// sobald reale Payloads über `NetworkPairingTransport` durch den Pfad laufen — muss stattdessen werfen.
@Test func frameRejectsOversizedPayload() throws {
    let oversized = Data(repeating: 0, count: LengthPrefixFraming.maxFrameLength + 1)
    #expect(throws: LengthPrefixFraming.FramingError.frameTooLarge) {
        _ = try LengthPrefixFraming.frame(oversized)
    }
}

/// #8-Fix: `frame(_:)` durfte bisher einen 0-Byte-Frame erzeugen, den
/// `validate(length:)` auf der Empfangsseite sofort verworfen hätte (`validateRejectsZeroLength`
/// unten) — beide Enden müssen dieselbe Vorstellung von "gültig" teilen.
@Test func frameRejectsEmptyPayload() throws {
    #expect(throws: LengthPrefixFraming.FramingError.invalidFrame) {
        _ = try LengthPrefixFraming.frame(Data())
    }
}

// MARK: - K4: `validate(length:)` — die von `NWConnectionPairingChannel.receive()` genutzte,
// GEMEINSAME Grenzprüfung für eine vom Draht dekodierte Länge (VOR dem eigentlichen Body-Read).

@Test func validateAcceptsLengthsWithinBounds() throws {
    try LengthPrefixFraming.validate(length: 1)
    try LengthPrefixFraming.validate(length: UInt32(LengthPrefixFraming.maxFrameLength))
}

@Test func validateRejectsZeroLength() throws {
    // K4: vier Null-Bytes von IRGENDEINEM LAN-Gerät (unauthentifiziert vor der Verschlüsselung)
    // dekodieren zu `length == 0` — das darf NICHT als "leerer, aber gültiger Body" durchgehen,
    // sonst landet der Aufrufer bei `receive(minimumIncompleteLength: 0, maximumLength: 0)`
    // (potenziell fernauslösbarer Crash).
    #expect(throws: LengthPrefixFraming.FramingError.invalidFrame) {
        try LengthPrefixFraming.validate(length: 0)
    }
}

@Test func validateRejectsOversizedLength() throws {
    #expect(throws: LengthPrefixFraming.FramingError.frameTooLarge) {
        try LengthPrefixFraming.validate(length: UInt32(LengthPrefixFraming.maxFrameLength + 1))
    }
}
