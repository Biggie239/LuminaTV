import Foundation
import IPTVModels

/// Die Identität einer Netz-Epoche — **der Grund, aus dem eine Beobachtung veralten kann.**
///
/// Ohne sie ließe sich nicht unterscheiden, ob eine Auskunft aus derselben Epoche stammt wie die
/// Niederschrift, die sie auslöst. Genau diese Frage hat drei Korrekturrunden lang Fehler produziert:
/// Zwischen dem Lesen und dem Schreiben liegt in jedem Fall ein Wartepunkt, und ein Netzwechsel in
/// dieser Lücke ist nicht die Ausnahme, sondern der Anlass des ganzen Mechanismus.
///
/// **Der Wert ist bewusst undurchsichtig.** Er wird nur auf Gleichheit geprüft; eine Reihenfolge
/// oder ein Zähler lüde dazu ein, aus ihm etwas über das Netz ableiten zu wollen.
struct DownloadHealingGeneration: Sendable, Equatable, Hashable {
    private let value = UUID()
}

/// Der Heil-Zustand **einer Netz-Epoche** (B-676, ADR 0004).
///
/// **Warum eine Epoche und kein dauerhafter Merker:** Eine synthetisierte Adresse gilt nur im Netz
/// ihrer Entstehung. Alles, was dieser Typ weiß, ist damit an genau ein Netz gebunden — wechselt
/// die Netzklasse, wird er verworfen und beginnt bei null. Das macht ihn selbstheilend: Eine
/// falsche Annahme über ein Netz überlebt dieses Netz nicht.
///
/// **Ein anderes Netz derselben Klasse erkennt er bewusst nicht** (Nutzerentscheid 2026-08-08) —
/// dafür gibt es auf iOS kein ehrliches Signal; die Grenze steht in ADR 0004.
///
/// **Seit B-719 PR 1 versucht jede Zeile im teuren Netz den Heilweg zuerst**, unabhängig von einer
/// Vorgeschichte — die alte Unterscheidung `ownDeadline`/`epochHint` (`DownloadHealingReason`)
/// entfiel damit ersatzlos. Der persistierte Kaltstart-Merker, der bis PR 1 dieselbe Zusage über
/// einen Prozesswechsel hinweg trug, ist seit **PR 2** vollständig ausgebaut (ADR 0004,
/// Addendum 2026-08-16): PR 1 hatte ihn nur wirkungslos gemacht, nicht entfernt.
///
/// **Er trifft keine Entscheidung über das Netz** — nur darüber, wem in dieser Epoche noch ein
/// Heilversuch zusteht. Ob überhaupt geheilt werden darf (Mobilfunk-Sitzung, teure Netzlage),
/// entscheidet der Aufrufer.
///
/// **Jede Niederschrift geht durch eine prüfende Tür**. Wer etwas
/// vermerken will, muss die Epoche nennen, in der er es beobachtet hat; passt sie nicht mehr, fällt
/// der Vermerk lautlos weg. Die Prüfung sitzt deshalb in der Tür und nicht an den Aufrufstellen:
/// Eine Regel „bitte an jedem Wartepunkt nachprüfen" vergisst der nächste hinzukommende Wartepunkt,
/// und genau diese Klasse hat hier dreimal in Folge zugeschlagen.
struct DownloadHealingEpoch: Sendable, Equatable {

    /// Wer diese Epoche ist. Bei jedem Netzwechsel entsteht eine neue — dieselbe Zeile, ein anderer
    /// Wert, und jede noch unterwegs befindliche Beobachtung ist damit erkennbar veraltet.
    let generation = DownloadHealingGeneration()

    /// Zeilen, deren **Rohversuch** in dieser Epoche nachweislich gelaufen und fruchtlos war
    /// (B-739). Eine vorgezogen geheilte Zeile, deren Rohversuch noch aussteht, landet ohne diesen
    /// Vermerk nicht im sichtbaren Warten.
    private var rawConsumed: Set<UUID> = []
    /// Zeilen, die ihren einen Heilversuch in dieser Epoche verbraucht haben — gleich, wie er
    /// ausging. **Genau einer je Zeile und Epoche**, sonst entstünde aus dem Heilweg eine Schleife
    /// mit Anbieteranfragen (B-664).
    private var healed: Set<UUID> = []

    /// Bietet dieses Netz laut Fähigkeitsprüfung überhaupt ein NAT64-Präfix? `nil` heißt: noch
    /// nicht ermittelt (B-719 PR 1, ①).
    ///
    /// **Eine Eigenschaft des Netzes, nicht der Quelle** — deshalb einmal je Epoche zwischengespei-
    /// chert statt je Quelle oder je Zeile. Ohne diesen Zwischenspeicher machte jede wartende Zeile
    /// ihre eigene Discovery-Anfrage; mit ihm kostet ein Netz ohne NAT64 die gesamte Epoche genau
    /// eine lokale DNS-Auflösung.
    private var nat64Capability: Bool?

