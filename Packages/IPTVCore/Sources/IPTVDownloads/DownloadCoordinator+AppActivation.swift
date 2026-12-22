import Foundation
import IPTVModels

enum DownloadActivationRestartState: Sendable, Equatable {
    case notNeeded
    case needed
    case requesting
    case withdrawalNeeded
    case withdrawing
}

typealias DownloadActivationAttemptLookup =
    @Sendable (UUID) async throws -> DownloadAttemptMatch?
typealias DownloadActivationRestartRequest =
    @Sendable (_ attemptID: UUID, _ rowID: UUID) async throws -> DownloadApplyResult
typealias DownloadActivationWithdrawalRequest =
    @Sendable (_ attemptID: UUID, _ rowID: UUID) async throws -> DownloadApplyResult

/// **Die Lage der App, wie die App-Grenze sie gerade kennt** — samt der Nummer, unter der sie
/// gilt (B-684).
///
/// **Warum es diese Abfrage gibt und der gespiegelte Pegel dafür nicht reicht**:
/// Der Pegel im Koordinator wird zugestellt, und eine Zustellung kann eine
/// Fortsetzung der Start-Pipeline überholen. Für den **Auslöser** ist das harmlos — die
/// verspätete Meldung bringt ihren Anstoss mit. Für die **Einordnung eines neu entstehenden
/// Auftrags** ist es das nicht: Sie ist eine Frage an die Gegenwart, und eine veraltete Antwort
/// hat kein zweites Fenster. Deshalb wird an genau dieser Stelle an der Quelle gefragt.
///
/// Die Nummer stammt aus derselben Zählung wie die Zustellung; sie ist kein zweiter Zähler. Sie
/// beantwortet nur eine Frage: Hat sich die **gemappte** Vorder-/Hintergrundlage zwischen zwei
/// Ablesungen bewegt? Dieselbe Lage noch einmal gemeldet zählt nicht.
public struct DownloadAppPhase: Sendable, Equatable {
    public let isActive: Bool
    public let revision: UInt64

    public init(isActive: Bool, revision: UInt64) {
        self.isActive = isActive
        self.revision = revision
    }
}

/// **Synchron** (B-920): Die Stillstands-Abbrüche lesen die Quelle direkt in der
/// Abbrucherlaubnis, also im selben gesperrten Block wie den Abbruch. Produktiv liest die Abfrage
/// den sperrgeschützten Zustand des Dienstes, den der Szenenwechsel synchron setzt.
public typealias DownloadAppPhaseQuery = @Sendable () -> DownloadAppPhase

/// Der eine laufende Versuch: seine Kennung, seine echte Sitzung und sein Aktivierungs-Neustart.
/// Alle drei beschreiben denselben Systemauftrag und ändern sich ausschließlich gemeinsam mit ihm.
struct ActiveAttempt {
    let id: UUID
    /// Prozesslokale Laufkennung dieses Systemauftrags (B-968): unterscheidet einen mit derselben
    /// `id` fortgesetzten Auftrag von seinem Vorgänger, damit eine verspätete Transportantwort den
    /// neuen Lauf nicht als abgebrochen markiert.
    let runID: UUID
    let pool: DownloadSessionPool
    var activationRestart: DownloadActivationRestartState
    /// **Der Grenzstand der Quelle, als dieser Auftrag entstand** (B-719).
    ///
    /// Er beantwortet beim Scheitern genau eine Frage: Hat die Quelle **seit dem Beginn dieses
    /// Versuchs** mindestens eine Klassengrenze aufgezeichnet? Ein Zeitfenster wäre geraten, und
    /// die frühere Geburts-Epoche war koordinatorbezogen statt versuchsbezogen — sie konnte einen
    /// Wechsel, der VOR dem Start aufgezeichnet und erst DANACH verarbeitet wurde, nicht von einem
    /// echten unterscheiden. Der Stand kann das, weil er monoton und beim Start ablesbar ist.
    ///
    /// **Er wird bewusst NICHT bei Fortschritt nachgezogen**: Wann
    /// Bytes wirklich empfangen wurden, ist nicht beobachtbar — eine vor dem Wechsel gepufferte
    /// Meldung kann danach verarbeitet werden und hätte den Wechsel fälschlich für überlebt
    /// erklärt. Der Preis steht in ADR 0004: höchstens ein automatischer Zweitversuch nach einem
    /// überlebten Klassenwechsel.
    ///
    /// **Genau eine Stelle stempelt ihn nach**: die allererste Pfadmeldung eines Prozesslaufs. Ein
    /// beim Startabgleich adoptierter Auftrag hat bis dahin keine bekannte Netzlage; die Meldung
    /// „nichts → WLAN" ist seine Basislinie und kein Wechsel unter ihm.
    var bornAtBoundaries: UInt64

