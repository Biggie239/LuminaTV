import Foundation
import IPTVModels

/// Der Synthese-Heilversuch (B-676 PR B, ADR 0004).
///
/// **Was er repariert:** In einem IPv6-only-Mobilfunknetz mit NAT64/DNS64 verbindet der
/// Hintergrunddienst keine IPv4-Zahlen-Adresse. Der Anbieter leitet aber genau dorthin weiter. Der
/// App-Prozess kann beides, was dem Dienst fehlt: die Weiterleitung sehen **und** die Adresse nach
/// RFC 7050 in die im aktuellen Netz gültige IPv6-Adresse übersetzen. Er übergibt dem Dienst dann
/// ein Ziel, das dieser erreichen kann.
///
/// **Warum ausschließlich als Heilversuch und nie präventiv** — der zentrale Punkt von ADR 0004:
/// Eine synthetisierte Adresse gilt nur im Netz ihrer Entstehung. Präventiv umgeschrieben entstünde
/// beim Wechsel ins WLAN ein **neuer** stummer Hänger, dort wo das rohe Literal funktioniert hätte.
/// Der Rohversuch bleibt deshalb byte-identisch zu vorher; im gesunden Fall kostet dieser ganze Weg
/// keine einzige Zusatzanfrage (B-664).
///
/// **Seit B-719 PR 1 die neue Regel im teuren Netz: heilen zuerst, sonst sofort direkt.** Ein
/// direkter erster Versuch bringt in einem NAT64-Netz planmäßig kein einziges Byte — die stumme
/// Minute bis zur Erste-Byte-Frist war reine Wartezeit für etwas, das der Heilweg für rund 200 ms
/// löst. Jeder Start im teuren Netz nimmt deshalb zuerst den Heilweg; bringt er nichts, startet die
/// Zeile **in aller Regel im selben Zug roh** statt zu warten — das ist der Kern und die harte
/// Regel dieses Umbaus: In jedem Netz ohne NAT64 landete sonst jeder Download ohne einen einzigen
/// Versuch sichtbar in „Wartet auf WLAN".
///
/// **Eine schmale, bewusste Ausnahme davon** (B-676 PR A, „zweiter Anlass" der Erste-Byte-Frist):
/// Eine Zeile kann ihren rohen Versuch schon verbraucht haben, **bevor** sie hier je einen
/// Heilversuch bekam — sie begann in einem Netz ohne den teuren Gate (etwa WLAN) und wechselte erst
/// mitten im laufenden, bereits stumm gewordenen Transfer auf teuer. Scheitert für eine solche
/// Zeile jetzt auch der Heilversuch, sind beide Wege weg; noch einmal roh zu starten hieße, den
/// stummen Zyklus zu wiederholen, den die Erste-Byte-Frist eigentlich beenden soll. Erkannt wird
/// das an `rawAttemptConsumed` — derselben Buchführung, die B-739 schon führt —, nicht an einer
/// wiederbelebten Zweiteilung der Gründe.
///
/// **Der Drosselschutz sitzt jetzt vor der Anbieter-Kette, nicht mehr im Merker** (B-664). Zwei
/// Stufen, in dieser Reihenfolge: ① Eine rein lokale Fähigkeitsprüfung — bietet dieses Netz
/// überhaupt ein NAT64-Präfix (RFC-7050-Discovery über `ipv4only.arpa`, ohne Adress-Literal)? —,
/// einmal je Epoche zwischengespeichert. Ohne Präfix startet jede Zeile direkt, ohne dass der
/// Anbieter je eine Anfrage sieht. ② Ein Negativ-Urteil je (Quelle, Epoche): Scheitert die Kette an
/// einem quellenspezifischen Grund, deckelt das Urteil weitere Ketten derselben Quelle in dieser
/// Epoche auf keine mehr.
///
/// **Der Kaltstart-Merker aus dem Addendum vom 2026-08-16 ist mit PR 2 vollständig ausgebaut.** Er
/// war seit PR 1 bereits wirkungslos — jede Zeile im teuren Netz versucht den Heilweg ohnehin
/// zuerst —, blieb dort aber noch verdrahtet, um bei einer durchgefallenen Geräteabnahme sofort
/// wieder wirksam zu sein. Die Abnahme ist am 2026-08-23 bestanden; damit entfällt die
/// Rückfalloption, und mit ihr der Merker samt Tabelle.
///
/// **Jeder Fehlerpfad endet im sichtbaren Rückfall aus PR A** — Prehop ohne Antwort, kaputte oder
/// fehlende Weiterleitung, direkte Antwort statt Weiterleitung, ein abweisender Anbieter, kein
/// striktes Literal, ein HTTPS-Ziel, keine Synthese. Die Zeile sagt dann „Wartet auf WLAN", und das
/// ist die wahre Auskunft — aber immer erst, nachdem sie mindestens einen echten Versuch hinter
/// sich hat.
extension DownloadCoordinator {

