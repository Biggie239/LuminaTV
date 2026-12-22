import Foundation

/// Die zwei Messphasen, die ein Anbieter-Client selbst auseinanderhalten kann (B-788).
///
/// Bewusst nur diese beiden: Ein Client sieht die Leitung und den Dekodierer, aber nicht, für
/// welche Import-Stufe er gerade arbeitet und was danach mit den Werten passiert. Die Zuordnung
/// zur Stufe trifft der Importeur, indem er einen bereits an seine Stufe gebundenen
/// `ProviderTimingSink` übergibt — der Client muss davon nichts wissen.
public enum ProviderTimingPhase: String, Sendable, CaseIterable {
    /// Rohe Bytes über die Leitung.
    case holen
    /// Die Antwort in Werte verwandeln (JSON).
    case lesen
}

/// Nimmt eine gemessene Phasendauer entgegen. `@Sendable`, weil der Client selbst `Sendable` ist
/// und die Messung aus beliebigen Ausführungskontexten gemeldet werden kann.
public typealias ProviderTimingSink = @Sendable (ProviderTimingPhase, Duration) -> Void

/// Misst Phasendauern mit einer **monotonen** Uhr (B-788).
///
/// `ContinuousClock` und nicht `Date()`: Ein Import großer Playlisten läuft minutenlang, und ein
/// NTP-Sprung oder eine Zeitumstellung mittendrin würde mit einer Kalenderuhr negative Dauern
/// erzeugen — Zahlen, die niemand als falsch erkennt, weil sie plausibel aussehen.
public enum PhaseTiming {
    /// Misst `body` und meldet die Dauer — **auch wenn `body` wirft**.
    ///
    /// Der Fehlerfall ist hier kein Randfall, sondern der interessante: Ein Abruf, der nach
    /// 30 Sekunden in einen Zeitüberschreitungsfehler läuft, hat genau diese 30 Sekunden der
    /// Wartezeit des Nutzers verbraucht. Würde die Messung nur den Erfolgspfad zählen,
    /// verschwänden ausgerechnet die teuersten Versuche aus der Statistik.
    /// `isolation` erbt den Aufrufkontext (B-788 PR 2): Der Zähler des Quellenwechsels ist
    /// `@MainActor`, seine Rückmeldung und sein Abschnitt also ebenfalls. Ohne die Vererbung
    /// müssten beide über eine Isolationsgrenze gereicht werden — und weil sie das nicht dürfen,
    /// gäbe es entweder eine zweite Kopie derselben Uhrlogik oder eine unnötige Sperre.
    public static func measure<T>(
        isolation: isolated (any Actor)? = #isolation,
        _ report: (Duration) -> Void,
        _ body: () async throws -> T
    ) async rethrows -> T {
        let uhr = ContinuousClock()
        let begonnen = uhr.now
        defer { report(begonnen.duration(to: uhr.now)) }
        return try await body()
    }

    /// Synchrone Schwester von `measure` — für Dekodieren und Umformen, die kein `await` kennen.
    ///
    /// Eigener Name statt einer Überladung: Beide unterscheiden sich nur im `async` des
    /// Abschlusses, und in einem `async`-Kontext wählt der Compiler dann nicht immer die
    /// gemeinte. Ein falsch aufgelöster Aufruf würde hier still die falsche Phase messen.
    public static func measureSync<T>(
        _ report: (Duration) -> Void,
        _ body: () throws -> T
    ) rethrows -> T {
        let uhr = ContinuousClock()
        let begonnen = uhr.now
        defer { report(begonnen.duration(to: uhr.now)) }
        return try body()
    }
}
