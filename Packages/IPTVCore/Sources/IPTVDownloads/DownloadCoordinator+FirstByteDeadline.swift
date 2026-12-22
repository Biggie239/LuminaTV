import Foundation
import IPTVModels

/// Die Erste-Byte-Frist: der sichtbare Rückfall für einen Mobilfunk-Transfer, der nie beginnt
/// (B-676).
///
/// **Der gemessene Befund, den sie beantwortet:** In einem IPv6-only-Mobilfunknetz mit NAT64/DNS64
/// verbindet `nsurlsessiond` eine IPv4-Zahlen-Adresse nicht — die Synthese nach RFC 7050, die der
/// App-Prozess selbst vornimmt, unterbleibt im Systemdienst. Die Sitzung meldet daraufhin gar
/// nichts: kein Byte, kein Fehler, keinen Antwortkopf. Ohne diese Frist stünde die Zeile bis zur
/// 24-Stunden-Grenze aus B-682 auf „lädt", und die Nutzerin sähe einen Fortschrittsbalken, hinter
/// dem nichts passiert.
///
/// **Vier Entwurfsentscheidungen tragen das hier, und jede hat ihren Grund in einer bereits
/// bezahlten Fehlerklasse:**
///
/// 1. **Die Überwachung hängt am Versuch, nicht an „läuft gerade etwas?".** Ein Versuch ist eine
///    Epoche. Ein Merker über den laufenden Transfer könnte nach einem Abbruch mit sofortigem
///    neuen Versuch dessen Nachfolger treffen — der hat seine eigene Minute noch vor sich.
/// 2. **Scharf, sobald der Systemauftrag entsteht — und beim Wechsel in eine teure Netzlage.**
///    Nicht erst mit dem Startvermerk: Nach `begin` gibt es mehrere Wege, die den Vermerk nie
///    erreichen (ein abgewiesener Vermerk, ein erschöpfter Schreibpfad, eine Übergabe an die
///    Verdrängung mit anschließender Rücknahme) — und auf jedem davon liefe ein echter Transfer
///    ohne Frist. Dieselbe Lehre wie bei `dl-begun`: Was auf mehreren Wegen fehlt, gehört an die
///    Stelle, an der es entsteht, nicht in jeden Ast. Der zweite Anlass fängt den Transfer, der im
///    WLAN auf der Mobilfunk-Sitzung beginnt und vor seinem ersten Byte auf Mobilfunk wechselt.
/// 3. **Ob wirklich kein Byte kam, sagt das System — nicht die Uhr.** Die erste
///    Fortschrittsmeldung löscht die Frist, aber das ist nur der schnelle Weg, nicht der Beweis:
///    Wird die App suspendiert, während der Systemdienst weiterlädt, liegen beim Fortsetzen
///    mehrere Meldungen im Puffer, und die abgelaufene Frist kann vor ihnen im Aktor ankommen. Sie
///    fragt deshalb beim Ablauf den Transport nach dem tatsächlichen Byte-Stand des Auftrags.
///    Ohne diese Rückfrage bräche sie einen gesunden Transfer samt seinem Fortschritt ab.
/// 4. **Erst persistieren, dann abbrechen — und der Guard sitzt IM Abbruch.** Der Schreibvorgang
///    gibt den Aktor frei; jede Beobachtung von vorher kann danach veraltet sein. Die Netzlage
///    wird deshalb unmittelbar vor dem Transport-Aufruf erneut gelesen, und der Byte-Stand gar
///    nicht mehr hier: Der Transport liest ihn und bricht im selben Block auf seiner
///    Delegate-Reihe ab. Ein dritter Check an dieser Stelle wäre nur ein weiterer Aufruf vorher
///    gewesen — und läge immer noch zwei Einreihungen von der Wirkung entfernt.
///
/// **Was damit geschlossen ist, und was nicht.** Für jeden in diesem Lauf begonnenen Auftrag gilt:
/// Vom erzeugten Systemauftrag bis zu seinem terminalen Ereignis ist er als aktiver Versuch
/// bekannt, und jeder Wechsel in eine teure Netzlage schärft seine Frist. Ehrlich offen bleiben
/// genau drei Fälle, und alle drei enden in der 24-Stunden-Frist aus B-682:
///
/// - **WLAN.** Dort ist ein langer Anlauf eine schwache Leitung, kein Befund.
/// - **Ein vom Startabgleich übernommener Transfer bei durchgehend teurer Netzlage.** Die Adoption
///   macht ihn zum aktiven Versuch, ein *späterer* Wechsel auf teuer schärft also auch für ihn —
///   nur wenn das Netz von der Adoption an ununterbrochen teuer ist, bekommt er keine Frist.
/// - **Ein Lauf, der am erschöpften Schreibpfad endet**, entschärft alle Fristen; der Auftrag kann
///   weiterleben und fällt beim nächsten Start unter den Fall darüber.
extension DownloadCoordinator {

