import Foundation
import IPTVModels

// Das Vokabular der einen Tür — eigener Dateischnitt nach dem Muster von
// `DownloadRegistry+Mutation`. Getrennt liegt nur der Quelltext: Hier steht, WAS beobachtet werden
// kann, in `DownloadTransition.swift` die Regel, was daraus folgt. Die Tabelle dort bleibt
// ausdrücklich EINE Verzweigung; dieser Schnitt teilt sie nicht auf.

/// Was einem Download widerfahren kann. **Jede** Zustandsänderung geht als eines dieser
/// Ereignisse durch dieselbe Tür (`DownloadRegistry.apply`) — auch Fortschritt und Pfadablage.
///
/// Genau daran ist der Vorgängerentwurf gescheitert: Dort hatte jede Änderung ihre eigene
/// Methode mit eigener Absicherung, und zwei davon waren trotz vieler Korrekturen nie erreicht
/// worden (`updateProgress` prüfte nur den Status, `recordHLSAssetPath` gar nichts). Eine Regel,
/// die pro Aufrufstelle nachgerüstet wird, ist nie fertig.
///
/// Ereignisse mit `attemptID` stammen von einer Beobachtung über einen konkreten Versuch. Sie
/// werden nur ausgeführt, wenn die Zeile ihn noch als aktuellen oder dauerhaft gehaltenen
/// Altversuch trägt. Beide Prüfungen liegen in der Registry, nicht bei den Aufrufern.
///
/// **Gebunden ist nicht nur, was der Systemauftrag meldet, sondern alles, was ÜBER einen Versuch
/// beobachtet wurde** — auch die Verdrängung und der Startabgleich. Eine solche Beobachtung kann
/// zwischen ihrer Entstehung und ihrer Ausführung veralten: Ein Abbruch mit sofortigem neuen
/// Versuch umgeht die Ereigniskette bewusst, weil er die Zeile als Ganzes meint. Ungebunden bleibt
/// ausschließlich, was **keinen Versuch beobachtet** — das Kriterium steht hier statt einer Anzahl,
/// damit es beim nächsten hinzukommenden Ereignis nicht veraltet.
public enum DownloadEvent: Sendable, Equatable {
    // MARK: Nutzer-Absichten — ungebunden, sie meinen die Zeile als Ganzes
    case userRequestedCancel
    case userRequestedRemove
    case userRequestedRetry

