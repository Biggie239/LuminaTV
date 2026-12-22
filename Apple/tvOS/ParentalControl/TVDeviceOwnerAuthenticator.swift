import IPTVSync

/// `DeviceOwnerAuthenticating` für Apple TV (B-876 PR 5). tvOS kennt weder Face ID noch einen
/// abfragbaren Gerätecode: Es gibt keine Geräteprüfung, und es gibt auch keinen Gerätecode, den
/// man zur Voraussetzung machen könnte.
///
/// - `isDevicePasscodeSet` meldet **wahr**: Die Voraussetzung „Gerätecode" der iPhone-Einrichtung
///   entfällt hier, sonst ließe sich auf dem Apple TV nie eine PIN einrichten.
/// - `authenticate` meldet immer **nicht verfügbar**. Damit bleibt das Ersetzen der PIN über die
///   Geräteprüfung (`ParentalNewPINPurpose.replace`) auf diesem Gerät unerreichbar. Wer die PIN
///   vergisst, hat nur den Weg „Lokal löschen" (nur dieses Gerät, ADR 0010, Nutzerentscheid
///   2026-11-15).
struct TVDeviceOwnerAuthenticator: DeviceOwnerAuthenticating {
    func isDevicePasscodeSet() async -> Bool { true }

    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
}

extension TVDeviceOwnerAuthenticator {
    /// Apple TV hat weder Face ID noch Touch ID: Entsperren geht nur per PIN (Nachtrag 2026-11-18).
    func availableBiometry() async -> DeviceBiometryKind { .none }

    func authenticateWithBiometrics(reason: String, fallbackTitle: String) async -> DeviceOwnerAuthenticationResult {
        .unavailable
    }
}
