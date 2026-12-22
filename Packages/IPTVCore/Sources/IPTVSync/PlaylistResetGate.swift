import Foundation

/// **Darf dieser Auftrag seine Datei noch ablegen?** (B-744.)
///
/// **Der Ablauf, gegen den es diese Regel gibt.** Das Zurücksetzen bricht die laufenden
/// Systemaufträge ab und löscht danach die Ablage. Ein Auftrag, der **vorher** fertig geworden
/// ist, hat seinen Erfolgsrückruf aber möglicherweise schon in der seriellen Delegate-Reihe
/// stehen — er wird also erst **nach** dem Löschen zugestellt. Legt er dann ab, entsteht eine
/// Playlist zu einer Quelle, die es nicht mehr gibt, und das Zurücksetzen war unvollständig.
///
/// **Warum eine Epoche und kein Wahrheitswert.** „Läuft gerade ein Zurücksetzen?" ist zu schwach:
/// Der Rückruf trifft ja gerade dann ein, wenn das Zurücksetzen schon **fertig** ist. Gefragt
/// werden muss, ob der Auftrag noch zu dem Bestand gehört, der beim Ablegen gilt — und das
/// beantwortet nur ein Zähler, der bei jedem Zurücksetzen weiterspringt.
///
/// **Der Auftrag ohne bekannte Epoche** ist der aus einem Kaltstart: Der Prozess war weg, seine
/// Tabelle ist leer, die Zuordnung kommt allein aus der Auftragsbeschreibung. Er wird nur
/// zugelassen, solange in **diesem** Prozess noch kein Zurücksetzen lief. Danach ist er
/// zwangsläufig älter als der aktuelle Bestand — geraten wird nicht.
public enum PlaylistResetGate {

    /// - Parameters:
    ///   - taskEpoch: Die Epoche, in der der Auftrag gestartet wurde. `nil` für einen Auftrag ohne
    ///     lebenden Aufrufer (Kaltstart).
    ///   - resetEpoch: Die aktuelle Epoche. Beginnt bei 0 und springt bei jedem Zurücksetzen.
    public static func mayStage(taskEpoch: Int?, resetEpoch: Int) -> Bool {
        guard let taskEpoch else {
            // Kaltstart: zulässig, solange dieser Prozess noch nichts zurückgesetzt hat.
            return resetEpoch == 0
        }
        return taskEpoch == resetEpoch
    }
}