    init(
        id: UUID, pool: DownloadSessionPool, begunWhileInactive: Bool,
        bornAtBoundaries: UInt64, runID: UUID = UUID()
    ) {
        self.id = id
        self.runID = runID
        self.pool = pool
        self.bornAtBoundaries = bornAtBoundaries
        activationRestart = begunWhileInactive ? .needed : .notNeeded
    }
}

/// **Nachschub, der im Hintergrund liegen geblieben ist** (B-684).
///
/// **Der Ausgangspunkt ist eine Apple-Regel, keine Vermutung:** Ein Auftrag, der startet, während
/// die App **im Hintergrund** ist, gilt dem System immer als aufschiebbar — unsere Angabe
/// `isDiscretionary = false` wirkt nur für Aufträge, die die App im Vordergrund startet. Über
/// Mobilfunk bedeutet „aufschiebbar" praktisch: Es geht nicht weiter. Der Alltagsfall dazu ist
/// gemeldet — Staffel eingereiht, Gerät gesperrt, am nächsten Morgen steht alles nach der ersten
/// Folge.
///
/// **Vordergrund heisst nicht „im Fokus"**: Eine App mit offenem
/// Kontrollzentrum ist weiterhin im Vordergrund. `isAppActive` unten bedeutet deshalb genau
/// „nicht im Hintergrund"; wo die Grenze gezogen wird, steht an der Aufrufstelle in
/// `IPTVPlayeriOSApp`.
///
/// **Die Antwort ist ein Neustart, kein neuer Mechanismus.** Beim Aktivwerden wird der betroffene
/// Versuch angehalten und über die vorhandene Verdrängungstür ins Warten zurückgeführt; der
/// Nachlauf startet ihn dann bei laufender App neu, und dann ist er nicht mehr aufschiebbar. Es
/// entsteht kein Ereignis, kein Zustand und keine Zeile.
///
/// **Warum das eine Zusicherung ist und kein Ereignis**: Die erste
/// Fassung merkte sich die betroffenen Versuche in einer Liste und verbrauchte sie beim
/// Aktivwerden. Aus „Merkerliste plus Lage" wurden damit zwei Strukturen über dieselbe Sache, die
/// drei Stellen unabhängig voneinander beschrieben — und jede der drei Fundmeldungen war genau
/// eine falsche Reihenfolge zwischen ihnen: die Meldung vor dem Startabgleich, die Meldung
/// während der Auftragserzeugung, zwei Meldungen in vertauschter Zustellung. Jetzt gilt
/// stattdessen eine einzige Zusicherung am laufenden Versuch:
///
/// > **Ein im Hintergrund entstandener Systemauftrag behält seine Neustart- oder Rücknahme-
/// > Absicht, bis der jeweilige dauerhafte Übergang angenommen oder nachweislich gegenstandslos
/// > ist.**
///
/// Die Lage steht als Feld am laufenden Versuch selbst, `isAppActive` ist der eine Pegel, und
/// `restartActiveAttemptIfBegunInactive()` stellt den Satz her. Aufgerufen wird sie an den
/// Mutationsstellen ihrer beiden Eingaben — beim Pegelwechsel, nach dem Startvermerk und nach dem
/// Startabgleich. Damit spielt es keine Rolle mehr, in welcher Reihenfolge die drei eintreffen.
///
/// **Was dabei ausdrücklich nicht passieren darf**, und wodurch es verhindert wird:
///
/// - *Ein laufender Transfer wird neu gestartet.* `cancelIfWithoutBytes` liest den Byte-Stand und
///   bricht im selben Block auf der Delegate-Reihe ab — hat der Auftrag Bytes, wird er nicht
///   angefasst, und die Absicht wird zurückgenommen. „Liegen geblieben" heisst hier belegbar
///   *null empfangene Bytes*, nicht „läuft langsam".
/// - *Eine Zeile doppelt sich.* Es wird nie eingereiht; dieselbe Zeile kehrt über ihren
///   vorhandenen Übergang nach `queued` zurück.
/// - *Bei jedem Vordergrundwechsel wird alles neu angestossen.* Betroffen ist ausschliesslich ein
///   Versuch, dessen Auftrag nachweislich im Hintergrund entstanden ist. Ein im Vordergrund
///   begonnener trägt die Marke nie, und ein nachweislich laufender verliert sie mit der
///   Rücknahme der Zurückstellung — ein „alles mit null Bytes abschiessen" hätte bei schnellem
///   App-Wechseln einen gerade erst gestarteten, gesunden Transfer immer wieder neu begonnen.
///
/// **Eine Grenze, die bleibt:** Ein aufschiebbarer Auftrag, der bereits Bytes bekam und dann vom
/// System pausiert wurde, wird hier nicht angestossen — ein Neustart vernichtete Fortschritt, und
/// ein Fortsetzen aus Systemdaten ist nach ADR 0002
/// ausgeschlossen. Für ihn bleibt die 24-Stunden-Frist der Auffangweg.
extension DownloadCoordinator {

