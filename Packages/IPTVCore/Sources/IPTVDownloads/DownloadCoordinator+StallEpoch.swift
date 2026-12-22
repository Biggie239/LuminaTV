import Foundation
import IPTVModels

// Die Epochen-Nachbedingung der Zurückstellung — eigener Dateischnitt nach dem Muster von
// `DownloadCoordinator+Healing` und `DownloadRegistry+Mutation`. Getrennt liegt nur der Quelltext;
// die Regel selbst ist genau EINE Stelle und soll es bleiben.

extension DownloadCoordinator {

    /// Der gemeinsame Abschluss **beider** Schreibtüren: die konkreten Folgeaufträge und die
    /// Epochen-Nachbedingung der Zurückstellung (B-686, ADR 0004).
    ///
    /// **Warum die Prüfung hier sitzt und nicht an den Auslösern.** `cellularStalled` bedeutet
    /// „dieser Zeile steht in dieser Netz-Epoche kein Versuch mehr zu". Wer das schreibt, muss es
    /// vorher wissen — und zwischen dem Wissen und der Niederschrift liegt immer der Aktorwechsel
    /// des Schreibvorgangs selbst. Eine Prüfung vor dem Schreiben schrumpft das Fenster, schließt
    /// es aber an keiner Stelle. **Vier Wege landen eine Marke:** der Fristablauf, der gescheiterte
    /// Heilweg, das synthetisierte Scheitern auf der Leitung — und die terminalen Übergänge, die
    /// eine bestehende Marke von `preempting` nach `queued` mitnehmen. Der vierte gehört gar keinem
    /// Auslöser; eine Liste von Auslösern wäre also von vornherein unvollständig gewesen. Genau das
    /// hat sich zweimal nacheinander gezeigt.
    ///
    /// **Die Regel ist deshalb eine Zustandsinvariante statt eines Vergleichs mit „damals":** Nach
    /// jedem angenommenen Schreibvorgang gilt „keine gelandete Marke, die die aktuelle Epoche nicht
    /// deckt". Sie ist ereignis-agnostisch — jedes künftig hinzukommende Ereignis, das eine Marke
    /// landet, erbt sie, ohne dass jemand daran denken muss. Dieselbe Bauform, die `recordStalled`
    /// mit seiner eigenen Tür schon hat.
    ///
    /// **Warum sie keine legitime Marke trifft.** Jeder rechtmäßige Weg zu einer frisch gelandeten
    /// Marke setzt voraus, dass die **aktuelle** Epoche dieser Zeile **keinen** Versuch mehr
    /// schuldet — weder roh noch geheilt (B-739). Beim Fristablauf nach verbrauchtem Roh- und
    /// Heilweg ist `confirmsStall: true` per Konstruktion genau das, und der Rohverbrauch ist vor
    /// dieser Prüfung vermerkt — sonst sähe die Nachbedingung denselben Fall wie den vorgezogenen
    /// Heilweg ohne Rohversuch und löschte die verdiente Marke. Beim gescheiterten Heilweg nach
    /// der eigenen Frist hat `recordHealed` die Zeile synchron unmittelbar davor eingetragen.
    /// Umgekehrt gelesen: Sagt die Epoche im Landemoment „dieser Zeile steht noch ein Versuch zu",
    /// dann ist die Marke unverdient — entweder weil die Epoche kippte, oder weil ein vorgezogener
    /// Heilweg den Rohversuch nie hat laufen lassen.
    ///
    /// **Und sie kann nur zugunsten der Zeile irren:** Sie gewährt höchstens den Rohversuch, den die
    /// frische Epoche ohnehin schuldet, und der `healed`-Deckel bezahlt je Epoche weiterhin nur
    /// einen Rohversuch und einen Heilweg. Ein Karussell entsteht daraus nicht.
    ///
    /// **Bewusst auch nach einem Kaltstart** (Nutzerentscheid 2026-08-09): Eine Zeile, die beim
    /// Prozesstod mitten in einer Übertragung stand und deren Startabgleich eine Marke landet,
    /// bekommt in der frischen Prozess-Epoche ihren Rohversuch zurück. Das ist die Kaltstart-Doktrin
    /// aus ADR 0004 und kostet höchstens einen Versuch je App-Start — es gibt einen Transfer-Platz,
    /// und bereits wartende Zeilen fasst der Startabgleich nicht an (`DownloadReconcilePlan`).
    ///
    /// Keine Rekursion: Die Korrektur landet mit gelöschter Marke, ihre eigene Nachbedingung ist
    /// damit sofort erfüllt.
    ///
    /// `internal` statt `private`, weil die zweite Tür (`applyTerminalAndSettle`) in einer eigenen
    /// Datei liegt — reine Sichtbarkeitsweitung nach dem Muster von `ReceiverCoordinator` (B-525).
    /// Genau darauf beruht die Vollständigkeit: Es gibt im Koordinator exakt zwei Aufrufe von
    /// `registry.apply`, und beide enden hier.
    func settleAndDropStallFromEndedEpoch(_ result: DownloadApplyResult, to id: UUID) async {
        await settle(result)
        // **`accepted` ist die halbe Regel, nicht Kosmetik**: Ein ABGEWIESENER
        // Schreibvorgang liefert trotzdem die aktuelle Zeile zurück (`DownloadRegistry.apply`
        // füllt `snapshot` auch im `rejected`-Zweig). Ohne diese Bedingung genügte irgendein
        // verspätetes, abprallendes Ereignis auf einer **legitim** zurückgestellten Zeile, um ihre
        // Marke zu löschen — und aus der Nachbedingung würde genau der Rundumschlag beim
        // Epochenwechsel, den ADR 0004 begründet verwirft. Geprüft werden darf nur, was gerade
        // gelandet IST.
        guard result.accepted, let landed = result.snapshot, landed.cellularStalled else { return }
        // **Zwei Gründe, eine Marke fallen zu lassen — und sie schließen sich nicht aus.**
        //
        // ① Die Marke ist **unverdient**: Die Epoche schuldet dieser Zeile noch einen Versuch, weil
        //    sie kippte oder weil ein vorgezogener Heilweg den Rohversuch nie hat laufen lassen.
        //    Das ist die ursprüngliche Regel dieses Eintrags und bleibt unverändert.
        //
        // ② Die Marke ist **verdient, aber widerlegt** (B-739): Eine andere Zeile derselben Quelle
        //    hat in dieser Epoche über den teuren Pfad geliefert. Dann ist die Aussage „dieses Netz
        //    gibt für diese Zeile nichts her" nachweislich falsch, und die Zeile bekommt ihren
        //    rohen Start zurück — genau einmal je Epoche. Begründung und Grenzen in
        //    `DownloadCoordinator+StallRelease`.
        //
        // **Der Wiedereinstieg wird hier verbraucht, nicht nur gelesen.** Ohne das griffe ② bei
        // jedem weiteren Landen erneut, und aus dem Deckel würde ein Karussell.
        if !healingEpoch.stillOwesAnAttempt(rowID: id) {
            guard healingEpoch.mayReviveByProof(rowID: id, sourceID: landed.sourceID),
                  healingEpoch.consumeRevival(rowID: id, observedIn: healingEpoch.generation)
            else { return }
        }
        // **Mit derselben Beharrlichkeit wie die Niederschrift, die sie korrigiert**:
        // Ein einmaliger Schreibfehler dürfte hier nicht durchgehen. Die Marke, die stehen bliebe,
        // macht die Zeile auf dem teuren Pfad unwählbar — es gäbe also keinen „nächsten
        // Schreibvorgang", der es später richtet, und genau das unbegrenzte Warten wäre zurück,
        // gegen das dieser Eintrag angetreten ist.
        guard let corrected = await retryingRegistryWrite({
            try await self.registry.apply(.cellularStallSuperseded, to: id)
        }) else {
            // **Auch drei Versuche können scheitern — und dann passiert hier bewusst nichts
            // weiter.** Die Marke bleibt stehen, die Zeile wartet wie eine regulär
            // zurückgestellte: der Zustand von vor diesem Eintrag, nur um drei Schreibversuche
            // unwahrscheinlicher. Den Lauf deswegen über `markTerminalEventUnprocessed` anzuhalten
            // wäre unverhältnismäßig — das ist die Antwort auf einen verlorenen TERMINALEN
            // Beweis, hier geht es um eine Rücknahme, deren Ausbleiben niemanden belügt.
            return
        }
        await settle(corrected)
    }
}
