import Foundation

/// Ergebnis der Geräteprüfung (Gerätecode oder Face ID) für „PIN vergessen?".
public enum DeviceOwnerAuthenticationResult: Sendable, Equatable {
    case succeeded
    /// Der Nutzer hat abgebrochen.
    case cancelled
    /// Die Prüfung ist fehlgeschlagen (falscher Code, gesperrt, Systemfehler).
    case failed
    /// Auf dem Gerät ist kein Gerätecode gesetzt.
    case unavailable
}

/// Prüfung, dass der Gerätebesitzer anwesend ist (B-876, ADR 0010). Das Paket kennt nur dieses
/// Protokoll; die Umsetzung mit LocalAuthentication liegt in `Apple/iOS/` — das Paket importiert
/// das Framework bewusst nicht (tvOS hat es nicht).
public protocol DeviceOwnerAuthenticating: Sendable {
    /// Ob auf dem Gerät ein Gerätecode gesetzt ist. Ohne ihn lässt sich keine PIN einrichten:
    /// Sonst könnte jeder die PIN über „PIN vergessen?" ersetzen, ohne etwas zu wissen.
    func isDevicePasscodeSet() async -> Bool

    /// Fragt Gerätecode oder Face ID ab. `reason` ist der angezeigte, lokalisierte Grund.
    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult

    /// Welche Biometrie eingerichtet und nutzbar ist. Voreinstellung unten: `.none`.
    func availableBiometry() async -> DeviceBiometryKind

    /// Fragt **nur** Face ID oder Touch ID ab, nie den Gerätecode. Voreinstellung unten: `.unavailable`.
    func authenticateWithBiometrics(reason: String, fallbackTitle: String) async -> DeviceOwnerAuthenticationResult
}

/// Welche Biometrie das Gerät zum Entsperren des Jugendschutzes anbietet (Nachtrag 2026-11-18).
public enum DeviceBiometryKind: Sendable, Equatable {
    /// Keine eingerichtete Biometrie (oder Apple TV): Es gibt nur die PIN.
    case none
    case faceID
    case touchID
}

/// Entsperren per Biometrie (Nachtrag 2026-11-18, Nutzerentscheid: **nur** Face ID/Touch ID, kein
/// Gerätecode-Rückfall — der Rückfall ist die Jugendschutz-PIN). Getrennt von `authenticate`, das
/// für „PIN vergessen?" bewusst auch den Gerätecode annimmt.
///
/// Die Voreinstellung ist „nicht vorhanden": Ein Konformer, der nichts dazu sagt, bietet keine
/// Biometrie an (fehlender Schalter heißt aus).
public extension DeviceOwnerAuthenticating {
    func availableBiometry() async -> DeviceBiometryKind { .none }

    /// `fallbackTitle` ist der Knopf im Systemdialog, der zur PIN zurückführt; er meldet `.cancelled`.
    func authenticateWithBiometrics(reason: String, fallbackTitle: String) async -> DeviceOwnerAuthenticationResult {
        .unavailable
    }
}
