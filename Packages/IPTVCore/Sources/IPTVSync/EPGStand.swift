import Foundation
import IPTVModels

/// **Der beim Fragen erfasste Stand** (B-905 PR 5d, Fix-Plan Invariante S): Was ein Verbraucher festhält, bevor er
/// eine Lesung beginnt, und was er unmittelbar vor jeder Wirkung des Rücklaufs mit dem dann aktuellen Stand vergleicht.
public struct EPGAskStamp: Sendable, Equatable {
    /// Veröffentlichungsepoche beim Fragen (`EPGConsumerGuard.epoch`; geschlossen immer 0).
    public let published: UInt64
    /// Der eigene Stand des Verbrauchers (Rasterepoche; sonst 0).
    public let local: UInt64
    /// Anfragekennung (Beschreibung); 0 = an den Schlüssel gebunden.
    public let owner: UInt64
    /// Zahl der Fassungsannahmen beim Fragen (`EPGVersionOrder.count`).
    public let order: UInt64

    public init(published: UInt64, local: UInt64 = 0, owner: UInt64 = 0, order: UInt64 = 0) {
        self.published = published
        self.local = local
        self.owner = owner
        self.order = order
    }
}

/// **Das Urteil über einen Rücklauf** (Invariante S1): Jede Wirkung eines Rücklaufs steht ohne `await` dazwischen hinter
/// genau einem Urteil.
/// - `current`: alle Datenwirkungen sind erlaubt (schreiben, leeren, räumen, Fehlerzustand, Fassung merken, Folgepaket).
/// - `askAgain`: Ein Ereignis wurde überquert oder die Fassungsordnung ist unbekannt, der Besitz gilt aber noch: nur
///   dieselbe Frage mit neuem Stempel begrenzt neu stellen, nie eine Wirkung aus den eigenen Daten.
/// - `drop`: abgebrochen, ersetzt oder pausiert: nichts.
public enum EPGStandVerdict: Sendable, Equatable {
    public enum Reason: Sendable, Equatable { case cancelled, superseded, replaced, inactive, overrun, unordered }

    case current
    case askAgain(Reason)
    case drop(Reason)

    /// **Feste Prüfreihenfolge:** abgebrochen → ersetzt (`owner`) → Stand ersetzt (`local`) → pausiert → Ereignis überquert
    /// (`published`) → sonst `current`. Das Fassungsurteil (`EPGVersionOrder`) kommt erst nach `current`.
    public static func judge(
        asked: EPGAskStamp, now: EPGAskStamp, isCancelled: Bool, isActive: Bool
    ) -> EPGStandVerdict {
        if isCancelled { return .drop(.cancelled) }
        if asked.owner != now.owner { return .drop(.superseded) }
        if asked.local != now.local { return .drop(.replaced) }
        if !isActive { return .drop(.inactive) }
        if asked.published != now.published { return .askAgain(.overrun) }
        return .current
    }
}

/// **Die eine Fassungsordnung** (Plan §23.6 V-23): Welche Lesefassung gilt, wird nach Happens-before entschieden, nicht
/// nach Startreihenfolge. Jede neu gemerkte Fassung erhöht `count`; jede Frage erfasst `count` beim Start. Eine andere
/// Fassung gilt nur dann als **neuer**, wenn die Frage nach der Annahme der gemerkten Fassung begann — dann hat sie
/// nachweislich später gelesen. Sonst ist die Ordnung unbekannt (`unordered`): verwerfen und neu fragen.
public struct EPGVersionOrder: Sendable {
    public enum Judgement: Sendable, Equatable { case same, first, newer, unordered }

    private var known: EPGReadVersion?
    private var knownOrder: UInt64 = 0
    private var accepted: UInt64 = 0

    public init() {}

    /// Zahl der bisher gemerkten Fassungen (monoton, auch über `forget()` hinweg).
    public var count: UInt64 { accepted }

    /// Urteil über die Fassung einer Antwort. `nil` (geschlossen, oder nichts zu fragen) ändert nichts.
    public func judge(_ token: EPGReadVersion?, askedAt order: UInt64) -> Judgement {
        guard let token else { return .same }
        guard let known else { return .first }
        if known == token { return .same }
        return order >= knownOrder ? .newer : .unordered
    }

    /// Merkt eine angenommene Fassung. Dieselbe Fassung noch einmal ändert nichts.
    public mutating func remember(_ token: EPGReadVersion?) {
        guard let token, known != token else { return }
        accepted += 1
        known = token
        knownOrder = accepted
    }

    /// Vergisst die gemerkte Fassung (der Stand wurde ersetzt); der Zähler läuft weiter.
    public mutating func forget() {
        known = nil
        knownOrder = 0
    }
}
