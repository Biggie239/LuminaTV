import Testing
import Foundation
@testable import IPTVSync

/// Die Sperre zwischen Zurücksetzen und Dateiübernahme (B-744).
///
/// **Der Ablauf, um den es geht:** Transfer fertig → Zurücksetzen löscht die Ablage → der
/// Erfolgsrückruf des fertigen Transfers wird erst danach zugestellt. Ohne diese Sperre legte er
/// eine Playlist zu einer gelöschten Quelle an, und das Zurücksetzen wäre unvollständig gewesen.
@Suite("PlaylistResetGate")
struct PlaylistResetGateTests {

    @Test("Ein Auftrag aus der laufenden Epoche darf ablegen")
    func gleicheEpocheDarf() {
        #expect(PlaylistResetGate.mayStage(taskEpoch: 0, resetEpoch: 0))
        #expect(PlaylistResetGate.mayStage(taskEpoch: 3, resetEpoch: 3))
    }

    /// **Der Kern des Funds.** Der Rückruf trifft ein, wenn das Zurücksetzen schon fertig ist —
    /// eine Frage der Form „läuft gerade eines?" wäre zu diesem Zeitpunkt längst mit Nein
    /// beantwortet und die Datei angelegt.
    @Test("Ein Auftrag von vor dem Zurücksetzen darf nicht mehr ablegen")
    func alteEpocheDarfNicht() {
        #expect(!PlaylistResetGate.mayStage(taskEpoch: 0, resetEpoch: 1))
        #expect(!PlaylistResetGate.mayStage(taskEpoch: 2, resetEpoch: 5))
    }

    /// Kann nicht vorkommen, ist aber die sichere Seite: Was aus einer Zukunft käme, die es noch
    /// nicht gibt, gehört nicht zum geltenden Bestand.
    @Test("Eine unbekannte spätere Epoche wird ebenfalls abgelehnt")
    func spaetereEpocheDarfNicht() {
        #expect(!PlaylistResetGate.mayStage(taskEpoch: 2, resetEpoch: 1))
    }

    /// Der Kaltstart hat keine Epoche — der Prozess war weg. Solange er selbst nichts
    /// zurückgesetzt hat, ist sein Bestand der aktuelle.
    @Test("Ein Kaltstart-Auftrag darf ablegen, solange nichts zurückgesetzt wurde")
    func kaltstartOhneZuruecksetzen() {
        #expect(PlaylistResetGate.mayStage(taskEpoch: nil, resetEpoch: 0))
    }

    /// Nach einem Zurücksetzen ist ein Auftrag ohne Epoche zwangsläufig älter als der Bestand.
    /// Geraten wird nicht.
    @Test("Nach einem Zurücksetzen darf kein Kaltstart-Auftrag mehr ablegen")
    func kaltstartNachZuruecksetzen() {
        #expect(!PlaylistResetGate.mayStage(taskEpoch: nil, resetEpoch: 1))
        #expect(!PlaylistResetGate.mayStage(taskEpoch: nil, resetEpoch: 7))
    }
}
