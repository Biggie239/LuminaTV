import Foundation
import IPTVSync

/// Was nach einer vollständig eingegebenen PIN geschieht (B-876 PR 5). Beide Eingabeflächen — das
/// Blatt auf iPhone und iPad, das Ziffernfeld auf Apple TV — reichen die PIN hierher und
/// bekommen nur noch die nächste Ansicht zurück. So gibt es **eine** Stelle, die den Modellvertrag
/// (Kandidat, Freigabe, Widerruf) in Schritte übersetzt.
enum ParentalPINSubmitResult: Equatable {
    /// Der Ablauf ist abgeschlossen (entsperrt, gespeichert, entfernt).
    case finish
    /// Nächster Schritt; die Fläche sagt dessen Überschrift an.
    case advance(ParentalPINStep)
    /// Auf demselben Schritt bleiben und gegebenenfalls eine Meldung zeigen.
    case stay(ParentalPINMessage?)
    /// Antwort des Modells nach der Bestätigung oder bei erloschener Freigabe.
    case transition(ParentalPINTransition)
}

@MainActor
enum ParentalPINSubmitter {
    /// Reicht die PIN an das Modell. Die `ParentalPIN` ist nicht ausgebbar; sie lebt nur für diesen
    /// Aufruf.
    static func submit(
        _ pin: ParentalPIN, mode: ParentalPINMode, step: ParentalPINStep, model: ParentalControlModel
    ) async -> ParentalPINSubmitResult {
        switch step {
        case .current:
            return await submitCurrent(pin, mode: mode, model: model)
        case .new:
            guard let purpose = mode.newPINPurpose else { return .stay(nil) }
            switch await model.beginNewPIN(pin, purpose: purpose) {
            case .ready: return .advance(.confirm)
            case .passcodeRequired: return .stay(.passcodeRequired)
            case .notAllowed: return .transition(.afterLapse(mode: mode))
            }
        case .confirm:
            return .transition(.afterConfirm(await model.confirmNewPIN(pin), mode: mode))
        case .authenticate:
            return .stay(nil)
        }
    }

    private static func submitCurrent(
        _ pin: ParentalPIN, mode: ParentalPINMode, model: ParentalControlModel
    ) async -> ParentalPINSubmitResult {
        let outcome: ParentalVerifyOutcome
        switch mode {
        case .unlock:
            outcome = await model.verify(pin)
        case .remove:
            outcome = await model.removePIN(current: pin)
        case .change:
            // Nach Erfolg hält das Modell nur eine kurzlebige Freigabe, nicht die alte PIN.
            outcome = await model.verify(pin, grantsChange: true)
        case .setUp, .forgot:
            return .stay(nil)
        }
        if outcome == .verified {
            return mode == .change ? .advance(.new) : .finish
        }
        return .stay(ParentalPINMessage(outcome))
    }
}