    /// Direkter Einstieg für Paket-Aufrufer und Tests. Produktiv liefert die App-Grenze ihre
    /// eigene, prozessweite Ordnungsnummer über die Überladung darunter.
    public func setAppActive(_ active: Bool) async {
        let revision = appActivityRevision &+ 1
        await setAppActive(active, revision: revision)
    }

    /// Meldet die Lage der App mit ihrer prozessweiten Reihenfolge.
    ///
    /// Die Prüfung liegt im Actor, also atomar mit dem Setzen: Treffen zwei lose Zustell-Tasks
    /// vertauscht ein, kann die ältere Meldung die jüngste Wahrheit nicht zurückdrehen.
    public func setAppActive(_ active: Bool, revision: UInt64) async {
        guard revision > appActivityRevision else { return }
        appActivityRevision = revision
        isAppActive = active
        // B-920: Eine geänderte App-Lage entzieht laufenden Stillstands-Abbrüchen die Erlaubnis.
        // Ihr Fenster war dann nicht durchgehend im Vordergrund; der Transport lässt den Auftrag
        // unangetastet, und der Aufrufer schärft seine Frist neu.
        contentionCancelPermit?.permit.invalidate()
        progressStallCancelPermit?.permit.invalidate()
        await restartActiveAttemptIfBegunInactive()
    }