    /// Wie viele Zeilen die aktuelle Netz-Epoche führt.
    ///
    /// Sie belegt zweierlei und ist deshalb keine reine Testauskunft: dass der Zustand nicht wächst
    /// (höchstens eine Zeile je angelegtem Download) und dass ein Klassenwechsel ihn wirklich
    /// verwirft.
    var healingEpochTrackedRows: Int { healingEpoch.trackedRows }

    /// Eine frische Netz-Epoche (B-719).
    ///
    /// **Die einzige Stelle, an der eine Epoche entsteht.** Bis PR 2 bündelte dieselbe Stelle auch
    /// das Säen aus dem persistierten Kaltstart-Merker; mit dessen Ausbau bleibt hier nur noch das
    /// Anlegen — die Bündelung selbst bleibt aus derselben Lehre sinnvoll: Eine Liste von
    /// Rotationsstellen, an denen jemand an eine zweite Aufgabe denken muss, wäre von der nächsten
    /// hinzukommenden Stelle wieder unvollständig.
    func rotateHealingEpoch() {
        healingEpoch = DownloadHealingEpoch()
        // **Das Requeue-Budget der Fortschritts-Frist endet mit derselben Epoche** (B-735 PR 2).
        // Es gehört hierher und an keine zweite Stelle: Der gespeicherte Wert IST die
        // Generation, nach der Rotation ist jeder Eintrag konstruktiv inert — Räum-Ort und
        // Bedeutung fallen also zusammen. Die Alternative, am terminalen Ende einer Zeile zu
        // räumen, wurde verworfen: Terminales Ende hat mehrere Pfade (Löschen, Abschluss,
        // endgültiges Scheitern, Startabgleich), und eine Aufzählung davon war in dieser Serie
        // schon mehrfach unvollständig — dieselbe Lehre wie bei der Bündelung oben.
        progressStallRequeues.removeAll(keepingCapacity: true)
    }

