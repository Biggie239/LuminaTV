import Foundation

/// Nur Secrets senden, die die Apple TV BRAUCHT und das iPhone HAT — Schnittmenge über `sourceID`.
public enum PairingSelection {
    public static func secretsToSend(needed: Set<UUID>, available: [UUID: Data]) -> [UUID: Data] {
        available.filter { needed.contains($0.key) }
    }
}
