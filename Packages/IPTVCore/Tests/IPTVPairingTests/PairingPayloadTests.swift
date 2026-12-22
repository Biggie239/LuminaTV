import Testing
import Foundation
@testable import IPTVPairing

@Test func payloadRoundTripsSecretsBySourceID() throws {
    let a = UUID(); let b = UUID()
    let payload = PairingPayload(secretsBySourceID: [a: Data("m3u-url".utf8), b: Data("{\"x\":1}".utf8)])
    let decoded = try PairingPayload.decoded(from: payload.encoded())
    #expect(decoded == payload)
}