    /// **Stellt die Zusicherung her.** Nach der Rückkehr ist die Neustart-Absicht entweder
    /// dauerhaft verarbeitet, gegenstandslos oder für einen gedeckelten Wiederanlauf erhalten.
    ///
    /// Nichts zu tun ist der Normalfall — die Funktion ist bewusst so billig, dass sie an jeder
    /// Mutationsstelle stehen kann. Sie ist wiederholbar: Ein zweiter Aufruf findet die Marke
    /// entweder gelöscht oder den Versuch verschwunden vor.
    func restartActiveAttemptIfBegunInactive() async {
        guard let laufend = activeAttempt else { return }
        let outcome: RestartDeferredAttemptOutcome
        switch laufend.activationRestart {
        case .needed where isAppActive:
            // Der Zwischenzustand behält die Herkunft, sperrt aber einen zweiten, reentrant
            // eintreffenden Durchlauf. Erst ein dauerhafter Übergang darf sie verbrauchen.
            activeAttempt?.activationRestart = .requesting
            outcome = await restartDeferredAttempt(laufend)
        case .withdrawalNeeded:
            // Eine schon gespeicherte Verdrängung muss unabhängig von der App-Lage zurückgenommen
            // werden: Die Zeile steht sonst auf `preempting`, obwohl ihr Auftrag Bytes überträgt.
            activeAttempt?.activationRestart = .withdrawing
            outcome = await retryDeferredWithdrawal(laufend)
        case .notNeeded, .needed, .requesting, .withdrawing:
            return
        }
        guard activeAttempt?.id == laufend.id else { return }
        switch outcome {
        case .recorded, .irrelevant:
            activeAttempt?.activationRestart = .notNeeded
        case .retryRestart:
            activeAttempt?.activationRestart = .needed
            armQueueRetry()
        case .retryWithdrawal:
            activeAttempt?.activationRestart = .withdrawalNeeded
            armQueueRetry()
        }
    }

    /// **Darf eine Stillstandsfrist, die unter `appRevision` geschärft wurde, jetzt urteilen?**
    /// (B-920). Nur wenn die App aktiv ist und sich ihre Lage seit dem Schärfen nicht geändert
    /// hat — die Frist hat dann ein volles Fenster im Vordergrund gesehen.
    ///
    /// **Warum:** Am Gerät (WLAN, App im Hintergrund, später geöffnet) stand ein gesunder Download
    /// auf „Zugang wird gerade anderswo genutzt". Im Hintergrund schläft die Frist mit dem Prozess
    /// und läuft beim Öffnen sofort ab; der Byte-Stand des Hintergrundauftrags ist dann
    /// vermutlich noch nicht nachgeführt, und „keine neuen Bytes" ist kein Befund.
    ///
    /// **Gefragt wird die Quelle, nicht der zugestellte Pegel:** Die Zustellung läuft über einen
    /// losen Task und kann beim Fortsetzen hinter dem Frist-Callback liegen; die Quelle setzt der
    /// Dienst synchron beim Szenenwechsel. Geschärft wird mit dem zugestellten Pegel, der
    /// höchstens hinterherhinkt — dann fällt ein Fenster mehr an, nie ein Urteil zu viel.
    func stallWindowCounts(appRevision: UInt64?) async -> Bool {
        let phase = await currentAppPhase()
        return phase.isActive && phase.revision == appRevision
    }

    /// Die Abbrucherlaubnis eines Stillstands-Abbruchs: Sie gilt nur, solange die **Quelle** noch
    /// dieselbe aktive Lage meldet. Gefragt wird im Schloss der Erlaubnis, also im
    /// selben Block wie der Byte-Stand und der Abbruch — eine Zustellung, die hinter dem
    /// Transport-Hop liegt, kann den Abbruch damit nicht mehr verpassen.
    func stallCancellationPermit(appRevision: UInt64?) -> DownloadCancellationPermit {
        guard let query = appPhaseQuery else { return DownloadCancellationPermit() }
        return DownloadCancellationPermit {
            let phase = query()
            return phase.isActive && phase.revision == appRevision
        }
    }

    /// Dieselbe Frage **synchron an der Mutation**, mit dem zugestellten Pegel: Nach dem
    /// Schreibvorgang darf kein Wartepunkt mehr zwischen Prüfung und Abbruch liegen.
    func stallJudgementAllowed(appRevision: UInt64?) -> Bool {
        isAppActive && appActivityRevision == appRevision
    }

    /// Die Lage der App, so aktuell wie sie zu haben ist.
    ///
    /// Ohne verdrahtete Quelle — das gibt es nur im Test — bleibt der zugestellte Pegel die
    /// einzige Auskunft; produktiv ist die Naht am öffentlichen Aufbau Pflicht.
    func currentAppPhase() async -> DownloadAppPhase {
        if let appPhaseQuery { return appPhaseQuery() }
        return DownloadAppPhase(isActive: isAppActive, revision: appActivityRevision)
    }

