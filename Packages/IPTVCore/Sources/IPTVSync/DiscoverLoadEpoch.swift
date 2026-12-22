import Foundation

/// Epochen-Token für den Entdecken-Lauf der Startseite (B-730).
///
/// `begin()` startet eine neue Epoche. `finish` beendet nur genau diese Epoche — eine veraltete
/// Meldung ist ein No-op. Damit meldet ein Alt-Lauf nie „fertig" für einen frischen.
///
/// Es gibt nur EINE Aussage nach außen: `completedRuns` — die Zahl der Läufe, die ihre Sektionen
/// auch wirklich geschrieben haben. Ein abgebrochener Lauf zählt nicht. Alle drei Verbraucher
/// stellen dieselbe Frage und lesen deshalb dieselbe Zahl:
/// - der Rail-Neuaufbau nimmt sie als Task-Identität (`begin()` darf ihn nicht abbrechen),
/// - die Freigabe der vorbereiteten Startseite an den Quellenwechsel (B-710: das Vollbild darf
///   nur auf einen Stand fallen, der auch gerendert wurde),
/// - der „Katalog leer"-Hinweis (vor dem ersten abgeschlossenen Lauf ist nichts belegt).
///
/// Bewusst KEIN Ladepegel: „gerade läuft nichts" ist nach einem Abbruch wahr, ohne dass Daten
/// vorliegen — genau daran ist die Vorgängerfassung gescheitert.
public struct DiscoverLoadEpoch: Equatable, Sendable {
    public private(set) var currentEpoch: UInt64 = 0
    public private(set) var completedRuns: UInt64 = 0
    /// Sperrt die doppelte Meldung derselben Epoche; sonst zählte ein zweiter Aufruf erneut.
    private var finishedEpoch: UInt64 = 0

    public init() {}

    /// Erst nach einem abgeschlossenen Lauf liegt ein belegter Stand vor.
    public var hasCompletedRun: Bool { completedRuns > 0 }

    /// Startet eine neue Epoche.
    @discardableResult
    public mutating func begin() -> UInt64 {
        currentEpoch += 1
        return currentEpoch
    }

    /// Beendet die Epoche, sofern sie noch die aktuelle und noch nicht gemeldet ist.
    /// `0` ist kein gültiges Token.
    /// - Parameter didComplete: `true` nur, wenn der Lauf seine Sektionen geschrieben hat.
    public mutating func finish(epoch: UInt64, didComplete: Bool) {
        guard epoch != 0, epoch == currentEpoch, epoch != finishedEpoch else { return }
        finishedEpoch = epoch
        guard didComplete else { return }
        completedRuns += 1
    }
}
