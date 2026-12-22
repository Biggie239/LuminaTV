import Foundation
import Testing
@testable import IPTVSync

@Suite struct ParentalPINTests {
    @Test(arguments: ["0000", "1234", "9999", "0007"])
    func fourAsciiDigitsAreAccepted(input: String) {
        #expect(ParentalPIN(input) != nil)
    }

    @Test(arguments: ["", "1", "123", "12345", "12a4", " 123", "123 ", "12-4", "١٢٣٤", "１２３４", "12\n3", "🔢🔢🔢🔢"])
    func everythingElseIsRejected(input: String) {
        #expect(ParentalPIN(input) == nil)
    }

    @Test func neverRevealsDigits() throws {
        let pin = try #require(ParentalPIN("4711"))
        var dumped = ""
        dump(pin, to: &dumped)
        for text in [pin.description, pin.debugDescription, "\(pin)", String(reflecting: pin), dumped] {
            #expect(!text.contains("4711"))
        }
    }
}

@Suite struct PINHasherTests {
    private let saltA = Data(repeating: 0x01, count: 16)
    private let saltB = Data(repeating: 0x02, count: 16)
    /// Wenig Runden genügen, wo nicht die Iterationszahl geprüft wird — das hält die Tests schnell.
    private let fast = 1_000

    private func pin(_ digits: String) throws -> ParentalPIN {
        try #require(ParentalPIN(digits))
    }

    @Test func sameSaltSamePinGivesSameHash() throws {
        let one = try PINHasher.makeRecord(for: pin("1234"), salt: saltA, iterations: fast)
        let two = try PINHasher.makeRecord(for: pin("1234"), salt: saltA, iterations: fast)
        #expect(one == two)
        #expect(one.hash.count == PINHasher.hashLength)
    }

    @Test func otherSaltGivesOtherHash() throws {
        let one = try PINHasher.makeRecord(for: pin("1234"), salt: saltA, iterations: fast)
        let two = try PINHasher.makeRecord(for: pin("1234"), salt: saltB, iterations: fast)
        #expect(one.hash != two.hash)
    }

    @Test func otherPinGivesOtherHash() throws {
        let one = try PINHasher.makeRecord(for: pin("1234"), salt: saltA, iterations: fast)
        let two = try PINHasher.makeRecord(for: pin("1235"), salt: saltA, iterations: fast)
        #expect(one.hash != two.hash)
    }

    @Test func iterationsChangeTheHashAndComeFromTheRecord() throws {
        let few = try PINHasher.makeRecord(for: pin("1234"), salt: saltA, iterations: fast)
        let more = try PINHasher.makeRecord(for: pin("1234"), salt: saltA, iterations: fast + 1)
        #expect(few.hash != more.hash)
        // Beide Datensätze prüfen mit ihren EIGENEN Parametern, nicht mit den aktuellen Vorgaben.
        #expect(PINHasher.verify(try pin("1234"), against: few))
        #expect(PINHasher.verify(try pin("1234"), against: more))
        #expect(few.iterations == fast && more.iterations == fast + 1)
    }

    @Test func knownAnswerPBKDF2() throws {
        // Gegenprobe mit unabhängig berechnetem Wert (Python hashlib.pbkdf2_hmac, sha256, 1000 Runden).
        let record = try PINHasher.makeRecord(for: pin("1234"), salt: saltA, iterations: 1_000)
        #expect(record.hash.map { String(format: "%02x", $0) }.joined() == Self.expectedHex)
    }

    // Python: hashlib.pbkdf2_hmac("sha256", b"1234", bytes([1])*16, 1000).hex()
    private static let expectedHex = "8b39bc74dae21973e681a272cedb9951bc533ff81a22990a4bd627fed4cc791a"

    @Test func verifyAcceptsRightAndRejectsWrongPin() throws {
        let record = try PINHasher.makeRecord(for: pin("1234"), iterations: fast)
        #expect(PINHasher.verify(try pin("1234"), against: record))
        #expect(!PINHasher.verify(try pin("1235"), against: record))
    }

    @Test func freshRecordsUseFreshSalt() throws {
        let one = try PINHasher.makeRecord(for: pin("1234"), iterations: fast)
        let two = try PINHasher.makeRecord(for: pin("1234"), iterations: fast)
        #expect(one.salt.count == PINHasher.saltLength)
        #expect(one.salt != two.salt)
        #expect(one.version == PINHasher.currentVersion)
    }

    @Test func defaultsUseCurrentIterations() throws {
        let record = try PINHasher.makeRecord(for: pin("1234"), salt: saltA)
        #expect(record.iterations == PINHasher.currentIterations)
    }

    @Test func recordSurvivesJSONRoundTrip() throws {
        let record = try PINHasher.makeRecord(for: pin("1234"), salt: saltA, iterations: fast)
        let decoded = try JSONDecoder().decode(PINRecord.self, from: JSONEncoder().encode(record))
        #expect(decoded == record)
        #expect(PINHasher.verify(try pin("1234"), against: decoded))
    }

    @Test func implausibleRecordsNeverVerify() throws {
        let good = try PINHasher.makeRecord(for: pin("1234"), salt: saltA, iterations: fast)
        let broken = [
            PINRecord(version: 2, iterations: good.iterations, salt: good.salt, hash: good.hash),
            PINRecord(version: 1, iterations: 0, salt: good.salt, hash: good.hash),
            PINRecord(version: 1, iterations: PINHasher.maxAcceptedIterations + 1, salt: good.salt, hash: good.hash),
            PINRecord(version: 1, iterations: good.iterations, salt: Data(count: 8), hash: good.hash),
            PINRecord(version: 1, iterations: good.iterations, salt: good.salt, hash: Data(count: 31))
        ]
        for record in broken {
            #expect(!record.isSupported)
            #expect(!PINHasher.verify(try pin("1234"), against: record))
        }
        #expect(good.isSupported)
    }

    @Test func invalidParametersAreRejectedWhenCreating() throws {
        #expect(throws: PINHasherError.invalidParameters) {
            try PINHasher.makeRecord(for: pin("1234"), salt: Data(count: 4), iterations: fast)
        }
        #expect(throws: PINHasherError.invalidParameters) {
            try PINHasher.makeRecord(for: pin("1234"), salt: saltA, iterations: 0)
        }
    }

    @Test func constantTimeComparisonMatchesEquality() {
        let base = Data([1, 2, 3, 4])
        #expect(PINHasher.constantTimeEquals(base, Data([1, 2, 3, 4])))
        for position in 0..<4 {
            var other = base
            other[position] ^= 0x80
            #expect(!PINHasher.constantTimeEquals(base, other))
        }
        #expect(!PINHasher.constantTimeEquals(base, Data([1, 2, 3])))
        #expect(PINHasher.constantTimeEquals(Data(), Data()))
    }
}