    // MARK: Warteschlange
    /// Der Scheduler reserviert die Zeile und prägt dabei die Versuchskennung. Ungebunden: Er
    /// prägt den Versuch erst, es gibt noch keinen zu prüfen.
    case claimed(attemptID: UUID)
    /// Ein für Mobilfunk freigegebener Auftrag verdrängt diesen im Mobilfunknetz hängenden.
    case preempted(attemptID: UUID)
    /// **Das Netz hat unter dem laufenden Transfer gewechselt, und das System hat ihn gekappt**
    /// (B-719).
    ///
    /// Bewusst NICHT `preempted`: Verdrängt hat hier niemand — die Zeile hat ihren Auftrag an einen
    /// Pfadwechsel verloren, den weder sie noch der Scheduler ausgelöst haben. Beide enden zwar in
    /// derselben Zielzelle, aber ein Protokoll, das hier „verdrängt" behauptet, beschreibt einen
    /// Vorgang, den es nicht gab.
    ///
    /// Und bewusst nicht `transferFailed`: Im neuen Netz ist derselbe Titel sofort wieder ladbar.
    /// Ihn der Nutzerin als endgültig gescheitert zu zeigen, während ein Neuanlauf in derselben
    /// Sekunde gelingen würde, war der Befund aus der Gerätemessung vom 2026-08-15.
    ///
    /// **Er wird aus `downloading` UND aus `preempting` angenommen**: Ein Wechsel in
    /// eine teure Lage lässt den Scheduler im selben Moment eine Verdrängung schreiben. Trifft die
    /// Meldung des gekappten Transfers danach ein, steht die Zeile schon auf `preempting` — und
    /// dieses Ereignis ist dann ihr einziges terminales. Ohne die zweite Kante prallte es ab, die
    /// Zeile bliebe angehalten und hielte den einen Transfer-Platz. Dieselbe Lehre wie bei
    /// `cellularStallConfirmed`.
    case networkClassChangedMidTransfer(attemptID: UUID)
    /// Der Abbruch eines laufenden Auftrags wurde angefordert, ist aber noch nicht terminal.
    case preemptionRequested(attemptID: UUID)
    /// Die Verdrängungsabsicht ist gegenstandslos geworden, **bevor** sie abgebrochen hat.
    ///
    /// Sie entsteht ausschließlich dort, wo die Absicht schon gespeichert ist, der Auftrag aber
    /// noch läuft: Kippt die Netzlage während des Schreibvorgangs zurück auf erlaubt, darf der
    /// Transfer nicht sterben. Ohne diesen Rückweg bliebe nur „trotzdem abbrechen" — und das
    /// verwirft den Teilfortschritt eines gesunden Transfers.
    case preemptionWithdrawn(attemptID: UUID)
    /// Der Versuch hat auf der Mobilfunk-Sitzung unter teurer Netzlage die Erste-Byte-Frist
    /// überschritten (B-676).
    ///
    /// **Er endet wie eine Verdrängung, und das ist Absicht:** Der Abbruch ist erst angefordert,
    /// die Versuchskennung bleibt bis zum terminalen Ereignis, und die Zeile kehrt danach in die
    /// Warteschlange zurück statt zu scheitern — sie soll im WLAN von selbst weiterlaufen. Ein
    /// eigener Zielzustand hätte eine zweite Übergangsfamilie samt eigener Nachbarfälle erzeugt.
    ///
    /// **Was ihn von der Verdrängung unterscheidet, steht nicht im Zielzustand, sondern an der
    /// Zeile:** `confirmsStall` setzt `cellularStalled`. Ohne diese Marke wäre die Zeile in der
    /// Warteschlange sofort wieder startbar, und aus dem sichtbaren Rückfall würde eine Schleife.
    ///
    /// **`false` heißt: Es steht noch ein Versuch aus** — der Heilweg nach dem eigenen
    /// Fristablauf, oder der Rohversuch nach einem vorgezogenen Heilweg (B-739). Dann soll die
    /// Zeile ausdrücklich wieder startbar sein. Scheitern beide, bestätigt `cellularStallConfirmed`
    /// die Zurückstellung.
    case firstByteDeadlineExpired(attemptID: UUID, confirmsStall: Bool)
    /// Der Heilversuch ist gescheitert; die Zeile wartet ab jetzt sichtbar auf WLAN
    /// (B-676 PR B, ADR 0004).
    ///
    /// **Er sitzt vor dem Systemauftrag, nicht danach:** Der Heilweg scheitert in der
    /// Start-Pipeline — bei der Vorauflösung, an der Adressform oder an der Synthese —, also
    /// existiert noch kein Auftrag, den man abbrechen müsste. Die Zeile geht direkt zurück in die
    /// Warteschlange, gibt ihren Versuch frei und trägt die Marke.
    case cellularStallConfirmed(attemptID: UUID)
    /// Die Zurückstellung stammt aus einer Netz-Epoche, die es beim Schreiben nicht mehr gab
    /// (B-686, ADR 0004) — die Marke wird zurückgenommen, die Zeile darf roh neu anlaufen.
    ///
    /// **Ungebunden, und genau daran hängt seine Wirksamkeit.** Der Anlass ist eine Niederschrift,
    /// die während ihres eigenen Schreibvorgangs veraltet ist; die Korrektur wettläuft deshalb mit
    /// dem terminalen Ereignis des abgebrochenen Auftrags. Wäre sie an den Versuch gebunden und
    /// träfe `taskCancelled` zuerst ein, stünde die Zeile bereits ohne Versuchskennung in `queued`
    /// und die Korrektur prallte als `staleAttempt` ab — sie käme also ausgerechnet dann nicht an,
    /// wenn sie gebraucht wird. Sie beobachtet auch keinen Versuch, sondern die **Epoche**: Die
    /// Aussage „diese Zurückstellung gehört einem Netz, in dem das Gerät nicht mehr ist" gilt der
    /// Zeile als Ganzes und kann nicht veralten — Epochen sind Einmalkennungen, „ist nicht mehr
    /// dieselbe" wird nie wieder falsch.
    ///
    /// **Nur aus `queued` und `preempting` zulässig.** Beide Zustände sind genau die, in denen eine
    /// soeben geschriebene Zurückstellung stehen kann. Sobald die Zeile das Warten verlässt, löscht
    /// die Nachbedingung die Marke ohnehin selbst — ein späteres Eintreffen wäre gegenstandslos und
    /// wird von der Tabelle abgewiesen, statt eine legitime, frisch verdiente Marke zu treffen.
    ///
    /// Ohne Nutzdaten: Die einzige Wirkung ist das Zurücknehmen der Marke.
    case cellularStallSuperseded
    /// **Ein als gescheitert verbuchter Transportfehler war doch nur ein Netzwechsel** (B-719,
    /// Signalordnung).
    ///
    /// Die Meldung des gekappten Transfers und die Meldung der neuen Netzlage kommen über zwei
    /// voneinander unabhängige Kanäle; ihre Reihenfolge ist nicht zugesichert. Trifft der Fehler
    /// zuerst ein, sieht die Einordnung noch die alte Netzlage und verbucht ihn gewöhnlich — die
    /// Zeile steht auf `failed`, obwohl die unmittelbar folgende Netzmeldung sie sofort wieder
    /// lauffähig machte.
    ///
    /// Statt auf die Ordnung zu hoffen, holt die **zweite** eintreffende Meldung die Entscheidung
    /// nach: Wer zuletzt kommt, weiß beides. Ungebunden wie `cellularStallSuperseded`, und aus
    /// demselben Grund — die Aussage gilt der Zeile als Ganzes, ihr Versuch ist mit dem Scheitern
    /// längst freigegeben, und an eine Kennung gebunden prallte die Korrektur genau dann ab, wenn
    /// sie gebraucht wird.
    case failureSupersededByNetworkChange
    /// Die Quelle existiert beim Start nicht mehr. Ungebunden, weil die Beobachtung der Zeile als
    /// Ganzes gilt: `queued` kann seit B-641 vorübergehend noch eine alte Versuchskennung tragen,
    /// die beim sichtbaren Scheitern als Altversuch archiviert wird. Scheitert die Auflösung erst
    /// NACH dem Claim, ist das `transferFailed(attemptID:reason: .sourceUnavailable)` aus
    /// `preparing`.
    case sourceUnavailable