    /// Quellen, denen die Synthese in dieser Epoche **nicht** hilft (B-719 PR 1, ②) — der Deckel
    /// gegen wiederholte Anbieterketten, wenn NAT64 zwar da ist, die Quelle selbst aber ihre eigenen
    /// Gründe hat: kein Literal-Ziel, verweigerte HTTPS-Umschreibung, kein Redirect. Höchstens eine
    /// Kette je Quelle und Epoche — dieselbe Zusage, die vor PR 1 der Sofort-Widerruf des Merkers
    /// trug (B-664, Drosselgefahr).
    private var sourcesWithoutSynthesisBenefit: Set<UUID> = []

    /// Zeilen, deren Heilversuch in dieser Epoche **geglückt** ist (B-719 PR 1).
    ///
    /// **Warum eine eigene Menge, getrennt von `healed`.** Vor PR 1 lief der Rohversuch immer
    /// zuerst; ein Heilversuch kam erst als zweiter Schritt hinzu, und bis dahin stand
    /// `rawConsumed` für diese Zeile längst fest. Seit PR 1 kann der allererste Start bereits
    /// heilen — dann läuft in dieser Epoche **nie** ein Rohversuch für diese Zeile, weil er nicht
    /// mehr gebraucht wird. `stillOwesAnAttempt` muss diesen Fall von einem tatsächlich noch
    /// ausstehenden Rohversuch unterscheiden können, sonst hält es einen für immer unbezahlt
    /// bleibenden Rohversuch für offen, obwohl die Zeile längst fertig geheilt — und im Fall eines
    /// lauten Scheiterns auf der Leitung zu Recht zurückgestellt — ist.
    private var healedSuccessfully: Set<UUID> = []

    /// Die Frist dieser Zeile ist abgelaufen und ihr Rohversuch ist **bewiesen** verbraucht.
    ///
    /// `false` heißt: Die Beobachtung stammt aus einer vergangenen Epoche und wurde verworfen. Für
    /// den Aufrufer ist das kein Fehler — die neue Epoche hat diesen Versuch nie bezahlt und
    /// behält ihr volles Budget.
    ///
    /// **Erst aufrufen, wenn der Fristablauf dauerhaft gespeichert und der Abbruch angefordert
    /// ist**: Ein Vermerk über ein Ereignis, das die Tür abgewiesen hat
    /// oder das die Bytes widerlegt haben, wäre eine Behauptung — und diese hier nähme der Zeile
    /// bei einem späteren Anlauf ihren Rohversuch.
    @discardableResult
    mutating func recordStalled(rowID: UUID, observedIn generation: DownloadHealingGeneration) -> Bool {
        guard generation == self.generation else { return false }
        rawConsumed.insert(rowID)
        return true
    }

    /// Hat diese Zeile ihren Rohversuch in dieser Epoche bereits verbraucht?
    func rawAttemptConsumed(rowID: UUID) -> Bool { rawConsumed.contains(rowID) }

    /// Steht dieser Zeile in dieser Epoche noch irgendein Versuch zu — roh oder geheilt?
    ///
    /// **Die Bedeutung von `cellularStalled`.** Die Marke heißt „dieser Zeile steht nichts mehr
    /// zu". Ein vorgezogener Heilweg verbraucht nur den Heilversuch; der Rohversuch bleibt
    /// geschuldet. Ohne diese Auskunft landete genau der Staffel-Fall aus B-739 im Warten.
    func stillOwesAnAttempt(rowID: UUID) -> Bool {
        guard healed.contains(rowID) else { return true }
        // **Der geglückte Heilversuch macht den Rohversuch endgültig gegenstandslos, nicht nur
        // vorläufig unbezahlt** (B-719 PR 1, Fehler an `theCellularMarksBelongToTheAttemptThat…`):
        // Lief die Heilung erfolgreich, gibt es in dieser Epoche keinen Rohversuch mehr, der noch
        // kommen könnte — `rawConsumed` bleibt für diese Zeile für den Rest der Epoche `false`,
        // ohne dass ihr etwas fehlte. Ohne diese Unterscheidung hielt `settleAndDropStallFromEndedEpoch`
        // eine verdiente Zurückstellung — der synthetisierte Versuch ist auf der Leitung
        // gescheitert, `stallsInsteadOfFailing` gilt unverändert — für eine veraltete Marke aus
        // einer fremden Epoche und hob sie sofort wieder auf.
        guard !healedSuccessfully.contains(rowID) else { return false }
        return !rawConsumed.contains(rowID)
    }

