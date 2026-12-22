import Foundation
import os

/// **Ob und wofür eine Wiederaufnahme startet — genau einmal je Prozess** (B-744 PR 3).
///
/// **Warum die Reihenfolge zählt.** Die Wiederaufnahme hängt an zwei Dingen, die nicht
/// gleichzeitig da sind: den abgelegten Dateien (sofort lesbar) und den Quellen (eine
/// Datenbankabfrage, die beim ersten Rendern noch leer sein kann). Wer die Einmal-Klinke
/// verbraucht, **bevor** er weiß, ob Quellen vorliegen, schaltet die Wiederaufnahme für den
/// ganzen Prozess ab — und die fertig geladene Playlist liegt bis zum Verfall herum.
///
/// Deshalb wird hier zuerst entschieden und erst dann die Klinke beansprucht: Sie schützt genau
/// das Ereignis, das sie schützen soll — den doppelten Start aus zwei iPad-Fenstern —, nicht die
/// Frage, ob die Daten schon da sind.
///
/// **Warum im Paket.** Der Fehler war eine Reihenfolge, kein Zustand einer Ansicht. Im Paket lässt
/// sich genau diese Reihenfolge nachstellen: erst leer, dann geladen.
public final class PlaylistResumeDecider: Sendable {
    private let verbraucht = OSAllocatedUnfairLock(initialState: false)

    public init() {}

    /// Die Quellen, für die jetzt ein Import starten soll — oder `nil`, wenn nichts zu tun ist.
    ///
    /// **Verbraucht die Klinke nur, wenn wirklich etwas zurückgegeben wird.** Ein leerer Aufruf —
    /// Quellen noch nicht geladen, keine Datei abgelegt, keine Überschneidung — darf beliebig oft
    /// folgenlos passieren; genau dafür wird er bei jeder Änderung der Quellenliste wiederholt.
    ///
    /// - Parameters:
    ///   - livingSourceIDs: Die geladenen Quellen, in der Reihenfolge der Anzeige.
    ///   - stagedSourceIDs: Die Quellen mit gültiger abgelegter Datei.
    public func sourcesToResume(
        livingSourceIDs: [UUID], stagedSourceIDs: Set<UUID>
    ) -> [UUID]? {
        // Ohne geladene Quellen ist noch gar keine Aussage möglich — weder darüber, was verwaist
        // ist, noch darüber, was fortgesetzt werden kann.
        guard !livingSourceIDs.isEmpty else { return nil }
        let kandidaten = livingSourceIDs.filter { stagedSourceIDs.contains($0) }
        guard !kandidaten.isEmpty else { return nil }

        // Erst jetzt, mit einem echten Ergebnis in der Hand: Zwei iPad-Fenster fragen unabhängig
        // voneinander, und nur eines darf starten.
        let darf = verbraucht.withLock { verbraucht -> Bool in
            guard !verbraucht else { return false }
            verbraucht = true
            return true
        }
        return darf ? kandidaten : nil
    }
}