    /// Der nächste Systemauftrag dieses Versuchs wird eine selbst synthetisierte IPv6-Adresse
    /// verwenden (B-676 PR B, ADR 0004).
    ///
    /// **Er steht VOR `begin`, und das ist der ganze Punkt**: Stirbt der Prozess
    /// zwischen der Auftragserzeugung und dem Startvermerk, adoptiert der Startabgleich den
    /// lebenden Auftrag über `reconciledTaskAlive` — und das Ereignis trägt keine Adressform. Läge
    /// die Marke erst im Vermerk, wüsste die Pflicht-Neustart-Regel nach einem Kaltstart nichts von
    /// der synthetisierten Adresse und ließe den Transfer im WLAN stumm weiterlaufen.
    ///
    /// Wird der Auftrag danach gar nicht erst erzeugt, ist das unschädlich: Die Zeile geht ohne
    /// Versuch zurück in die Warteschlange, und die Nachbedingung löscht die Marke dort.
    ///
    /// Gespeichert wird ausschließlich der Wahrheitswert, nie die Adresse (ADR 0002).
    case startWillUseSynthesizedAddress(attemptID: UUID)

    // MARK: Zugang anderswo genutzt (B-859)
    /// Die Zeile soll wegen `reason` warten: Der Abbruch mit Fortsetzungsblock ist angefordert,
    /// aber noch nicht terminal. Wie `preemptionRequested` — erst persistieren, dann beenden —,
    /// nur dass das Ziel `suspended` statt `queued` heißt.
    case suspensionRequested(attemptID: UUID, reason: DownloadSuspensionReason)
    /// Der Transport hat den Auftrag auf **unseren** Wunsch beendet. `resumable` heißt: Er hat einen
    /// Fortsetzungsblock im Prozessspeicher; sonst startet das Fortsetzen bei null.
    case taskSuspended(attemptID: UUID, resumable: Bool)
    /// Der Anbieter hat den Transfer **nach vorhandenen Bytes** gekappt oder abgelehnt — der Zugang
    /// wird anderswo genutzt (`DownloadContentionCheck`). Terminal wie ein Fehlschlag, nur dass die
    /// Zeile wartet statt zu scheitern. `resumable` wie bei `taskSuspended`.
    case transferContended(attemptID: UUID, resumable: Bool)
    /// **Geparkt unter der eigenen Wiedergabe** (B-907 PR 3b): Ein auftragsloser Start
    /// (`preparing`, kein Systemauftrag) wartet, ohne je zu laufen — **ein einziger Übergang**
    /// `preparing` → `suspended(.ownPlayback)`, der Kennung, Bytes und Fortsetzungsblock behält. Es gibt
    /// keinen Zwischenzustand `preempting` ohne Auftrag, den niemand je beenden würde. Nur der Park-Pfad
    /// der Start-Pipeline sendet ihn.
    case parkedForOwnPlayback(attemptID: UUID)
    /// Der Scheduler setzt eine freigegebene `suspended`-Zeile fort. Anders als `claimed` prägt er
    /// **keine** neue Kennung: Der Fortsetzungsblock ist an die alte gebunden.
    case resumeClaimed(attemptID: UUID)
    /// Ein fortgesetzter Auftrag ist gescheitert, **bevor** ein neues Byte kam — der Block war
    /// unbrauchbar. Die Zeile kehrt in die Warteschlange zurück und startet beim nächsten Durchlauf
    /// frisch; je Kennung gibt es nur einen Fortsetzungsversuch.
    case resumeRejected(attemptID: UUID)

