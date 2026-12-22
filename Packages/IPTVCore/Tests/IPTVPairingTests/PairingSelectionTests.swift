import Testing
import Foundation
@testable import IPTVPairing

@Test func selectionIsIntersectionOfNeededAndAvailable() {
    let a = UUID(); let b = UUID(); let c = UUID()
    let out = PairingSelection.secretsToSend(needed: [a, b], available: [a: Data([1]), c: Data([3])])
    #expect(out == [a: Data([1])])
}
