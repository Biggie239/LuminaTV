import Foundation

/// Die Jugendschutz-PIN: genau vier Ziffern (B-876).
///
/// Die Prüfung sitzt im Initializer und das Feld ist `let` — wer einen Wert besitzt, besitzt
/// eine gültige PIN (Muster „Prüfung trägt nur mit let"). Es zählen nur die ASCII-Ziffern
/// 0–9; Ziffern anderer Schriften (`Character.isNumber`, `isWholeNumber`) werden abgelehnt,
/// weil sie als UTF-8 andere Bytes ergäben und derselbe Eingabewert so zwei Hashes hätte.
///
/// **Die PIN wird nie ausgegeben.** `description`, `debugDescription` und der Spiegel
/// (`dump`, Debugger) zeigen nur einen Platzhalter, damit sie auch versehentlich in keinem
/// Protokoll landet.
public struct ParentalPIN: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public static let length = 4

    /// Bewusst nicht öffentlich: Außerhalb des Moduls gibt es keinen Grund, die Ziffern zu lesen.
    let digits: String

    /// `nil`, wenn die Eingabe nicht aus genau vier ASCII-Ziffern besteht.
    public init?(_ digits: String) {
        let bytes = Array(digits.utf8)
        guard bytes.count == Self.length, bytes.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else {
            return nil
        }
        self.digits = digits
    }

    public var description: String { "ParentalPIN(verborgen)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}
