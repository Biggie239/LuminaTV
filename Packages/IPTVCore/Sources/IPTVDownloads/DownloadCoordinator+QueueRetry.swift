import Foundation
import IPTVModels

/// **Was ein Durchlauf ergeben hat — und was daraus folgt** (B-681).
///
/// Eigene Datei, weil `DownloadCoordinator+Scheduling` mit dem Wiederanlauf über die
/// 400-Zeilen-Grenze lief. Der Schnitt ist keine Notlösung, sondern die passende Naht: Hier steht
/// ausschließlich, WIE ein Durchlauf endet und wer ihn zurückholt — nicht, wie er auswählt und
/// startet.
extension DownloadCoordinator {

    /// **Ein vorübergehend gescheiterter Durchlauf sorgt selbst für seinen nächsten Anlauf**
    /// (B-681).
    ///
    /// Zwei Ausstiege lassen die Zeile bewusst in der Warteschlange und beenden den Durchlauf: ein
    /// werfender Claim und eine vorübergehend unlesbare Quelle. Beide verzichten mit Absicht auf
    /// den sofortigen zweiten Anlauf — sonst liefe eine anhaltende Lesestörung im Kreis. Sie
    /// verließen sich dafür auf „irgendeinen späteren Anlass", und den lieferte bis B-681
    /// unfreiwillig jede unveränderte Pfadmeldung, alle 13–27 Sekunden.
    ///
    /// Diese Wette ist jetzt weg, also gehört der Anlass dorthin, wo der Fortschritt fehlt: in die
    /// Nachbedingung dieses Durchlaufs. Bleibt die Netzlage stabil und passiert sonst nichts, stünde
    /// die Zeile sonst unbegrenzt still, auch nachdem die Störung längst vorbei ist.
    ///
    /// **Höchstens ein ausstehender Anlauf.** Der Griff wird nicht ersetzt, solange einer offen ist
    /// — sonst stapelten sich bei anhaltender Störung die Wecker. Hält die Störung an, ergibt das
    /// einen Durchlauf je Frist statt einen alle 13–27 Sekunden; ist sie vorbei, hört es von selbst
    /// auf, weil ein erfolgreicher oder leerer Durchlauf keinen neuen Wecker schärft.
    ///
    /// Die Wartezeit ist eine Abwägung, keine Messung: lang genug, um eine Störung abklingen zu
    /// lassen, kurz genug, dass eine wartende Zeile nicht spürbar hängt.
    func armQueueRetry() {
        // **Die Epoche zählt Ansprüche, nicht Wecker**. Fällt die zweite
        // Störung auf einen schon stehenden Wecker, wird zwar nichts Neues gestellt — der Anspruch
        // ist aber ein neuer. Ohne diese Zeile bliebe die Epoche stehen, und ein Durchlauf aus
        // derselben Epoche dürfte einen Wecker abbestellen, den eine Störung nach seinem Beginn
        // verlangt hat. Deshalb steht der Zähler VOR dem Zusammenlegen.
        queueRetryEpoch &+= 1
        guard queueRetryHandle == nil else { return }
        queueRetryHandle = deadlines.schedule(after: Self.queueRetryDelay) { [weak self] in
            await self?.queueRetryFired()
        }
    }

    /// **Ein Durchlauf, der ohne Störung endet, macht den Wecker gegenstandslos**.
    ///
    /// Wird die Zeile inzwischen durch einen anderen Anlass gestartet — Netzwechsel, Nutzer-Absicht,
    /// Endereignis —, bliebe der Wecker sonst scharf und feuerte trotzdem: ein voller Durchlauf über
    /// den gesamten Bestand, also genau die Arbeit, die B-681 abstellen wollte. Bei mehreren
    /// aufeinanderfolgenden Störungen bliebe je einer davon übrig.
    ///
    /// Der Griff muss ausdrücklich abbestellt werden; ihn nur zu vergessen, ließe den Zeitgeber
    /// weiterlaufen.
    ///
    /// **Nur der eigene Wecker**: `observedAt` ist die Epoche, die der
    /// Durchlauf zu seinem Beginn gesehen hat. Stimmt sie nicht mehr, hat inzwischen ein anderer
    /// Durchlauf einen Wecker für eine echte Störung gestellt, und das Ergebnis dieses Durchlaufs
    /// ist überholt — es wurde vor der Störung gelesen und kann nichts über sie aussagen. Ein
    /// überflüssiger Wecker kostet einen Durchlauf; ein zu Unrecht abbestellter lässt die Zeile
    /// endlos stehen. Deshalb wird im Zweifel nicht abbestellt.
    func cancelQueueRetry(observedAt epoch: UInt64) {
        guard queueRetryEpoch == epoch else { return }
        // Der allgemeine Scheduler kann nur seinen eigenen Auswahl-Anlauf für erledigt erklären.
        // Eine Aktivierungs-Absicht, die auf diesen Wecker angewiesen ist, ist ein unabhängiger
        // Grund für ihn und darf dadurch nicht verschwinden.
        guard !activationIntentNeedsQueueRetry else { return }
        guard claimedFailureRequeues.isEmpty else { return }
        queueRetryHandle?.cancel()
        queueRetryHandle = nil
    }