    /// Stünde dieser Zeile ein Heilversuch zu, **wenn** ihre Frist jetzt abliefe?
    ///
    /// Nicht-mutierend, weil die Antwort gebraucht wird, bevor feststeht, ob der Fristablauf
    /// überhaupt gespeichert werden kann: Sie entscheidet die Nutzdaten des Ereignisses. Der
    /// eigene Fristablauf schlägt den Hinweis, deshalb hängt sie allein am Deckel.
    /// Hat diese Zeile ihren Heilweg in dieser Epoche schon verbraucht — **gleichgültig, ob er
    /// etwas erbracht hat**? (B-719 PR 1)
    ///
    /// Gebraucht wird das an genau einer Stelle: Seit im teuren Netz zuerst geheilt wird, ist der
    /// **letzte** Versuch einer Zeile der direkte und nicht mehr der synthetisierte. Die Zusage
    /// „ein gescheiterter Heilweg endet im Warten statt im Fehler" (ADR 0004) hing bis dahin allein
    /// an der Adressform des gescheiterten Versuchs — und wäre durch die Umkehrung still
    /// weggefallen. Sie hängt jetzt daran, dass in dieser Epoche überhaupt geheilt wurde.
    func healingWasSpent(rowID: UUID) -> Bool { healed.contains(rowID) }

    func wouldHealAfterOwnDeadline(rowID: UUID) -> Bool {
        !healed.contains(rowID)
    }

    /// Bietet dieses Netz laut bisheriger Fähigkeitsprüfung ein NAT64-Präfix? `nil` heißt: noch
    /// nicht ermittelt — der Aufrufer muss dann selbst fragen (B-719 PR 1, ①).
    func cachedNAT64Capability() -> Bool? { nat64Capability }

    /// Vermerkt das Ergebnis der Fähigkeitsprüfung — **einmal je Epoche.**
    ///
    /// `false` heißt: Die Ermittlung gehört einer vergangenen Epoche und wird verworfen — dieselbe
    /// prüfende Tür wie überall in diesem Typ. Eine bereits vermerkte Antwort wird durch eine
    /// spätere nicht überschrieben: Zwei Zeilen können gleichzeitig ohne Antwort losgelaufen sein,
    /// und die erste zurückkehrende gewinnt.
    @discardableResult
    mutating func recordNAT64Capability(
        _ value: Bool, observedIn generation: DownloadHealingGeneration
    ) -> Bool {
        guard generation == self.generation else { return false }
        if nat64Capability == nil { nat64Capability = value }
        return true
    }

    /// Darf für diese Quelle in dieser Epoche noch eine Heilkette laufen (B-719 PR 1, ②)?
    ///
    /// Ohne Quellenkennung gibt es nichts zu deckeln — der Zeilen-Deckel (`healed`) trägt diesen
    /// Fall bereits für sich allein.
    func synthesisMayStillHelp(sourceID: UUID?) -> Bool {
        guard let sourceID else { return true }
        return !sourcesWithoutSynthesisBenefit.contains(sourceID)
    }

    /// Vermerkt, dass die Synthese dieser Quelle in dieser Epoche nicht geholfen hat — **nicht
    /// persistiert.** Das Urteil ist netzgebunden; die Epoche ist seine korrekte Lebensdauer, und
    /// `rotateHealingEpoch` verwirft es damit von selbst.
    @discardableResult
    mutating func recordSynthesisDoesNotHelp(
        sourceID: UUID?, observedIn generation: DownloadHealingGeneration
    ) -> Bool {
        guard generation == self.generation, let sourceID else { return false }
        sourcesWithoutSynthesisBenefit.insert(sourceID)
        return true
    }

    /// Der Heilversuch dieser Zeile ist verbraucht.
    ///
    /// `succeeded` beschreibt **die Synthese**, nicht den späteren Transfer: Ob der umgeschriebene
    /// Versuch am Ende Bytes bringt, entscheidet erneut die Erste-Byte-Frist.
    ///
    /// **Verbraucht ist er auch dann, wenn er nichts erbracht hat** — sonst liefe eine Zeile mit
    /// dauerhaft unbeantwortbarer Vorauflösung bei jedem Anlauf erneut hinein. Der Preis ist
    /// benannt: Ein einmalig gestörter Prehop kostet den Heilversuch dieser Epoche; die nächste
    /// Epoche gibt ihn zurück.
    /// **Der Ausgang zählt nur in seiner eigenen Epoche**: Zwischen der
    /// Frage nach dem Heilweg und seinem Ergebnis liegen die Vorauflösung und die Übersetzung, also
    /// bis zu einer Minute. Ein Netzwechsel hin und zurück in dieser Zeit hinterließe ohne diese
    /// Prüfung ein Urteil über ein Netz, das die neue Epoche nie gesehen hat — im schlimmsten Fall
    /// einen Hinweis, der andere Zeilen in einen Heilweg schickt, den dieses Netz nicht braucht.
    ///
    /// `false` heißt: verworfen, nichts vermerkt.
    @discardableResult
    mutating func recordHealed(
        rowID: UUID, succeeded: Bool, observedIn generation: DownloadHealingGeneration
    ) -> Bool {
        guard generation == self.generation else { return false }
        healed.insert(rowID)
        if succeeded {
            healedSuccessfully.insert(rowID)
        }
        return true
    }