    // MARK: Transfer
    case taskStarted(attemptID: UUID, expectedByteCount: Int64?)
    case progressed(attemptID: UUID, byteCount: Int64, expectedByteCount: Int64?)
    /// Der Adapter hat die Systemdatei synchron in die Zwischenablage übernommen. Der Zielname
    /// entsteht daraufhin — VOR dem Verschieben, damit ein Absturz mitten im Verschieben die
    /// fertige Datei nicht heimatlos zurücklässt.
    ///
    /// **Mitgegeben wird nur die Endung, nie der Name.** Den bildet die Tür selbst aus dem
    /// Versuch, den sie ohnehin gerade geprüft hat. Ein Name, der zu einem anderen Versuch
    /// gehört, ist damit nicht bloß verboten, sondern unaussprechbar.
    case fileStaged(attemptID: UUID, containerExtension: String?)
    case transferFailed(attemptID: UUID, reason: DownloadFailureReason)
    case taskCancelled(attemptID: UUID)

    // MARK: Endablage
    /// Der Zielname steht bereits an der Zeile; er wird hier nicht erneut mitgegeben, damit es
    /// nur eine Quelle dafür gibt.
    case stored(attemptID: UUID, byteCount: Int64)
    case storeFailed(attemptID: UUID, reason: DownloadFailureReason)

    // MARK: Startabgleich
    /// Ein lebender Systemauftrag mit dieser Versuchskennung wurde vorgefunden.
    case reconciledTaskAlive(attemptID: UUID)
    case reconciledTaskMissing(attemptID: UUID)
    case reconciledStagedFilePresent(attemptID: UUID)
    case reconciledStagedFileMissing(attemptID: UUID)
    /// Ungebunden: Er betrifft eine `completed`-Zeile, die per Definition keinen Versuch mehr
    /// trägt, und die Beobachtung „diese Datei fehlt" kann nicht veralten — kein Übergang ändert
    /// den Pfad einer fertigen Zeile.
    case reconciledStoredFileMissing

