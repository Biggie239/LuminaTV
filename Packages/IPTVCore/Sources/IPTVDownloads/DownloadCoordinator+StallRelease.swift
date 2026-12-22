import Foundation
import IPTVModels

/// **Der Beweis durch die Nachbarzeile** (B-739, Nutzerentscheid 2026-08-28).
///
/// **Was am Gerät gemessen wurde:** Von drei eingereihten Staffelfolgen blieb genau eine auf
/// „Wartet auf anderes Netz" stehen, während die nächste auf demselben Bildschirm 241,4 von
/// 352,6 MB über dieselbe Mobilfunkverbindung lud. Die Marke war dabei nach den Regeln von B-676
/// und B-719 **verdient** — die Zeile hatte ihren Heilweg und ihren Rohversuch verbraucht, beide
/// stumm. Falsch war nicht, dass sie entstand, sondern dass sie nicht mehr vergeht: Zurückgesetzt
/// wird das Versuchsbudget ausschließlich beim Wechsel der **Netzklasse**, eine markierte Zeile ist
/// auf dem teuren Pfad nicht wählbar (`DownloadPolicy.isRunnable`), und gelöscht wird die Marke
/// erst durch einen **Start** — den es dort nicht mehr geben kann. Auf einem Gerät, das den Abend
/// über im Mobilfunk bleibt, ist das eine Sackgasse ohne Ausgang.
///
/// **Die Regel, die das auflöst, ist bewusst ein Messwert und keine Frist:** Liefert eine andere
/// Zeile **derselben Quelle** in **derselben Netz-Epoche** nachweislich Bytes, dann ist die
/// Annahme widerlegt, dieses Netz gebe für diese Quelle nichts her — und die wartende Zeile darf
/// noch einmal. Eine feste Verfallszeit wäre stattdessen eine geratene Zahl gewesen, die in einem
/// wirklich klemmenden Netz jede Wiederholung mit zwei stummen Minuten bezahlt.
///
/// **Drei Grenzen, und jede hat ihren Grund in einer schon bezahlten Fehlerklasse:**
///
/// 1. **Je Quelle, nicht je Netz.** Ein Anbieter kann erreichbar sein, während ein zweiter klemmt —
///    dieselbe Grenze, aus der schon der Synthese-Deckel je Quelle besteht (B-719 PR 1, ②).
/// 2. **Ein Wiedereinstieg je Zeile und Epoche.** In einer Staffel belegt jede weitere Folge das
///    Netz erneut; ohne Deckel löste jeder dieser Beweise die Marke, und die wartende Zeile liefe
///    in eine Endlosreihe stummer Minuten (B-664).
/// 3. **Der Wiedereinstieg gibt den ROHEN Start zurück, nicht den Heilweg.** `healed` bleibt
///    verbraucht, `healedURL` schickt die Zeile also direkt los. Ein Beweis kostet damit **null**
///    zusätzliche Anfragen beim Anbieter.
///
/// **Warum es zwei Auslöser gibt und nicht einen.** Beide Reihenfolgen kommen vor: Die
/// Nachbarzeile kann laden, **bevor** die wartende ihre Marke bekommt — dann fällt die Marke schon
/// beim Landen, in der Nachbedingung beider Schreibtüren. Oder **danach** — dann greift die
/// Freigabe hier, am Beweis selbst. Ein einzelner Auslöser ließe je nach Reihenfolge den einen
/// oder den anderen Fall aus, und der am Gerät beobachtete ist ausgerechnet der erste.
extension DownloadCoordinator {

    /// Ein Auftrag auf dem teuren Pfad hat sein erstes Byte geliefert — der Beweis für seine
    /// Quelle.
    ///
    /// **Der Aufrufer hat den Zuschnitt schon geprüft, nicht diese Stelle.** In `handleProgress`
    /// steht der Beleg als Rückgabewert von `disarmFirstByteDeadline`: Ein Erste-Byte-Griff
    /// existiert ausschließlich für `pool == .allowsCellular` und `networkClass == .expensive`.
    /// Dieselbe Tatsache hier ein zweites Mal nachzuschlagen wäre eine zweite Formulierung
    /// derselben Bedingung — und die laufen erfahrungsgemäß auseinander.
    ///
    /// **Höchstens einmal je Versuch**, weil es den Frist-Griff nur einmal gibt. Der eine
    /// Registry-Zugriff hier liegt damit nicht im heißen Pfad der Fortschrittsmeldungen.
    func noteBytesProvenOnExpensivePath(attemptID: UUID) async {
        // Die Epoche der Beobachtung reist durch den Registry-Zugriff mit. Kippt die Netzklasse
        // unterwegs, gehört der Beweis einem Netz, in dem das Gerät nicht mehr ist — die Tür in
        // `recordBytesProven` lässt ihn dann fallen, und die frische Epoche schuldet ohnehin jeder
        // Zeile ihr volles Budget.
        let observedEpoch = healingEpoch.generation
        guard let match = try? await registry.attemptMatch(attemptID: attemptID),
              let sourceID = match.snapshot.sourceID,
              healingEpoch.recordBytesProven(sourceID: sourceID, observedIn: observedEpoch)
        else { return }
        await releaseWaitingRows(ofSource: sourceID, observedIn: observedEpoch)
    }

    /// Gibt allen bereits wartenden Zeilen dieser Quelle ihren rohen Start zurück.
    ///
    /// Der Scheduler-Durchlauf steht am Ende und nicht je Zeile: Es gibt einen Transfer-Platz, und
    /// ein Durchlauf je befreiter Zeile wäre dieselbe Auswahl mehrfach.
    private func releaseWaitingRows(
        ofSource sourceID: UUID, observedIn generation: DownloadHealingGeneration
    ) async {
        guard let rows = try? await registry.all() else { return }
        var released = false
        for row in rows where row.sourceID == sourceID && row.cellularStalled {
            released = await releaseStallProvenByNeighbour(row.id, observedIn: generation) || released
        }
        if released { await schedulePass() }
    }

    /// Nimmt die Marke einer Zeile zurück, weil die Nachbarzeile das Netz belegt hat.
    ///
    /// **Der Wiedereinstieg wird VOR dem Schreibvorgang verbraucht** — dieselbe Reihenfolge und
    /// derselbe Grund wie beim Vermerk der Zurückstellung: Er ist zugleich die Anti-Schleifen-
    /// Sicherung. Würde er erst nach einem bewiesenen Schreibvorgang zählen, könnten zwei
    /// gleichzeitig eintreffende Beweise beide durchlaufen, und der Deckel aus Grenze 2 wäre keiner
    /// mehr. Der Preis ist benannt: Scheitert der Schreibvorgang dreimal, bleibt die Zeile in
    /// dieser Epoche stehen — derselbe Zustand wie ohne diesen Eintrag, nur um drei Schreibversuche
    /// unwahrscheinlicher.
    @discardableResult
    func releaseStallProvenByNeighbour(
        _ id: UUID, observedIn generation: DownloadHealingGeneration
    ) async -> Bool {
        guard healingEpoch.consumeRevival(rowID: id, observedIn: generation) else { return false }
        guard let corrected = await retryingRegistryWrite({
            try await self.registry.apply(.cellularStallSuperseded, to: id)
        }) else { return false }
        await settle(corrected)
        return corrected.accepted
    }
}