    // MARK: - Der Beweis durch die Nachbarzeile (B-739)

    /// Quellen, die in dieser Epoche auf dem teuren Pfad **nachweislich Bytes geliefert** haben.
    ///
    /// **Warum je Quelle und nicht je Netz** (dieselbe Grenze wie bei `sourcesWithoutSynthesisBenefit`):
    /// Ein Anbieter kann im selben Mobilfunknetz erreichbar sein, während ein zweiter klemmt. Ein
    /// netzweiter Freibrief schickte wartende Zeilen fremder Quellen zurück in genau die stumme
    /// Minute, gegen die ihre Marke angetreten ist.
    private var sourcesProvenByBytes: Set<UUID> = []

    /// Zeilen, die ihren **einen** Wiedereinstieg aus einem solchen Beweis schon verbraucht haben.
    ///
    /// **Der Deckel ist die halbe Regel.** In einer Staffel belegt jede weitere Folge das Netz
    /// erneut; ohne ihn löste jeder dieser Beweise die Marke, und die wartende Zeile liefe in eine
    /// Endlosreihe stummer Minuten — dieselbe Karussell-Gefahr, gegen die `healed` gebaut ist
    /// (B-664).
    private var revivedByProof: Set<UUID> = []

    /// Vermerkt, dass diese Quelle in dieser Epoche über den teuren Pfad geliefert hat.
    ///
    /// **Der Beweis wird gespeichert und nicht nur sofort ausgewertet**, weil beide Reihenfolgen
    /// vorkommen: Die Nachbarzeile kann laden, bevor die wartende ihre Marke bekommt — dann greift
    /// die Nachbedingung beim Landen —, oder danach, dann greift die Freigabe am Beweis selbst.
    /// Ohne Gedächtnis fiele der erste Fall aus, und genau er ist der am Gerät beobachtete.
    ///
    /// `false` heißt: aus einer vergangenen Epoche, verworfen — dieselbe prüfende Tür wie überall
    /// in diesem Typ. Ein Beweis über ein verlassenes Netz sagt über das neue nichts.
    @discardableResult
    mutating func recordBytesProven(
        sourceID: UUID?, observedIn generation: DownloadHealingGeneration
    ) -> Bool {
        guard generation == self.generation, let sourceID else { return false }
        sourcesProvenByBytes.insert(sourceID)
        return true
    }

    /// Darf diese Zeile aufgrund eines Nachbar-Beweises noch einmal starten?
    ///
    /// Nicht-mutierend: Die Antwort wird an zwei Stellen gebraucht — beim Beweis selbst und in der
    /// Nachbedingung der Schreibtüren —, und beide entscheiden erst danach, ob sie wirklich
    /// schreiben. Verbraucht wird der Wiedereinstieg deshalb getrennt, wenn die Freigabe steht.
    func mayReviveByProof(rowID: UUID, sourceID: UUID?) -> Bool {
        guard let sourceID, sourcesProvenByBytes.contains(sourceID) else { return false }
        return !revivedByProof.contains(rowID)
    }

    /// Verbraucht den einen Wiedereinstieg dieser Zeile.
    ///
    /// **Bewusst ohne Rückgabe des Budgets an `healed` oder `rawConsumed`:** Der Wiedereinstieg
    /// gibt der Zeile ihren nächsten **rohen** Start zurück, nicht eine zweite Anbieterkette. Der
    /// Heilweg bleibt verbraucht, `healedURL` schickt die Zeile also direkt los — ein Beweis der
    /// Nachbarzeile kostet damit null zusätzliche Anfragen beim Anbieter (B-664).
    ///
    /// `false` heißt: vergangene Epoche oder schon verbraucht; der Aufrufer schreibt dann nichts.
    @discardableResult
    mutating func consumeRevival(
        rowID: UUID, observedIn generation: DownloadHealingGeneration
    ) -> Bool {
        guard generation == self.generation, !revivedByProof.contains(rowID) else { return false }
        revivedByProof.insert(rowID)
        return true
    }

    /// Wie viele Zeilen dieser Zustand führt — für die Diagnose und als Beleg, dass er nicht
    /// wächst: höchstens eine Zeile je angelegtem Download, und jeder Netzwechsel verwirft ihn.
    var trackedRows: Int { healed.count }
}