    /// **Braucht die Aktivierungs-Absicht diesen Wecker als Rückweg?**
    ///
    /// Die Frage wird an zwei Stellen gestellt — beim Abbestellen und nach dem Ablauf — und stand
    /// deshalb zweimal im Code. Die beiden Fassungen sind auseinandergelaufen: Die eine schützte
    /// den Wecker auch bei **inaktiver** App, und damit konnte ein völlig störungsfreier
    /// Hintergrund-Durchlauf seinen eigenen Wecker nicht mehr abbestellen. Er feuerte 30 Sekunden
    /// später, richtete für die Absicht nichts aus und lief trotzdem über den ganzen Bestand —
    /// genau die Arbeit, die B-681 abgestellt hat.
    ///
    /// **Warum „nur bei aktiver App" für den Neustart richtig ist:** Bei inaktiver App wird der
    /// Neustart gar nicht erst versucht — es kann also keinen unterbrochenen Schreibvorgang geben,
    /// den ein Wecker wiederholen müsste. Eingelöst wird die Absicht dann von der nächsten
    /// Aktiv-Meldung, nicht von einem Zeitgeber. Die **Rücknahme** dagegen läuft unabhängig von
    /// der Lage der App und braucht ihren Wecker immer.
    var activationIntentNeedsQueueRetry: Bool {
        switch activeAttempt?.activationRestart {
        case .withdrawalNeeded: return true
        case .needed: return isAppActive
        case .notNeeded, .requesting, .withdrawing, nil: return false
        }
    }

    /// Der Wecker ist abgelaufen: Griff loslassen, dann einen normalen Durchlauf.
    func queueRetryFired() async {
        queueRetryHandle = nil
        // **Auch eine liegengebliebene Netzwechsel-Korrektur hängt an diesem Wecker** (B-719):
        // Scheitert ihr Schreibvorgang am erschöpften Pfad, kehrt der Beleg
        // zurück — ohne diesen Rückweg wartete er auf die nächste Epochenrotation, und die kann
        // Stunden entfernt sein. Zuerst, weil eine korrigierte Zeile den Durchlauf darunter
        // überhaupt erst lohnend macht.
        await redeemClaimedFailureRequeues()
        await restartActiveAttemptIfBegunInactive()
        // **Erst nach dem Versuch gefragt**, nicht davor: Hat genau dieser Versuch den Wecker wegen
        // einer weiteren Registry-Störung neu geschärft, darf der allgemeine Scheduler ihn nicht
        // als „sauber beendet" abbestellen.
        if activationIntentNeedsQueueRetry { return }
        // Dieselbe Sicherung für eine liegengebliebene Netzwechsel-Korrektur: `schedulePass`
        // endet bei einer weiter `failed`-Zeile mit `.done` und bestellte sonst den gerade
        // neu gestellten Wecker ab.
        if !claimedFailureRequeues.isEmpty { return }
        await schedulePass()
    }

    /// Was ein Anlauf ergeben hat — **„nichts zu tun" und „ging gerade nicht" sind zwei
    /// verschiedene Antworten** (B-681).
    ///
    /// Vorher stand hier ein `Bool`, und beide Fälle waren dasselbe `false`. Genau daran ist die
    /// Frage nach dem nächsten Anlass unsichtbar geworden: Ein leerer Durchlauf braucht keinen,
    /// ein vorübergehend gescheiterter sehr wohl.
    enum ClaimOutcome {
        /// Der Platz ist frei, ein weiterer Anlauf lohnt — dieselbe Aussage, die der frühere
        /// `true`-Rückgabewert trug.
        case continueScanning
        /// Für diesen Durchlauf ist nichts mehr zu tun. Kein Grund, später von allein
        /// wiederzukommen: Läuft ein Transfer, holt ihn sein Endereignis zurück.
        case done
        /// Vorübergehend gescheitert — die Zeile wartet weiter und braucht einen späteren Anlass.
        case transientFailure
    }
}