    /// Bekräftigt den laufenden Versuch, ohne die Lage seiner Entstehung zu verlieren.
    ///
    /// Sie ist eine Eigenschaft des Systemauftrags und überlebt jede Bekräftigung derselben
    /// Kennung; nur ein *anderer* Versuch beginnt ohne sie.
    func reaffirmActiveAttempt(id: UUID, pool: DownloadSessionPool) {
        let restart = activeAttempt?.id == id
            ? activeAttempt?.activationRestart ?? .notNeeded
            : .notNeeded
        // **Auch der Geburts-Grenzstand überlebt die Bekräftigung** (B-719): Er ist wie die
        // Hintergrund-Lage eine Eigenschaft des Systemauftrags, nicht dieses Vermerks. Würde er
        // hier auf den aktuellen Stand gesetzt, sähe ein Auftrag, der einen Netzwechsel erlebt hat,
        // hinterher aus, als wäre er im neuen Netz geboren — und sein Requeue fiele aus.
        let born = activeAttempt?.id == id
            ? activeAttempt?.bornAtBoundaries ?? sourceBoundaries()
            : sourceBoundaries()
        let runID = activeAttempt?.id == id ? activeAttempt?.runID ?? UUID() : UUID()
        activeAttempt = ActiveAttempt(
            id: id, pool: pool, begunWhileInactive: false, bornAtBoundaries: born, runID: runID
        )
        activeAttempt?.activationRestart = restart
        // Derselbe Versuch behält seine gemeldete Startzeit (B-860); ein anderer bekommt eine neue.
        publishOwnTransferClaim()
    }

    /// Holt genau einen liegen gebliebenen Versuch nach.
    ///
    /// **Die Reihenfolge ist dieselbe wie bei jeder Verdrängung:** erst die Absicht dauerhaft
    /// speichern, dann abbrechen. Wird der Übergang abgewiesen, wird nichts abgebrochen — der
    /// Auftrag gehört dann längst nicht mehr zu dieser Zeile.
    private enum RestartDeferredAttemptOutcome {
        case recorded
        case retryRestart
        case retryWithdrawal
        case irrelevant
    }