    /// Schärft die Frist für den laufenden Versuch — **nur** auf der Mobilfunk-Sitzung unter
    /// teurer Netzlage.
    ///
    /// Der Zuschnitt ist die halbe Regel: Auf der WLAN-Sitzung wäre eine Minute ohne Byte kein
    /// Befund, sondern eine schwache Leitung, und ein mobilfunkfähiger Auftrag im WLAN überträgt
    /// über einen Pfad, für den dieser Befund nie gemessen wurde.
    func armFirstByteDeadline(
        attemptID: UUID, pool: DownloadSessionPool, networkClass: DownloadNetworkClass
    ) {
        guard pool == .allowsCellular, networkClass == .expensive else { return }
        // Ein bestehender Griff wird losgelassen, nicht überschrieben: Ein verlorener Griff feuerte
        // später ohne Ziel. Beide Anlässe können denselben Versuch treffen — ein Start unter teurer
        // Netzlage, gefolgt von einem Wechsel weg und wieder zurück.
        firstByteDeadlines.removeValue(forKey: attemptID)?.cancel()
        firstByteDeadlines[attemptID] = deadlines.schedule(
            after: DownloadPolicy.firstByteTimeout
        ) { [weak self] in
            await self?.firstByteDeadlineExpired(attemptID: attemptID)
        }
    }

    /// Schärft die Frist für einen **soeben erzeugten** Systemauftrag.
    ///
    /// **Mit der aktuellen Netzlage, nicht mit der geplanten.** Zwischen der Planung am Kopf des
    /// Scheduler-Durchlaufs und dem erzeugten Auftrag liegt der echte Netzaufruf der
    /// Adressauflösung. Wechselt die Nutzerin in dieser Zeit vom WLAN ins Mobilfunknetz, wäre die
    /// geplante Klasse veraltet — und die Frist fiele ausgerechnet im häufigsten Fall aus, nämlich
    /// „beim Verlassen des WLAN".
    ///
    /// Ohne bekannte Netzlage passiert nichts: Der Scheduler startet in diesem Zustand ohnehin
    /// nichts, und die erste Pfadmeldung schärft nach.
    func armFirstByteDeadlineForNewTask(attemptID: UUID, allowsCellular: Bool) {
        guard let networkClass else { return }
        armFirstByteDeadline(
            attemptID: attemptID,
            pool: DownloadSessionPool.pool(allowsCellular: allowsCellular),
            networkClass: networkClass
        )
    }

    /// Löscht die Frist eines Versuchs. Idempotent — sie wird aus mehreren Richtungen erreicht.
    ///
    /// **`true`, wenn hier wirklich ein Griff entnommen wurde** (B-735 PR 2): Ein Erste-Byte-Griff
    /// existiert ausschließlich für `pool == .allowsCellular` und `networkClass == .expensive` —
    /// genau der Zuschnitt der Fortschritts-Frist. `handleProgress` nutzt diesen Rückgabewert als
    /// Beleg, ohne selbst nachschlagen zu müssen, ob dieser Zuschnitt hier gilt.
    @discardableResult
    func disarmFirstByteDeadline(attemptID: UUID) -> Bool {
        guard let handle = firstByteDeadlines.removeValue(forKey: attemptID) else { return false }
        handle.cancel()
        return true
    }

