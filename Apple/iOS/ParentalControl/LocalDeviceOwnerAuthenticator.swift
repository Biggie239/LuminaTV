import LocalAuthentication
import IPTVSync

/// Umsetzung von `DeviceOwnerAuthenticating` mit LocalAuthentication (B-876). Das Paket kennt nur
/// das Protokoll; das Framework wird nur hier importiert.
///
/// `.deviceOwnerAuthentication` fragt Face ID bzw. Touch ID und fällt bei Fehlschlag oder Sperre
/// auf den Gerätecode zurück. Ohne gesetzten Gerätecode ist die Richtlinie nicht auswertbar
/// (`LAError.passcodeNotSet`) — das ist zugleich die Auskunft „kein Gerätecode".
///
/// Das Entsperren per Biometrie (Nachtrag 2026-11-18) nutzt dagegen
/// `.deviceOwnerAuthenticationWithBiometrics`: **kein** Gerätecode-Rückfall, der Rückfall-Knopf im
/// Systemdialog führt zurück zur Jugendschutz-PIN (Nutzerentscheid).
struct LocalDeviceOwnerAuthenticator: DeviceOwnerAuthenticating {
    func isDevicePasscodeSet() async -> Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return .unavailable
        }
        do {
            let succeeded = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            return succeeded ? .succeeded : .failed
        } catch let error as LAError {
            switch error.code {
            case .userCancel, .appCancel, .systemCancel: return .cancelled
            case .passcodeNotSet: return .unavailable
            default: return .failed
            }
        } catch {
            return .failed
        }
    }

    func availableBiometry() async -> DeviceBiometryKind {
        let context = LAContext()
        var error: NSError?
        // `biometryType` ist erst nach `canEvaluatePolicy` belegt.
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return .none
        }
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        default: return .none
        }
    }

    func authenticateWithBiometrics(reason: String, fallbackTitle: String) async -> DeviceOwnerAuthenticationResult {
        let context = LAContext()
        context.localizedFallbackTitle = fallbackTitle
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return .unavailable
        }
        do {
            let succeeded = try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics, localizedReason: reason
            )
            return succeeded ? .succeeded : .failed
        } catch let error as LAError {
            switch error.code {
            // „Jugendschutz-PIN eingeben" im Systemdialog zählt wie Abbrechen: zurück zum PIN-Feld.
            case .userCancel, .appCancel, .systemCancel, .userFallback: return .cancelled
            case .biometryLockout, .biometryNotEnrolled, .biometryNotAvailable, .passcodeNotSet: return .unavailable
            default: return .failed
            }
        } catch {
            return .failed
        }
    }
}
