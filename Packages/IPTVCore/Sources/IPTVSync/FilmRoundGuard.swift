import Foundation
import Synchronization

/// **Die Ordnung einer Film-Abspielrunde, ohne Uhr und ohne neues Feld** (B-908 P5a): Eine Marke („gesehen“) einer
/// früheren Runde wird beim Rundenbeginn aufgehoben; eine Marke, die **diese** Runde gesetzt hat, bleibt. Wer das unterscheidet, ist
/// diese Rundenmarke — nicht `updatedAt` (das ein Tick, das Ausblenden oder eine verstellte Wanduhr bewegen kann).
///
/// Die Sitzung legt je Runde genau eine an (`FilmRoundHolder.begin`) und gibt sie jedem Fortschritts-Schreibvorgang des Films mit.
/// Das Repository liest und ändert sie **im Aktor**, also in derselben Reihenfolge wie die Zeilenmutationen:
/// - `record` schreibt für diese Zeile `finished = false`, auch bei unbekannter Dauer, solange die Runde aktuell ist und noch keinen
///   Abschluss gesetzt hat; ein Abschluss dieser Runde (95 % mit bekannter Dauer) merkt sich die Runde (`noteFinished`), und
///   danach lässt ein Tick ohne Dauer die Marke stehen.
/// - Eine **abgelöste** Runde (`isSuperseded`) schreibt und hebt nichts mehr auf, was eine neuere Runde gesetzt haben könnte.
/// - `reactivate(round:)` hebt nur auf, solange die Runde aktuell ist und keinen eigenen Abschluss hat.
public final class FilmRoundGuard: Sendable {
    private struct State {
        var finishedThisRound = false
        var superseded = false
    }

    private let state = Mutex(State())

    public init() {}

    /// Ein Abschluss dieser Runde wurde geschrieben.
    func noteFinished() { state.withLock { $0.finishedThisRound = true } }
    var finishedThisRound: Bool { state.withLock { $0.finishedThisRound } }
    var isSuperseded: Bool { state.withLock { $0.superseded } }
    func supersede() { state.withLock { $0.superseded = true } }

    /// `true`: In dieser Runde wird kein alter Abschluss weitergetragen — ein Tick ohne Dauer schreibt `finished = false`.
    var dropsOldFinish: Bool { state.withLock { !$0.superseded && !$0.finishedThisRound } }
    /// `true`: Die Rücknahme am Rundenbeginn darf wirken.
    var mayLift: Bool { dropsOldFinish }
}

/// Hält die **aktuelle** Runde eines Besitzers (Sitzung oder abgedockter Holder); der Ticker liest sie bei jedem Schreiben neu.
public final class FilmRoundHolder: Sendable {
    private let current = Mutex<FilmRoundGuard?>(nil)

    public init() {}

    /// Die aktuelle Runde; `nil`, solange keine begann (immer bei geschlossenem Build-Gate).
    public var currentRound: FilmRoundGuard? { current.withLock { $0 } }

    /// Beginnt synchron eine neue Runde und löst die vorige ab.
    public func begin() -> FilmRoundGuard {
        let round = FilmRoundGuard()
        current.withLock { previous in
            previous?.supersede()
            previous = round
        }
        return round
    }
}