    /// Die Adresse für den nächsten Start (B-719 PR 1).
    ///
    /// **Gibt in aller Regel niemals `nil` zurück.** Scheitert der Heilversuch, startet die Zeile
    /// im selben Zug roh — das ist der Kern dieses Umbaus und verhindert die schwere Regression,
    /// in der jeder Download ohne einen einzigen Versuch sichtbar in „Wartet auf WLAN" landet.
    ///
    /// **Eine schmale Ausnahme bleibt** (siehe Kopf dieser Datei, B-676 PR A): Hat eine Zeile ihren
    /// rohen Versuch schon verbraucht, BEVOR sie hier je einen Heilversuch bekam — weil sie in einem
    /// Netz ohne den teuren Gate begann und erst mitten im Transfer auf teuer wechselte —, und
    /// scheitert jetzt auch der Heilversuch, sind beide Wege weg. `nil` heißt dann: Der Heilweg ist
    /// gescheitert und die Zeile wurde bereits ins sichtbare Warten überführt.
    func healedURL(
        for row: DownloadSnapshot, attemptID: UUID, rawURL: URL, pool: DownloadSessionPool
    ) async -> DownloadHealedStart? {
        let raw = DownloadHealedStart(url: rawURL, usesSynthesizedAddress: false, bornIn: nil)
        guard pool == .allowsCellular, networkClass == .expensive else { return raw }
        // **B-739 bleibt gültig:** Hat diese Zeile ihren Heilversuch in dieser Epoche schon
        // verbraucht — etwa weil ein erster synthetisierter Versuch stumm blieb und requeued
        // wurde —, bekommt sie keinen zweiten. Der zweite Start läuft direkt. Kein Fall für die
        // Ausnahme unten: Ist `healed` schon gesetzt, hat GENAU DIESER Aufruf (der es gesetzt hat)
        // die Ausnahme bereits geprüft — ein späterer Aufruf muss sie nicht erneut stellen.
        guard healingEpoch.wouldHealAfterOwnDeadline(rowID: row.id) else { return raw }
        // **① Die Fähigkeitsprüfung vor der Kette** (B-719 PR 1): Bietet dieses Netz überhaupt ein
        // NAT64-Präfix? Rein lokal, einmal je Epoche. Ohne Präfix sieht der Anbieter in dieser
        // Epoche keine einzige Vorauflösungsanfrage — das ist der eigentliche Ersatz für den
        // Sofort-Widerruf des Merkers (B-664).
        guard await networkOffersNAT64() else {
            return await fallenBackOrStalled(raw, for: row, attemptID: attemptID)
        }
        // **② Das Negativ-Urteil je (Quelle, Epoche)** (B-719 PR 1): Hat die Synthese dieser Quelle
        // in dieser Epoche schon einmal nicht geholfen, bleibt es bei dieser einen Kette — dieselbe
        // Drosselschutz-Zusage, die vor PR 1 der Sofort-Widerruf des Merkers trug.
        guard healingEpoch.synthesisMayStillHelp(sourceID: row.sourceID) else {
            return await fallenBackOrStalled(raw, for: row, attemptID: attemptID)
        }

        // Die Epoche der Entscheidung. Sie reist durch die Vorauflösung und die Übersetzung mit —
        // beides echte Netzaufrufe.
        let observedEpoch = healingEpoch.generation
        let synthesized = await synthesizedTarget(for: rawURL, attemptID: attemptID)
        // **Ein Ergebnis aus einer vergangenen Epoche wird verworfen**.
        // Die Prüfung sitzt in der Tür der Epoche, nicht hier: Ein Netzwechsel hin und zurück
        // (`teuer → frei → teuer`) ist an der Netzklasse nicht zu erkennen, und ohne diese Tür
        // trüge die neue Epoche ein Urteil über ein Netz, in dem das Gerät nicht mehr ist.
        guard healingEpoch.recordHealed(
            rowID: row.id, succeeded: synthesized != nil, observedIn: observedEpoch
        ) else {
            // **Roh, nicht zurückgestellt.** Die synthetisierte Adresse gehörte dem verlassenen
            // Netz und ist tot; das rohe Ziel dagegen gilt überall. Die neue Epoche hat für diese
            // Zeile noch nichts bezahlt, ihr Rohversuch steht ihr also zu — und genau er ist es,
            // der hier startet. Ob er in diesem Netz überhaupt starten darf, prüft der Aufrufer
            // unmittelbar danach erneut.
            logDownloadSynthesis(attemptID: attemptID, outcome: .epochChanged)
            return raw
        }
        if let synthesized {
            return DownloadHealedStart(
                url: synthesized, usesSynthesizedAddress: true, bornIn: observedEpoch
            )
        }
        // **Der Heilweg hat nichts erbracht.** Das Negativ-Urteil aus ② deckelt weitere Ketten
        // dieser Quelle in dieser Epoche auf keine mehr, dann IMMER roh weiter — nie `nil`.
        healingEpoch.recordSynthesisDoesNotHelp(sourceID: row.sourceID, observedIn: observedEpoch)
        // Die harte Regel dieses PRs, mit einer schmalen, benannten Ausnahme — geprüft und
        // protokolliert in `fallenBackOrStalled`.
        return await fallenBackOrStalled(raw, for: row, attemptID: attemptID)
    }

    /// Der rohe Rückfall — außer die schmale Ausnahme aus B-676 PR A greift (B-719 PR 1).
    ///
    /// **Die harte Regel:** Ein gescheiterter (oder gar nicht erst versuchter) Heilweg schickt die
    /// Zeile in aller Regel roh los, nie ins Warten — sie hat noch keinen einzigen echten Versuch
    /// hinter sich, und ihre eigene Erste-Byte-Frist schützt sie danach weiter (Test 4 aus dem
    /// Plan).
    ///
    /// **Die schmale Ausnahme:** `rawAttemptConsumed` sagt „diese Zeile hatte schon einen stillen
    /// Fristablauf, bevor sie hier ihren Heilversuch bekam" — das passiert einer Zeile, die
    /// außerhalb des teuren Gates (etwa im WLAN) begann und erst mitten im laufenden Transfer auf
    /// teuer wechselte (`switchingToAnExpensivePathArmsTheDeadlineForTheRunningTransfer`). Für sie
    /// ist der Rohweg schon verbraucht; scheitert jetzt auch der Heilweg — oder greift schon eine
    /// der beiden Drosselschutz-Türen davor —, sind beide Wege weg. Noch einmal roh zu starten
    /// wiederholte genau den stummen Zyklus, den die Erste-Byte-Frist eigentlich beenden soll; ein
    /// Netz ohne NAT64 (Guard ①) oder eine bereits widerlegte Quelle (Guard ②) machte das sogar ganz
    /// ohne jeden weiteren Versuch. Direkt ins Warten ist hier strikt besser als eine weitere stumme
    /// Runde.
    private func fallenBackOrStalled(
        _ raw: DownloadHealedStart, for row: DownloadSnapshot, attemptID: UUID
    ) async -> DownloadHealedStart? {
        guard healingEpoch.rawAttemptConsumed(rowID: row.id) else {
            logDownloadSynthesis(attemptID: attemptID, outcome: .fellBackToRaw)
            return raw
        }
        await confirmStall(row, attemptID: attemptID)
        return nil
    }