    func disarmAllFirstByteDeadlines() {
        for handle in firstByteDeadlines.values { handle.cancel() }
        firstByteDeadlines.removeAll()
    }

    /// Die Frist ist abgelaufen. Ob daraus etwas folgt, entscheidet sich hier — im Aktor, auf dem
    /// aktuellen Stand.
    private func firstByteDeadlineExpired(attemptID: UUID) async {
        // **Der Griff ist zugleich die Epochenprüfung.** Wurde die Frist zwischen ihrem Ablauf und
        // diesem Aktor-Eintritt gelöscht — weil das erste Byte doch kam oder der Versuch endete —,
        // gibt es hier nichts mehr zu tun. Ein Vergleich mit `activeAttempt` allein sagte das
        // nicht: Der Versuch kann noch aktiv sein und trotzdem längst geliefert haben.
        guard firstByteDeadlines.removeValue(forKey: attemptID) != nil else { return }
        guard let active = activeAttempt, active.id == attemptID else {
            logDownloadFirstByteDeadline(
                attemptID: attemptID, pool: nil, networkClass: networkClass, outcome: .attemptGone
            )
            return
        }
        guard networkClass == .expensive else {
            // Die Netzlage hat gedreht. Der Auftrag liegt auf der mobilfunkfähigen Sitzung und darf
            // im WLAN weiterlaufen — ihn abzubrechen verwürfe einen Transfer, der auf dem neuen
            // Pfad sehr wohl anlaufen kann.
            logDownloadFirstByteDeadline(
                attemptID: attemptID, pool: active.pool, networkClass: networkClass,
                outcome: .networkNoLongerExpensive
            )
            return
        }
        guard let row = await stalledRow(attemptID: attemptID, pool: active.pool) else { return }
        await stopStalledTransfer(row, attemptID: attemptID, pool: active.pool)
    }

    /// Die Zeile dieses Versuchs — **nur, wenn wirklich nichts angekommen ist.** `nil` heißt: Es
    /// gibt hier nichts anzuhalten, und der Grund steht im Protokoll.
    ///
    /// Gibt bewusst die Zeile zurück und nicht den ganzen Treffer: Die versuchsbezogenen Netzdaten
    /// gehören hier niemandem — ob dieser Zeile in dieser Netz-Epoche noch ein Heilversuch zusteht,
    /// entscheidet `stopStalledTransfer` an der Zeile. Einen reicheren Rückgabewert zu führen, den
    /// niemand liest, legt genau die Verwechslung nahe, die es hier nicht gibt.
    private func stalledRow(
        attemptID: UUID, pool: DownloadSessionPool
    ) async -> DownloadSnapshot? {
        // **Der Beweis kommt vom System, nicht von der Uhr**. Dass die Frist nicht
        // gelöscht wurde, heißt nur, dass wir keine Meldung KONSUMIERT haben — nicht, dass keine
        // ankam. Nach einer Suspendierung ist genau das der Regelfall: Der Systemdienst lädt
        // weiter, die Meldungen stauen sich im Strom, und die Frist läuft beim Fortsetzen sofort
        // ab. Ohne diese Rückfrage stürbe hier ein gesunder Transfer samt Fortschritt.
        guard let received = await transport.receivedByteCount(attemptID: attemptID) else {
            logDownloadFirstByteDeadline(
                attemptID: attemptID, pool: pool, networkClass: networkClass, outcome: .attemptGone
            )
            return nil
        }
        guard received == 0 else {
            logDownloadFirstByteDeadline(
                attemptID: attemptID, pool: pool, networkClass: networkClass, outcome: .bytesArrived
            )
            return nil
        }
        // **Ein Lesefehler ist keine Antwort** — dieselbe Hausregel wie bei `handleFileStaged`, und
        // hier mit einer eigenen Folge: Die Frist gibt es je Versuch nur einmal. Würde ein
        // vorübergehend gescheitertes Lesen sie verbrauchen, liefe ein Null-Byte-Transfer danach
        // fristlos weiter. Sie wird deshalb neu geschärft statt aufgegeben.
        do {
            guard let match = try await registry.attemptMatch(attemptID: attemptID) else {
                logDownloadFirstByteDeadline(
                    attemptID: attemptID, pool: pool, networkClass: networkClass,
                    outcome: .attemptGone
                )
                return nil
            }
            // Ein gehaltener Altversuch zählt nur, solange er wirklich ein laufender Ersatz ist:
            // Eine Terminalbarriere und ein bloß archivierter Versuch haben keinen Transfer, den
            // diese Frist noch anhalten könnte.
            if match.role == .retained {
                guard match.resumeStatus == .preparing || match.resumeStatus == .downloading,
                      !match.awaitsTerminalEvent else {
                    logDownloadFirstByteDeadline(
                        attemptID: attemptID, pool: pool, networkClass: networkClass,
                        outcome: .attemptGone
                    )
                    return nil
                }
            }
            return match.snapshot
        } catch {
            if let networkClass {
                armFirstByteDeadline(attemptID: attemptID, pool: pool, networkClass: networkClass)
            }
            logDownloadFirstByteDeadline(
                attemptID: attemptID, pool: pool, networkClass: networkClass,
                outcome: .rowUnreadable
            )
            return nil
        }
    }

