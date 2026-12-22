import DeviceCheck
import Foundation

/// Apples Echtheitsprüfung, in async/await gewickelt.
///
/// Verfügbar ab iOS 14 und **tvOS 15** — im tvOS-SDK des Projekts ist
/// `DCAppAttestService` deklariert. `isSupported` bleibt trotzdem die
/// maßgebliche Auskunft: Sie beantwortet die Frage für dieses konkrete Gerät,
/// nicht für die Plattform.
///
/// **Warum `.shared` in jeder Methode statt einmal gespeichert:**
/// `DCAppAttestService` ist nicht als `Sendable` gekennzeichnet. Ihn in einem
/// `Sendable`-Typ abzulegen wäre unter Swift 6 nur mit einer Ausnahme möglich —
/// und die wäre eine Behauptung über fremden Code, die ich nicht belegen kann.
/// Der Zugriff auf den Singleton an Ort und Stelle umgeht das Problem, statt es
/// zu überstimmen. Die Naht für Tests ist ohnehin `AttestationProviding`, nicht
/// dieser Typ.
public struct DeviceCheckAttestation: AttestationProviding {
    public init() {}

    public var isSupported: Bool { DCAppAttestService.shared.isSupported }

    public func generateKey() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DCAppAttestService.shared.generateKey { keyID, error in
                if let keyID {
                    continuation.resume(returning: keyID)
                } else {
                    continuation.resume(throwing: error ?? KeyVendingError.unsupported)
                }
            }
        }
    }

    public func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DCAppAttestService.shared.attestKey(keyID, clientDataHash: clientDataHash) { attestation, error in
                if let attestation {
                    continuation.resume(returning: attestation)
                } else {
                    continuation.resume(throwing: error ?? KeyVendingError.unavailable)
                }
            }
        }
    }

    public func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DCAppAttestService.shared.generateAssertion(keyID, clientDataHash: clientDataHash) { assertion, error in
                if let assertion {
                    continuation.resume(returning: assertion)
                } else {
                    continuation.resume(throwing: error ?? KeyVendingError.unavailable)
                }
            }
        }
    }
}