    /// Überführt die Zeile ins sichtbare Warten — nur für die schmale Ausnahme oben: Sowohl der
    /// rohe als auch der Heilweg sind für diese Zeile in dieser Epoche bereits verbraucht.
    ///
    /// Es existiert noch kein Systemauftrag — der Heilweg scheitert **vor** `begin`. Deshalb wird
    /// hier nichts abgebrochen, sondern nur der Versuch freigegeben.
    ///
    /// **Eine Stelle, an der eine Warte-Marke einen Epochenwechsel überleben kann** (B-686,
    /// ADR 0004). `recordHealed` oben hat die Epoche unmittelbar davor geprüft, der Schreibvorgang
    /// hier ist aber selbst ein Wartepunkt: Kippt die Netzklasse `teuer → frei → teuer`, während er
    /// läuft, trägt die Marke ein Urteil aus einer beendeten Epoche.
    ///
    /// **Genau diese Stelle erzwingt die ungebundene Form der Korrektur.** Die Zeile steht danach
    /// in `queued` mit gelöschter Versuchskennung — eine versuchsgebundene Korrektur fände hier
    /// kein Ziel mehr und prallte als `staleAttempt` ab. `cellularStallSuperseded` beobachtet
    /// deshalb die Epoche statt eines Versuchs und ist in `queued` wie in `preempting` zulässig.
    /// Ausgelöst wird sie nicht hier, sondern in der Nachbedingung beider Türen
    /// (`settleAndDropStallFromEndedEpoch`) — dort trifft sie alle vier markensetzenden Wege.
    private func confirmStall(_ row: DownloadSnapshot, attemptID: UUID) async {
        guard let result = await applyTerminalAndSettle(
            .cellularStallConfirmed(attemptID: attemptID), to: row.id
        ), result.accepted else { return }
        // **Eine bestätigte Löschabsicht muss hier vollzogen werden**: Es gibt
        // keinen Systemauftrag — der Heilweg scheitert vor `begin` —, also wartet niemand mehr auf
        // ein Terminalereignis. Die Zeile hinge sonst bis zum nächsten Startabgleich in „Wird
        // entfernt"; dieselbe Regel wie überall: Wer beweisen kann, dass nichts mehr gemeldet wird,
        // vollzieht selbst.
        if result.snapshot?.status == .removing {
            await finishPendingRemoval(id: row.id)
        }
    }

    /// **Die Fähigkeitsprüfung** (B-719 PR 1, ①): Bietet dieses Netz überhaupt ein NAT64-Präfix?
    ///
    /// Rein lokal, ohne Adress-Literal, und **einmal je Epoche zwischengespeichert** — das ist der
    /// eigentliche Drosselschutz: Für jeden Nutzer außerhalb eines NAT64-Netzes kostet der gesamte
    /// Heilweg damit null Anbieter-Anfragen, unabhängig davon, wie viele Zeilen warten.
    private func networkOffersNAT64() async -> Bool {
        if let cached = healingEpoch.cachedNAT64Capability() { return cached }
        let observedEpoch = healingEpoch.generation
        let capable = await synthesizer.offersNAT64Prefix(
            timeout: DownloadPolicy.nat64DiscoveryTimeout
        )
        // Kippt das Netz während der Ermittlung, gehört das Ergebnis einem Netz, das es nicht mehr
        // gibt. Der sichere Rückfall ist der rohe Start; die neue Epoche ermittelt beim nächsten
        // Start frisch — dieselbe Tür wie überall in `DownloadHealingEpoch`.
        guard healingEpoch.recordNAT64Capability(capable, observedIn: observedEpoch) else {
            return false
        }
        return capable
    }

