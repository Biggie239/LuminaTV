import SwiftUI
import SwiftData
import IPTVModels
import IPTVPlayback
import IPTVSync

/// **Der Fortschritt der Filmseite: eine Schreibstelle** (B-908 P4d-1, B-937; Muster `SeriesDetailScreen+Progress`).
/// Drei Auslöser lesen den eigenen Fortschritt — der Ladelauf, die Rückkehr aus dem Player und (tvOS) der Tipp auf
/// „Abspielen“ —, aber nur `commitProgress` schreibt `resumeSnapshot` und `hasResolvedProgress := true`.
extension MovieDetailScreen {
    /// Das Ergebnis einer Fortschrittsanforderung samt ihrer Nummer: Eine ältere Antwort überschreibt nie eine jüngere.
    struct ProgressRead {
        let snapshot: WatchProgressSnapshot?
        let request: Int
    }

    /// **Die Freigabe des geöffneten Inhalts**: Stempel (Sperr- und Katalogzähler, Debug-Tor) und Zustand
    /// des Jugendschutz-Tors, wie die Seite sie sieht. Ein wartender Tipp und eine wartende Rückkehr-Lesung halten die
    /// Freigabe fest, unter der sie entstanden; ändert sie sich, schreibt und startet nichts mehr — auch ohne
    /// Fassungswahl und ohne Ersatzlesung. Der Ladelauf hält sie nicht: Er ist die Quelle der Seite selbst und wird bei
    /// einer Änderung nicht neu ausgelöst. (Nicht sichtbar für die Seite: ein Abdecken des Tors ohne Änderung von Zählern.)
    struct ReleaseIdentity: Equatable {
        let stamp: TitleDeckStamp
        let gate: ParentalContentGate
    }

    var releaseIdentity: ReleaseIdentity { ReleaseIdentity(stamp: deckStamp, gate: parentalControl.contentGate) }

    /// Die Prüfnaht dieser Seite: die der Fassungswahl, sonst die der Ladenaht (Seite ohne Fassungswahl).
    var probe: DetailVersionProbe? { versionSwitch?.probe ?? loading.probe }

    /// Ob dieser Besuch noch der jetzige der Hülle ist; ohne Hülle gilt jeder Besuch.
    var isCurrentVisit: Bool { versionSwitch?.isCurrentVisit() ?? true }

    /// Reserviert die Nummer einer Fortschrittsanforderung — **synchron** beim Auslöser (Beginn des Ladelaufs,
    /// Rückruf der Player-Rückkehr, Tipp), nie erst in einem Task. Eine spätere Reservierung macht jede ältere
    /// ungültig, nie umgekehrt.
    func reserveProgressRequest() -> Int {
        progressRequest += 1
        probe?.noteReservation(progressRequest)
        return progressRequest
    }

    /// Liest den eigenen Fortschritt für eine reservierte Anforderung — schreibt **keinen** Zustand der Seite. Ein
    /// Lesefehler ergibt „kein Stand“ (wie in der Basis).
    func readProgress(request: Int) async -> ProgressRead {
        let snapshot = await loading.readProgress(modelContext.container, item.streamID, source.id, item.kind)
        return ProgressRead(snapshot: snapshot, request: request)
    }

    /// **Die Schreibstelle S-F** von `resumeSnapshot` und `hasResolvedProgress`: synchron, ohne `await`. Übernommen wird
    /// nur die jüngste Anforderung, nur im jetzigen Besuch und nur, solange der aufrufende Lauf nicht abgebrochen ist
    /// (`Task.isCancelled` gilt der Aufgabe des Aufrufers).
    /// - Returns: ob übernommen wurde.
    @discardableResult
    func commitProgress(_ read: ProgressRead, release: ReleaseIdentity? = nil) -> Bool {
        let accepted = read.request == progressRequest && isCurrentVisit && !Task.isCancelled
            && (release == nil || release == releaseIdentity)
        probe?.noteProgressWrite(request: read.request, accepted: accepted)
        guard accepted else { return false }
        resumeSnapshot = read.snapshot
        hasResolvedProgress = true
        return true
    }

    /// Rückkehr aus dem Player (`onDismiss`): Der Fortschritt wird neu gelesen. Die Anforderung ist **im Rückruf**
    /// reserviert; der Task prüft den Besuch vor dem Lesen und vor dem Schreiben.
    func refreshProgress() {
        let request = reserveProgressRequest()
        let release = releaseIdentity
        let probe = probe
        Task {
            defer { probe?.returnGate.ack() }
            await probe?.returnGate.pass()
            guard isCurrentVisit else { return }
            let read = await readProgress(request: request)
            commitProgress(read, release: release)   // prüft Besuch und Freigabe an der Schreibstelle
        }
    }

    /// **Der Tipp auf „Abspielen“** (B-908 P4d-1; auf dem Apple TV der einzige Start-Auslöser der Knopfreihe, ohne
    /// Platzhalter in der Anzeige). Die Anzeige bleibt reine Anzeige; Entscheidung und Zustand liegen hier.
    /// - Knopf bereit: Start mit `.automatic`.
    /// - Eigener Fortschritt aufgelöst, nur der Titelstand steht aus: **kein Start** (TV3); der Knopf ist gedimmt.
    /// - Sonst holt der Tipp den Fortschritt über **dieselbe** Schreibstelle nach (Anforderung beim Tipp reserviert).
    ///   Gestartet wird danach nur, wenn die Übernahme gelang, der Knopf jetzt bereit ist, keine Startwahl nötig ist und
    ///   das **Startticket** unverändert gilt.
    func primaryTapped() {
        probe?.noteTap()
        guard !isResolvingPrimaryTap else { return }
        guard !hasResolvedProgress else {
            if playButtonEnabled { showPlayer(resumePolicy: .automatic, offer: nil) }
            return
        }
        isResolvingPrimaryTap = true
        let request = reserveProgressRequest()
        // Das Startticket (A1): Besuch, Stempel und Standlauf der Anforderung. Ein inzwischen abgeschlossener Ersatz-
        // Standlauf macht den alten Tipp nicht wieder gültig.
        let ticket = startOffer
        let release = releaseIdentity
        let probe = probe
        Task {
            defer {
                isResolvingPrimaryTap = false
                probe?.tapGate.ack()
            }
            await probe?.tapGate.pass()
            guard isCurrentVisit else { return }
            let read = await readProgress(request: request)
            // **S-T** — synchron, ohne `await` bis zur Präsentation: Übernahme gelungen, Knopf bereit, keine Startwahl,
            // Ticket unverändert.
            guard commitProgress(read, release: release), playButtonEnabled, !requiresStartChoice, startOffer == ticket,
                  release == releaseIdentity else { return }
            showPlayer(resumePolicy: .automatic, offer: nil)
        }
    }

    /// **„Neu starten“**: dieselbe Bereitschaft wie der Hauptknopf. Liest der Titelstand noch, startet
    /// nichts; das Layout dimmt den Knopf, ohne ihn zu deaktivieren (kein `.disabled`, der Fokus bleibt erreichbar).
    func restartTapped() {
        probe?.noteTap()
        guard playButtonEnabled else { return }
        showPlayer(resumePolicy: .fromStart, offer: nil)
    }
}
