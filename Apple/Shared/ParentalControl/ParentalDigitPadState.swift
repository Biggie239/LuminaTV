import Foundation
import IPTVSync

/// Eine Taste des Ziffernfelds auf Apple TV (B-876 PR 5).
enum ParentalPadKey: Hashable {
    case digit(Int)
    case delete
}

/// Zustand der Eingabe am Ziffernfeld — reine Werte ohne Oberfläche, damit Eingabe, Ansage und das
/// Verwerfen während der Arbeit ohne Hosting prüfbar sind.
///
/// **Die PIN bleibt nicht liegen.** Der Zustand hält höchstens drei Ziffern; mit der vierten wird
/// er geleert, und die PIN geht als `ParentalPIN` (nicht ausgebbar) an den Aufrufer. Solange das
/// Modell arbeitet (`isWorking`), wird jede Taste sofort verworfen — sie bleibt weder im Zustand
/// liegen noch wartet sie auf später. `description`, Spiegel und Gleichheit verraten keine Ziffern.
struct ParentalDigitPadState: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Was ein Tastendruck bewirkt hat.
    enum Outcome: Equatable {
        /// Nur der Stand hat sich (möglicherweise) geändert.
        case progressed
        /// Vier Ziffern: Der Zustand ist bereits geleert, die PIN geht an den Aufrufer.
        case submit(ParentalPIN)
        /// Die Taste wurde verworfen (Modell arbeitet).
        case discarded
    }

    private var digits = ""

    /// Wie viele Ziffern stehen — für die vier Punkte und die Ansage, nie die Ziffern selbst.
    var count: Int { digits.count }

    mutating func press(_ key: ParentalPadKey, isWorking: Bool) -> Outcome {
        if isWorking {
            digits = ""
            return .discarded
        }
        switch key {
        case .delete:
            if !digits.isEmpty { digits.removeLast() }
            return .progressed
        case .digit(let value):
            guard (0...9).contains(value) else { return .progressed }
            digits.append(Character(String(value)))
            guard digits.count == ParentalPIN.length else { return .progressed }
            let pin = ParentalPIN(digits)
            digits = ""
            return pin.map(Outcome.submit) ?? .progressed
        }
    }

    /// Leert die Eingabe (Schrittwechsel, Meldung, Hintergrund, Schließen).
    mutating func clear() {
        digits = ""
    }

    var description: String { "ParentalDigitPadState(verborgen)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}

extension ParentalDigitPadState {
    /// „2 von 4 Ziffern" — der Eingabestand für VoiceOver, nie die Ziffernfolge. Derselbe Schlüssel
    /// wie am Systemfeld auf iPhone und iPad.
    static func progressText(count: Int) -> String {
        String(localized: "\(String(count)) von \(String(ParentalPIN.length)) Ziffern")
    }
}

extension ParentalPadKey {
    /// Beschriftung für VoiceOver: die fokussierte Taste wird als Ziffer bzw. „Löschen" gelesen.
    var spokenLabel: String {
        switch self {
        case .digit(let value): String(value)
        case .delete: String(localized: "Löschen")
        }
    }
}
