import CommonCrypto
import Foundation
import Security

/// Gespeicherter Prüfwert der PIN — enthält nie die PIN selbst. Alle Parameter reisen mit,
/// damit ein späterer Build die Iterationszahl erhöhen kann, ohne bestehende Datensätze zu
/// entwerten (`verify` liest sie aus dem Datensatz, nicht aus den aktuellen Vorgaben).
public struct PINRecord: Codable, Sendable, Equatable {
    /// Fassung des Verfahrens (1 = PBKDF2-HMAC-SHA256, 32 Byte Ausgabe).
    public let version: Int
    public let iterations: Int
    public let salt: Data
    public let hash: Data

    public init(version: Int, iterations: Int, salt: Data, hash: Data) {
        self.version = version
        self.iterations = iterations
        self.salt = salt
        self.hash = hash
    }

    /// Ob dieser Build das Verfahren des Datensatzes kennt. Ein unbekannter Datensatz darf
    /// nie überschrieben werden — der Aufrufer muss ihn als „gesetzt, aber nicht prüfbar" führen.
    public var isSupported: Bool { PINHasher.supports(self) }
}

public enum PINHasherError: Error, Equatable {
    case randomGenerationFailed
    case invalidParameters
    case derivationFailed
}

/// PBKDF2-HMAC-SHA256 über CommonCrypto — keine zusätzliche Abhängigkeit.
///
/// **Iterationszahl 300 000.** Gemessen auf einem Apple-Silicon-Mac dauert eine Ableitung bei
/// 600 000 Runden rund 70 ms, bei 300 000 rund 35 ms. Der Apple TV rechnet langsamer (A-Chip,
/// Taktbremse); mit Faktor vier Sicherheitsabstand bleibt die Entsperrung bei 300 000 Runden
/// deutlich unter 300 ms, bei 600 000 würde sie diese Grenze auf älteren Geräten reißen.
/// Eine vierstellige PIN hat nur 10 000 Werte; die Iterationszahl bremst einen Angriff auf eine
/// ausgelesene Datei nur linear — der eigentliche Schutz sind Schlüsselbund und Wartezeiten
/// (`PINAttemptPolicy`). Deshalb wiegt hier die Bedienlatenz schwerer als ein höherer Wert.
public enum PINHasher {
    public static let currentVersion = 1
    public static let currentIterations = 300_000
    public static let saltLength = 16
    public static let hashLength = 32
    /// Obergrenze für Datensätze aus dem Schlüsselbund: Ein manipulierter Wert dürfte die App
    /// sonst beim Entsperren minutenlang rechnen lassen.
    static let maxAcceptedIterations = 10_000_000

    /// Neuer Datensatz mit frischem Zufallssalz.
    public static func makeRecord(
        for pin: ParentalPIN, iterations: Int = currentIterations
    ) throws -> PINRecord {
        var salt = Data(count: saltLength)
        let status = salt.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, saltLength, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { throw PINHasherError.randomGenerationFailed }
        return try makeRecord(for: pin, salt: salt, iterations: iterations)
    }

    /// Datensatz mit vorgegebenem Salz — für Tests, damit Ableitung und Vergleich reproduzierbar sind.
    static func makeRecord(
        for pin: ParentalPIN, salt: Data, iterations: Int = currentIterations
    ) throws -> PINRecord {
        guard (1...maxAcceptedIterations).contains(iterations), salt.count == saltLength else {
            throw PINHasherError.invalidParameters
        }
        let hash = try derive(pin: pin, salt: salt, iterations: iterations)
        return PINRecord(version: currentVersion, iterations: iterations, salt: salt, hash: hash)
    }

    /// Prüft die PIN gegen den Datensatz, mit den Parametern des Datensatzes. Ein unbekannter
    /// oder unplausibler Datensatz gilt als „stimmt nicht" (fail-closed).
    public static func verify(_ pin: ParentalPIN, against record: PINRecord) -> Bool {
        guard supports(record),
              let derived = try? derive(pin: pin, salt: record.salt, iterations: record.iterations)
        else { return false }
        return constantTimeEquals(derived, record.hash)
    }

    static func supports(_ record: PINRecord) -> Bool {
        record.version == currentVersion
            && (1...maxAcceptedIterations).contains(record.iterations)
            && record.salt.count == saltLength
            && record.hash.count == hashLength
    }

    /// Vergleich ohne frühen Ausstieg: Die Laufzeit hängt nicht davon ab, wo die Werte abweichen.
    static func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (left, right) in zip(lhs, rhs) { difference |= left ^ right }
        return difference == 0
    }

    private static func derive(pin: ParentalPIN, salt: Data, iterations: Int) throws -> Data {
        let password = Array(pin.digits.utf8)
        var output = [UInt8](repeating: 0, count: hashLength)
        let status = password.withUnsafeBufferPointer { passwordBuffer in
            salt.withUnsafeBytes { saltBuffer in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBuffer.baseAddress.map {
                        UnsafeRawPointer($0).assumingMemoryBound(to: Int8.self)
                    },
                    password.count,
                    saltBuffer.bindMemory(to: UInt8.self).baseAddress,
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(iterations),
                    &output,
                    output.count
                )
            }
        }
        guard status == kCCSuccess else { throw PINHasherError.derivationFailed }
        return Data(output)
    }
}