    /// Die Weiterleitung vorauflösen und ihr Ziel übersetzen — oder `nil` mit protokolliertem Grund.
    private func synthesizedTarget(for rawURL: URL, attemptID: UUID) async -> URL? {
        guard let target = await preresolvedTarget(from: rawURL, attemptID: attemptID) else {
            return nil
        }
        // **Nur ein striktes IPv4-Literal ist überhaupt zu heilen.** Einen Namen übersetzt der
        // DNS64-Resolver des Netzes selbst — deshalb funktionieren Namen im Mobilfunk bereits, und
        // deshalb hat der Heilweg dort nichts zu suchen.
        guard let literal = DownloadAddressSynthesis.strictIPv4Literal(of: target) else {
            logDownloadSynthesis(attemptID: attemptID, outcome: .noLiteralTarget)
            return nil
        }
        guard let address = await synthesizer.synthesizedIPv6(
            forIPv4Literal: literal, timeout: DownloadPolicy.synthesisTimeout
        ) else {
            // Der Regelfall außerhalb von NAT64 — und kein Fehler: `getaddrinfo` ist
            // selbstklassifizierend, es gibt hier schlicht nichts zu übersetzen.
            logDownloadSynthesis(attemptID: attemptID, outcome: .noSynthesis)
            return nil
        }
        guard let rewritten = DownloadAddressSynthesis.rewritten(target, toIPv6: address) else {
            // Praktisch nur ein HTTPS-Ziel: Dort ließe eine umgeschriebene Adresse die
            // Zertifikatsprüfung scheitern, und ein Heilversuch, der die Verschlüsselung
            // beschädigt, ist keiner.
            logDownloadSynthesis(attemptID: attemptID, outcome: .rewriteRefused)
            return nil
        }
        logDownloadSynthesis(attemptID: attemptID, outcome: .synthesized)
        return rewritten
    }

    /// Der Weiterleitung folgen, bis das eigentliche Ziel dasteht — **im App-Prozess, gedeckelt.**
    ///
    /// Der Hop-Deckel begrenzt, was eine fehlkonfigurierte Gegenstelle an Anfragen auslösen kann
    /// (B-664); ein abweisender Anbieter wird **nie** wiederholt (B-654).
    private func preresolvedTarget(from rawURL: URL, attemptID: UUID) async -> URL? {
        var current = rawURL
        for _ in 0..<DownloadRedirectPlan.hopLimit {
            guard let probe = await redirects.probe(
                url: current,
                headers: DownloadClientIdentity.headers(name: clientName, version: clientVersion),
                timeout: DownloadRedirectPlan.hopTimeout
            ) else {
                logDownloadSynthesis(attemptID: attemptID, outcome: .prehopUnanswered)
                return nil
            }
            switch DownloadRedirectPlan.step(
                statusCode: probe.statusCode, location: probe.location, from: current
            ) {
            case let .follow(next):
                current = next
                // Ein Ziel, das schon ein Literal ist, muss nicht weiterverfolgt werden: Es ist
                // genau das, was der Systemdienst nicht verbinden kann.
                if DownloadAddressSynthesis.strictIPv4Literal(of: next) != nil { return next }
            case .noRedirect:
                logDownloadSynthesis(attemptID: attemptID, outcome: .noRedirect)
                return nil
            case .refused:
                logDownloadSynthesis(attemptID: attemptID, outcome: .refused)
                return nil
            case .unusable:
                logDownloadSynthesis(attemptID: attemptID, outcome: .unusableLocation)
                return nil
            }
        }
        logDownloadSynthesis(attemptID: attemptID, outcome: .hopLimitReached)
        return nil
    }

}

/// Das Ergebnis der Adresswahl eines Starts.
///
/// **Ein Typ statt eines nackten `URL`**, weil die Adressform mitreisen muss: Der Startvermerk
/// speichert sie als Wahrheitswert an der Zeile, damit die Pflicht-Neustart-Regel sie nach einem
/// Kaltstart noch kennt. Die Adresse selbst lebt ausschließlich in diesem Durchlauf (ADR 0002).
struct DownloadHealedStart {
    let url: URL
    let usesSynthesizedAddress: Bool
    /// Die Netz-Epoche, in der diese Adresse entstanden ist — **nur bei synthetisierten Starts.**
    ///
    /// Ein rohes Ziel gilt in jedem Netz und hat deshalb keine Geburtsepoche. Eine synthetisierte
    /// Adresse hat sie zwingend: Sie ist außerhalb ihres Netzes tot, und der letzte Moment, in dem
    /// sich das noch folgenlos feststellen lässt, liegt unmittelbar vor der Auftragserzeugung.
    let bornIn: DownloadHealingGeneration?
}
