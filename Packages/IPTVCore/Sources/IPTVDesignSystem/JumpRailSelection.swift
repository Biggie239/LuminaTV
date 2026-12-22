import Foundation

/// Der Buchstabe, den die Sprungleiste gerade als gewählt führt — samt Nummer der Geste, aus der
/// er stammt (B-745).
public struct JumpRailSelection: Equatable, Sendable {
    public let symbol: String
    /// Zählt bei jeder ANGENOMMENEN Auswahl hoch. Sie ist der Grund, warum ein zweites Tippen auf
    /// denselben Buchstaben überhaupt etwas auslösen kann: Der Wert ändert sich, obwohl der
    /// Buchstabe derselbe bleibt.
    public let generation: Int

    public init(symbol: String, generation: Int) {
        self.symbol = symbol
        self.generation = generation
    }
}

/// **Wann eine Berührung eine neue Auswahl ist** (B-745) — die Regel hinter „Tippen UND
/// Entlangziehen", als prüfbare Rechnung statt als Bedingung mitten in einer Geste.
///
/// **Warum es diese Datei gibt**: Die erste Fassung verwarf jede
/// Berührung, deren Buchstabe dem zuletzt gewählten entsprach. Innerhalb einer Ziehbewegung ist
/// das richtig — sonst feuerte jedes Fingerzucken erneut. Über das Ende einer Geste hinaus ist es
/// falsch: Wer auf „M" springt, weiterscrollt und dann wieder „M" antippt, will zurück. Die alte
/// Fassung tat dort nichts, und der Kommentar daneben behauptete das Gegenteil.
///
/// Der Unterschied liegt allein darin, ob die Berührung eine NEUE Geste beginnt. Genau diese eine
/// Angabe fehlte vorher, und weil sie in der Ansicht steckte, konnte kein Test sie festhalten.
public enum JumpRailSelectionRule {
    /// Die nächste Auswahl — oder `nil`, wenn sich nichts ändert und die Leiste ruhig bleiben soll.
    ///
    /// - Parameters:
    ///   - current: bisher gewählter Buchstabe, `nil` vor der ersten Berührung.
    ///   - symbol: der berührte Buchstabe.
    ///   - startsNewGesture: `true` beim ERSTEN Ereignis einer Berührung, danach `false`.
    public static func next(
        after current: JumpRailSelection?,
        symbol: String,
        startsNewGesture: Bool
    ) -> JumpRailSelection? {
        // Eine neue Berührung zählt immer — auch auf demselben Buchstaben.
        guard !startsNewGesture else {
            return JumpRailSelection(symbol: symbol, generation: (current?.generation ?? 0) + 1)
        }
        // Innerhalb derselben Geste zählt nur ein Wechsel.
        guard symbol != current?.symbol else { return nil }
        return JumpRailSelection(symbol: symbol, generation: (current?.generation ?? 0) + 1)
    }
}
