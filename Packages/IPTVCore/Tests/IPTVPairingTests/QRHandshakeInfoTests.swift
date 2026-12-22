import Testing
import Foundation
@testable import IPTVPairing

@Test func qrHandshakeInfoRoundTrips() throws {
    let info = QRHandshakeInfo(version: PairingProtocol.version,
                              receiverPublicKey: Data(repeating: 0xAB, count: 32),
                              serviceName: "LuminaTV-8F3A",
                              sessionID: UUID())
    #expect(try QRHandshakeInfo.decoded(from: info.encodedString()) == info)
}

@Test func qrHandshakeInfoRejectsUnsupportedVersion() throws {
    let info = QRHandshakeInfo(version: 99, receiverPublicKey: Data(repeating: 1, count: 32),
                              serviceName: "x", sessionID: UUID())
    #expect(throws: PairingDecodingError.unsupportedVersion(99)) {
        _ = try QRHandshakeInfo.decoded(from: info.encodedString())
    }
}
