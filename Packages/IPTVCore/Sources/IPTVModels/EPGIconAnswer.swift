import Foundation

/// Die Antwort auf eine Logo-Frage (B-904).
///
/// Liegt in `IPTVModels`, damit der Logo-Baustein (`IPTVDesignSystem`) sie lesen kann, ohne von
/// `IPTVSync` abzuhängen. Es bleibt **ein** Typ für „kein Logo“ gegen „keine Antwort“; eine
/// Übersetzung zwischen zwei Typen wäre genau die Stelle, an der diese Verwechslung still
/// kompilierte. Gebaut wird sie nur im Paket (`package init`), die App liest sie nur.
public struct EPGIconAnswer: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        /// Die Quelle hat ein sauberes Logo für diesen Sender.
        case address(String)
        /// Die Lesung ist gelungen, es gibt keins.
        case none
        /// **Keine Antwort:** Die Lesung ist gescheitert oder wurde abgebrochen. Das ist etwas
        /// anderes als `.none` und darf nie als „kein Logo“ gemerkt werden — sonst bliebe ein
        /// Sender nach einem einzigen Lesefehler dauerhaft ohne.
        case noAnswer
    }

    public let outcome: Outcome
    /// Die gelesene Generation der Quelle des Schlüssels (`nil` = noch nie umgeschwenkt). Nur bei
    /// `.address` und `.none` aussagekräftig.
    public let generation: UUID?
    /// **Die fortlaufende Nummer der Lesung**, aus der die Antwort stammt (ab 1; 0 bei
    /// `.noAnswer`). Der Leser liest nacheinander, aber die Antworten erreichen den Abnehmer über
    /// getrennt fortgesetzte Aufrufer — ihre Ankunftsreihenfolge ist nicht garantiert
    /// (B-904 PR 2). Wer Antworten merkt, verwirft je Quelle jede Antwort aus einer älteren Lesung
    /// als der zuletzt gemerkten; Antworten derselben Lesung gelten gleichermaßen.
    public let readNumber: UInt64
    /// **Die Lesefassung, an die diese Antwort gebunden ist** (B-905, Plan §12): positive und
    /// bestätigte negative Treffer gelten nur für diese Fassung. `nil` bei `.noAnswer` — und bei
    /// Antworten, die ohne Lesefassung gebaut wurden. Mit geschlossenem Freigabeschalter enthält sie
    /// nur den eigenen Bestand und ändert sich genau mit `generation`.
    public let version: EPGReadVersion?

    package init(outcome: Outcome, generation: UUID?, readNumber: UInt64, version: EPGReadVersion? = nil) {
        self.outcome = outcome
        self.generation = generation
        self.readNumber = readNumber
        self.version = version
    }
}
