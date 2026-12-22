import Foundation

extension PiPPlaybackHolder {
    /// B-728: Der Reset-Start beendet eine aktive PiP-Sitzung sauber, bevor der Bestand geräumt
    /// wird — der reguläre Player liegt in lokalen `fullScreenCover`s und kann während der
    /// Einstellungen nicht sichtbar sein (Beleg im PR-Text), aber System-PiP läuft als eigenes
    /// Fenster außerhalb dieser Präsentation weiter. Nutzt denselben Abschlussweg wie ein reales
    /// PiP-Ende — Fortschritt sichern, Engine abbauen, Download-Lease freigeben. No-op ohne
    /// aktive, bereits abgedockte Sitzung.
    func finalizeForReset() {
        guard isDetached, let session else { return }
        finalizeDetachedSession(session)
    }
}