    /// Hält den Transfer an und überführt die Zeile über die eine Tür in das sichtbare Warten.
    ///
    /// **Die Reihenfolge ist dieselbe wie bei der Verdrängung:** erst die Absicht dauerhaft
    /// speichern, dann abbrechen. Wird der Übergang abgewiesen, wird nichts abgebrochen — der
    /// Auftrag gehört dann längst nicht mehr zu dieser Zeile.
    private func stopStalledTransfer(
        _ row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool
    ) async {
        // **Steht dieser Zeile in dieser Netz-Epoche noch ein Heilversuch zu?** (B-676 PR B).
        // Wenn ja, wird sie NICHT zurückgestellt: Sie soll gleich wieder starten dürfen, und der
        // nächste Start nimmt den Heilweg. Erst dessen Scheitern bestätigt das sichtbare Warten.
        //
        // **Gefragt wird ohne zu vermerken**: Die Antwort bestimmt die Nutzdaten des
        // Ereignisses, muss also vor dem Schreibvorgang vorliegen — der Vermerk selbst entsteht
        // erst, wenn der Abbruch bewiesen ist. Die Epoche der Frage reist bis dorthin mit; ein
        // Netzwechsel unterwegs macht die Beobachtung erkennbar veraltet, und die Tür der Epoche
        // lässt sie dann fallen.
        //
        // **Die NUTZDATEN dieses Ereignisses gehen NICHT durch die Epochen-Tür** (B-686, ADR 0004).
        // Kippt die Netzklasse `teuer → frei → teuer`, während der Schreibvorgang unten läuft,
        // trägt das Ereignis ein Urteil, das die frische Epoche nicht mehr fällen würde — sie
        // schuldet jeder Zeile wieder einen Rohversuch. **Das ist nicht folgenlos, und genau daran
        // ist die erste Einschätzung gescheitert:** Eine zu Unrecht zurückgestellte Zeile ist auf
        // dem teuren Pfad nicht wählbar (`DownloadPolicy.isRunnable`), und die Marke fällt erst mit
        // einem Start — den es dort nicht geben kann. Sie wartet bis zur nächsten unbeschränkten
        // Netzlage, auf einem dauerhaft mobil genutzten Gerät unbegrenzt.
        //
        // **Korrigiert wird dort, wo die Marke landet, nicht hier** — in der Nachbedingung beider
        // Schreibtüren (`DownloadCoordinator.settleAndDropStallFromEndedEpoch`). Zwei Gründe: Eine
        // Prüfung an dieser Stelle käme grundsätzlich zu früh (die Epoche kippt während des
        // Schreibvorgangs, nicht davor), und sie träfe nur diesen einen von vier Wegen, auf denen
        // eine Marke landet — der vierte sind die terminalen Übergänge, die eine bestehende Marke
        // von `preempting` nach `queued` mitnehmen und zu denen es gar keinen Auslöser gibt.
        //
        // Die naheliegende Alternative — die Marke erst nach dem bewiesenen Abbruch setzen —
        // scheidet ebenfalls aus: Sie ist zugleich die Anti-Schleifen-Sicherung, und trifft
        // `taskCancelled` zuerst ein, prallt ein versuchsgebundener Nachtrag als `staleAttempt` ab.
        // Übrig bliebe eine unmarkierte Zeile, die im teuren Netz sofort neu startet.
        let healingIsDue = pool == .allowsCellular
            && healingEpoch.wouldHealAfterOwnDeadline(rowID: row.id)
        // **B-739:** Die Marke heißt „dieser Zeile steht in dieser Epoche kein Versuch mehr zu".
        // Ein vorgezogener Heilweg hat den Rohversuch nie laufen lassen — ihn trotzdem zu
        // bestätigen schickte die nächste Staffelfolge ins Warten, obwohl Mobilfunk erlaubt ist.
        // Übersetzter Versuch: stall nur, wenn der Rohversuch schon verbraucht ist.
        // Roher Versuch: stall nur, wenn auch der Heilweg bereits weg ist.
        let confirmsStall = row.cellularSynthesized
            ? healingEpoch.rawAttemptConsumed(rowID: row.id)
            : !healingIsDue
        let observedEpoch = healingEpoch.generation
        guard let result = await applyTerminal(
            .firstByteDeadlineExpired(attemptID: attemptID, confirmsStall: confirmsStall),
            to: row.id
        ) else {
            logDownloadFirstByteDeadline(
                attemptID: attemptID, pool: pool, networkClass: networkClass, outcome: .notApplied
            )
            return
        }
        // **Der Rohverbrauch vor der Nachbedingung** (B-739): `settleAndDropStallFromEndedEpoch`
        // löscht jede Marke, der die Epoche noch einen Versuch schuldet. Ein vorgezogener Heilweg
        // hat `healed` schon gesetzt, `rawConsumed` aber nicht — die verdiente Marke nach dem
        // Rohversuch sähe dann aus wie die unverdiente nach dem Hinweis. Der Vermerk sitzt deshalb
        // hier, nicht erst nach dem bewiesenen Abbruch. Ein abgewiesener Schreibvorgang vermerkt
        // nichts; die drei Zweige, die einen früheren Vermerk widerlegen würden, gelten nur solange
        // der Heilweg noch zusteht.
        if result.accepted, confirmsStall, !row.cellularSynthesized {
            healingEpoch.recordStalled(rowID: row.id, observedIn: observedEpoch)
        }
        await settleAndDropStallFromEndedEpoch(result, to: row.id)
        guard result.accepted else {
            logDownloadFirstByteDeadline(
                attemptID: attemptID, pool: pool, networkClass: networkClass, outcome: .notApplied
            )
            return
        }
        // **Ab hier ohne jede Unterbrechung bis zur Entscheidung.** Der Schreibvorgang oben hat den
        // Aktor freigegeben; kippt die Netzlage in dieser Lücke, wäre der Abbruch dieselbe
        // Fehlentscheidung wie eine Verdrängung, die niemandem mehr hilft.
        guard networkClass == .expensive else {
            let withdrawn = await withdrawPreemption(row, attemptID: attemptID, pool: pool)
            logDownloadFirstByteDeadline(
                attemptID: attemptID, pool: pool, networkClass: networkClass,
                outcome: withdrawn ? .withdrawn : .withdrawalRejected
            )
            return
        }
        // **Der Guard sitzt IM Abbruch, nicht davor.** Zwischen dem Byte-Check weiter oben und
        // dieser Stelle liegen zwei Registry-Aufrufe; ein dritter Check hier wäre nur ein weiterer
        // Aufruf vorher und läge immer noch zwei Einreihungen von der Wirkung entfernt. Der
        // Transport liest den Byte-Stand und bricht im selben Block auf seiner Delegate-Reihe ab.
        let runID = activeAttempt?.id == attemptID ? activeAttempt?.runID : nil
        switch await transport.cancelIfWithoutBytes(attemptID: attemptID) {
        case .noLongerWanted:
            // Ohne Erlaubnis tritt dieser Ausgang nicht ein. Die Absicht steht schon; ohne
            // Abbruch muss sie zurück, sonst bleibt die Zeile auf `preempting`.
            let withdrawn = await withdrawPreemption(row, attemptID: attemptID, pool: pool)
            logDownloadFirstByteDeadline(
                attemptID: attemptID, pool: pool, networkClass: networkClass,
                outcome: withdrawn ? .withdrawn : .withdrawalRejected
            )
        case .cancelled:
            recordCancellationSpoken(attemptID: attemptID, runID: runID)
            // **Der Heilweg nach der eigenen Frist**: Der Transport
            // hat auf seiner Delegate-Reihe null Bytes festgestellt und im selben Block abgebrochen.
            // Der Vermerk sitzt hier, weil weiter oben eine Vermutung wäre — und die drei Zweige,
            // die sie widerlegen (`.bytesArrived`, `.noTask`, der Netzwechsel), müssten ihn jeder
            // für sich zurückrollen. Der Rohverbrauch nach einem vorgezogenen Heilweg steht dagegen
            // vor der Nachbedingung: Dort entscheidet er, ob die Marke verdient ist.
            if healingIsDue {
                healingEpoch.recordStalled(rowID: row.id, observedIn: observedEpoch)
            }
            // **Angefordert, nicht vollzogen:** Ob die Zeile dadurch wirklich ins Warten
            // zurückkehrt, sagt erst das terminale Ereignis.
            logDownloadFirstByteDeadline(
                attemptID: attemptID, pool: pool, networkClass: networkClass,
                outcome: .cancelRequested
            )
        case .bytesArrived:
            // Das erste Byte kam zwischen Prüfung und Wirkung. Die Zurückstellung ist damit
            // widerlegt — und sie wird über denselben Weg zurückgenommen wie eine gegenstandslos
            // gewordene Verdrängung. Eine neue Frist entsteht dabei nicht: Ihre Frage ist
            // beantwortet.
            //
            // **Die Nachhol-Marke geht mit**: Hier sind Bytes nachgewiesen.
            // Ohne diesen Verbrauch speicherte das nächste Aktivwerden eine zweite Verdrängung;
            // scheitert deren Rücknahme, bleibt ein gesunder Transfer auf `preempting`.
            let withdrawn = await withdrawPreemption(
                row, attemptID: attemptID, pool: pool, consumeActivationRestart: true
            )
            logDownloadFirstByteDeadline(
                attemptID: attemptID, pool: pool, networkClass: networkClass,
                outcome: withdrawn ? .withdrawn : .withdrawalRejected
            )
        case .noTask:
            recordCancellationSpoken(attemptID: attemptID, runID: runID)
            // Kein Auftrag mehr: Der Transfer ist in derselben Sekunde fertig geworden oder
            // gescheitert. Sein terminales Ereignis ist per Ordnungszusage unterwegs und führt die
            // Zeile aus `preempting` heraus — hier ist nichts zu tun.
            logDownloadFirstByteDeadline(
                attemptID: attemptID, pool: pool, networkClass: networkClass, outcome: .attemptGone
            )
        }
    }
}