    private func restartDeferredAttempt(
        _ attempt: ActiveAttempt
    ) async -> RestartDeferredAttemptOutcome {
        let match: DownloadAttemptMatch?
        do {
            match = try await activationAttemptLookup(attempt.id)
        } catch {
            return .retryRestart
        }
        guard let match else { return .irrelevant }
        if match.role == .retained {
            guard match.resumeStatus == .preparing || match.resumeStatus == .downloading,
                  !match.awaitsTerminalEvent else { return .irrelevant }
        }
        let row = match.snapshot
        // **Die letzte Lagelesung vor dem ersten dauerhaften Schritt**. Der
        // Nachschlag darüber gibt den Aktor frei; wandert die App in dieser Lücke zurück in den
        // Hintergrund, wäre der ganze Neustart gegenstandslos — sein Ersatz entstünde wieder im
        // Hintergrund und wäre wieder aufschiebbar. Hier ist der Abstieg noch sauber: Es ist nichts
        // gespeichert und nichts abgebrochen. Die Absicht geht deshalb **unverbraucht** zurück und
        // wartet auf das nächste Aktivwerden — verloren geht sie nie.
        guard isAppActive else { return .retryRestart }
        guard let result = await retryingRegistryWrite({
            try await self.activationRestartRequest(attempt.id, row.id)
        }) else { return .retryRestart }
        await settleAndDropStallFromEndedEpoch(result, to: row.id)
        guard result.accepted else { return .irrelevant }

        // **Ab hier wird die Lage bewusst NICHT mehr geprüft**, und der naheliegende Vorschlag,
        // stattdessen zurückzunehmen, ist geprüft und verworfen:
        //
        // - Die Rücknahme löscht die Marke, weil sie einen Auftrag beschreibt, der nachweislich
        //   Bytes überträgt. Hier gäbe es diesen Beleg nicht — der aufschiebbare Auftrag verlöre
        //   seine Marke, würde nie wieder nachgeholt und hinge bis zur 24-Stunden-Frist. Das ist
        //   genau der Fehler, gegen den B-684 gebaut ist.
        // - Ein blosser Abbruch des Durchlaufs wäre ebenso falsch: `preemptionRequested` wird aus
        //   `preempting` abgewiesen, der Wiederholungsversuch prallte ab, und die Zeile bliebe
        //   stehen.
        //
        // Das verbleibende Fenster — der Wechsel fällt in den Schreibvorgang — heilt sich selbst:
        // Der Ersatzauftrag liest seine Lage vor der Erzeugung erneut und trägt die Marke dann
        // wieder, sodass ihn das nächste Aktivwerden nachholt. Ein Test hält genau das fest.
        switch await transport.cancelIfWithoutBytes(attemptID: attempt.id) {
        case .cancelled:
            recordCancellationSpoken(attemptID: attempt.id, runID: attempt.runID)
            // Angefordert, nicht vollzogen: Ob die Zeile wirklich ins Warten zurückkehrt, sagt
            // erst das terminale Ereignis — und dessen Nachlauf startet sie neu.
            return .recorded
        case .bytesArrived, .noLongerWanted:
            // Der Auftrag läuft doch. Die Zurückstellung ist damit widerlegt und wird über
            // denselben Weg zurückgenommen wie eine gegenstandslos gewordene Verdrängung.
            return await recordActivationWithdrawal(row, attempt: attempt)
        case .noTask:
            recordCancellationSpoken(attemptID: attempt.id, runID: attempt.runID)
            // Kein Auftrag mehr — er ist fertig geworden oder gescheitert. Sein terminales
            // Ereignis ist unterwegs und führt die Zeile aus `preempting` heraus.
            return .recorded
        }
    }

    /// Wiederholt ausschließlich die fehlgeschlagene Rücknahme — die Verdrängungsabsicht ist
    /// bereits dauerhaft gespeichert und darf nicht noch einmal angefordert werden.
    private func retryDeferredWithdrawal(
        _ attempt: ActiveAttempt
    ) async -> RestartDeferredAttemptOutcome {
        let match: DownloadAttemptMatch?
        do {
            match = try await activationAttemptLookup(attempt.id)
        } catch {
            return .retryWithdrawal
        }
        guard let match else { return .irrelevant }
        let row = match.snapshot
        guard row.status == .preempting else { return .irrelevant }
        return await recordActivationWithdrawal(row, attempt: attempt)
    }

    /// Schreibt die Rücknahme über eine eigene, wiederholbare Naht. Anders als ein verlorenes
    /// Terminalereignis ist dieser Fehlschlag nicht endgültig: Die erhaltene Absicht und der
    /// Queue-Wecker besitzen einen konkreten nächsten Versuch.
    private func recordActivationWithdrawal(
        _ row: DownloadSnapshot, attempt: ActiveAttempt
    ) async -> RestartDeferredAttemptOutcome {
        guard let result = await retryingRegistryWrite({
            try await self.activationWithdrawalRequest(attempt.id, row.id)
        }) else { return .retryWithdrawal }
        await settleAndDropStallFromEndedEpoch(result, to: row.id)
        guard result.accepted else { return .irrelevant }
        // Der Schreibvorgang gibt den Actor frei. Ein inzwischen beendeter oder ersetzter Versuch
        // darf durch die Nachbedingung dieses alten Übergangs nicht wieder als aktiv erscheinen.
        guard activeAttempt?.id == attempt.id else { return .irrelevant }
        recordPreemptionWithdrawal(
            attemptID: attempt.id, pool: attempt.pool, consumeActivationRestart: true
        )
        return .recorded
    }
}