    /// Die Versuchskennung, an die dieses Ereignis gebunden ist.
    ///
    /// Absichtlich ohne `default`: Ein neues Ereignis zwingt der Compiler hier zu einer
    /// Einordnung. Eine stillschweigend ungebundene Neuerung wäre genau das Loch, das dieser
    /// Anker schließt.
    var attemptID: UUID? {
        switch self {
        case let .taskStarted(attemptID, _),
             let .startWillUseSynthesizedAddress(attemptID),
             let .progressed(attemptID, _, _),
             let .fileStaged(attemptID, _),
             let .transferFailed(attemptID, _),
             let .stored(attemptID, _),
             let .storeFailed(attemptID, _),
             let .preempted(attemptID),
             let .networkClassChangedMidTransfer(attemptID),
             let .preemptionRequested(attemptID),
             let .preemptionWithdrawn(attemptID),
             let .firstByteDeadlineExpired(attemptID, _),
             let .cellularStallConfirmed(attemptID),
             let .suspensionRequested(attemptID, _),
             let .taskSuspended(attemptID, _),
             let .parkedForOwnPlayback(attemptID),
             let .transferContended(attemptID, _),
             let .resumeClaimed(attemptID),
             let .resumeRejected(attemptID),
             let .taskCancelled(attemptID),
             let .reconciledTaskAlive(attemptID),
             let .reconciledTaskMissing(attemptID),
             let .reconciledStagedFilePresent(attemptID),
             let .reconciledStagedFileMissing(attemptID):
            return attemptID
        case .claimed, .sourceUnavailable,
             .userRequestedCancel, .userRequestedRemove, .userRequestedRetry,
             .cellularStallSuperseded, .failureSupersededByNetworkChange,
             .reconciledStoredFileMissing:
            return nil
        }
    }

    /// Welche Datei dieses Ereignis als **vorhanden behauptet** — benannt nach seinem eigenen
    /// Versuch, nicht nach dem der Zeile.
    ///
    /// Wird ein Ereignis als veraltet abgewiesen, ist genau diese Datei herrenlos: Die Zeile
    /// trägt den Versuch nicht mehr, also wird kein Übergang sie je wieder erwähnen. Ohne diese
    /// Auskunft läge sie bis zum nächsten Kaltstart auf der Platte — bei einem Film sind das
    /// mehrere Gigabyte, die niemand vermisst und niemand aufräumt.
    ///
    /// Der Fall entsteht, weil die Ablage der Datei der Meldung darüber vorausgeht: Ein direkter
    /// Abbruch kann dazwischen liegen und seine Aufräumarbeit erledigt haben, bevor die Datei
    /// überhaupt da war.
    ///
    /// Wieder ohne `default`: Ein neues Ereignis muss auch diese Frage beantworten.
    var assertedArtifacts: Set<DownloadArtifact> {
        switch self {
        case .fileStaged, .reconciledStagedFilePresent:
            return [.staged]
        case .userRequestedCancel, .userRequestedRemove, .userRequestedRetry, .claimed, .preempted,
             .networkClassChangedMidTransfer,
             .preemptionRequested, .preemptionWithdrawn, .firstByteDeadlineExpired,
             .cellularStallConfirmed, .cellularStallSuperseded, .failureSupersededByNetworkChange,
             .startWillUseSynthesizedAddress,
             .suspensionRequested, .taskSuspended, .parkedForOwnPlayback, .transferContended,
             .resumeClaimed, .resumeRejected,
             .sourceUnavailable, .taskStarted, .progressed,
             .transferFailed, .taskCancelled, .stored, .storeFailed,
             .reconciledTaskAlive, .reconciledTaskMissing, .reconciledStagedFileMissing,
             .reconciledStoredFileMissing:
            return []
        }
    }
}
