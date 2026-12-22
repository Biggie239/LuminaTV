import Foundation
import Synchronization

/// Beweis, dass ein automatischer Start gegen die Naht aus §1.5 geprüft wurde — der App-Code sieht
/// nie die `ImportActivityRegistry` selbst, nur dieses Wertobjekt (B-773/B-774, Plan §3.2/§1.5).
public struct AutoRefreshTicket: Sendable {
    let sourceID: UUID
    let scanToken: ImportActivityScanToken
    /// Die laufende Nummer der Bewertung dieser Quelle in ihrem Zusammenhang (B-985): Nur die jüngste darf noch wirken.
    let evaluation: UInt64
    let context: UUID?
    /// Wie oft die Frage für diese Quelle beim Beginn der Bewertung schon gezeigt worden war (B-985).
    let offersAtBegin: UInt64

    // Kein eigener Init: Der synthetisierte memberwise Init ist bereits `internal` (die geringste
    // Sichtbarkeit seiner Felder), also genau die Grenze, die den App-Code draußen hält
    // (`AutoRefreshArbiter.beginEvaluation(sourceID:)` ist der einzige Weg zu einem Ticket).
}

/// Entscheidet, ob JETZT ein automatischer Import starten darf — und merkt sich das für eine
/// Wiederbewaffnungsfrist (B-773/B-774, Plan §3.2).
///
/// **Warum das ein eigener Begriff ist und nicht nur `ImportActivityRegistry`.** Unsere „Mutation"
/// ist der Start eines Imports auf Grundlage eines gelesenen Zeitstempels. Zwischen dem Lesen
/// (asynchron, im Repository-Aktor) und dem tatsächlichen Start (MainActor) kann ein manueller
/// Import beginnen oder ganz durchlaufen — dann ist die Entscheidung wertlos. Ein Ticket vor dem
/// Lesen und `mayCommit` unmittelbar vor dem Start schließt genau dieses Fenster (Plan §1.5), ohne
/// einen zweiten Begriff von „läuft gerade ein Import?" einzuführen.
///
/// **Warum zusätzlich eine Frist.** `mayCommit` allein verhindert nur das Überschneiden mit einem
/// ECHTEN Import. Ein Fehlschlag oder ein Abbruch durch den Nutzer bräuchte sonst gar keinen neuen
/// Import, um denselben automatischen Anlauf bei jedem Vordergrundwechsel zu wiederholen. Die Frist
/// lebt bewusst im Prozess, nicht persistiert — dieselbe Begründung wie bei
/// `ImportActivityRegistry`: Ein persistiertes „gerade versucht" überlebte einen Absturz als
/// Dauersperre.
public final class AutoRefreshArbiter: Sendable {
    public static let shared = AutoRefreshArbiter()

    /// Vorgabe laut Plan §3.2: eine Stunde.
    private static let defaultRearmInterval: TimeInterval = 3_600

    private let registry: ImportActivityRegistry
    private let rearmInterval: TimeInterval
    private let lastAttempts = Mutex<[UUID: Date]>([:])
    /// Je Quelle und Zusammenhang die Nummer der jüngsten begonnenen Bewertung (B-985). Beide Auslöser eines Fensters (Vordergrund
    /// und Nachholen nach Playerschluss) teilen den Zusammenhang des Fensters; eine ältere Bewertung, die erst nach einer jüngeren
    /// zurückkehrt, wirkt nicht mehr. Andere Fenster und der Wechsel-Auslöser haben eigene Zusammenhänge und verdrängen sich nicht.
    private let evaluations = Mutex<[EvaluationKey: UInt64]>([:])

    /// Je Quelle, wie oft die Frage gezeigt wurde (B-985), über alle Zusammenhänge.
    private let offers = Mutex<[UUID: UInt64]>([:])

    private struct EvaluationKey: Hashable {
        let sourceID: UUID
        let context: UUID?
    }

    /// Injizierbare Registry und Frist, damit Tests ohne den prozessweiten Singleton und ohne
    /// echtes Warten auf die Frist auskommen (Muster `ImportActivityGateTests.swift:49`, dessen
    /// Registry-Konstruktor bereits testbar ist).
    init(registry: ImportActivityRegistry = .shared, rearmInterval: TimeInterval = defaultRearmInterval) {
        self.registry = registry
        self.rearmInterval = rearmInterval
    }

    /// Vor dem Lesen des Zeitstempels zu ziehen — der Token hält den Import-Zustand der Quelle zu
    /// diesem Zeitpunkt fest.
    /// `context` (B-985): der Zusammenhang der Bewertung, etwa das Fenster; `nil` ist ein eigener Zusammenhang.
    public func beginEvaluation(sourceID: UUID, context: UUID? = nil) -> AutoRefreshTicket {
        let key = EvaluationKey(sourceID: sourceID, context: context)
        let evaluation = evaluations.withLock { numbers in
            let next = (numbers[key] ?? 0) &+ 1
            numbers[key] = next
            return next
        }
        return AutoRefreshTicket(
            sourceID: sourceID, scanToken: registry.beginScan(sourceID: sourceID), evaluation: evaluation, context: context,
            offersAtBegin: offers.withLock { $0[sourceID] ?? 0 }
        )
    }

    /// Wurde die Frage für die Quelle des Tickets gezeigt, seit seine Bewertung begann (B-985)? Dann hat eine andere Bewertung sie
    /// schon gestellt, und der Nutzer hat womöglich schon geantwortet; diese zeigt sie nicht noch einmal.
    public func hasOfferSince(_ ticket: AutoRefreshTicket) -> Bool {
        offers.withLock { ($0[ticket.sourceID] ?? 0) > ticket.offersAtBegin }
    }

    /// Meldet, dass die Frage für diese Quelle jetzt gezeigt wird (B-985).
    public func noteOfferPresented(sourceID: UUID) {
        offers.withLock { $0[sourceID, default: 0] &+= 1 }
    }

    /// Ist das Ticket die jüngste Bewertung seiner Quelle in seinem Zusammenhang (B-985)? Eine überholte Entscheidung zeigt keine Frage und verbraucht
    /// keine Frist, auch wenn ihr Ergebnis anders ausfiel als das der jüngeren.
    public func isLatest(_ ticket: AutoRefreshTicket) -> Bool {
        evaluations.withLock { $0[EvaluationKey(sourceID: ticket.sourceID, context: ticket.context)] == ticket.evaluation }
    }

    /// Darf jetzt gestartet werden? Nur wenn seit dem Ticket kein Import dieser Quelle begann oder
    /// endete (`mayCommit`) UND der letzte automatische Anlauf dieser Quelle länger als die
    /// Wiederbewaffnungsfrist zurückliegt. Ein gewonnener `claim` trägt den Anlauf sofort ein — ob
    /// der nachfolgende Import glückt, scheitert oder abgebrochen wird, ist für die Frist gleich.
    ///
    /// **Was hier atomar ist und was nicht.** Zwei gleichzeitige `claim`-Aufrufe (zwei iPad-Fenster)
    /// entscheidet der Frist-Lock: Genau einer trägt den Anlauf ein, der andere sieht ihn und
    /// verliert. Nicht unter einem gemeinsamen Lock liegen dagegen `mayCommit` und das Eintragen —
    /// ein manueller Import, der GENAU dazwischen beginnt, kommt durch. Die Richtung „zwei Starts"
    /// schließt seit Plan 2026-09-03 („Import-Reservierung") die Reservierung in
    /// `ImportFlowController.start` — dort, an der einen Stelle, die tatsächlich einen `SourceImporter`
    /// erzeugt. `claim` ist kein Startschutz und will keiner sein: Es beantwortet nur, ob eine VOR
    /// dem Lesen des Zeitstempels getroffene Entscheidung noch gilt, nicht ob JETZT gestartet werden
    /// darf. Die gefährliche Richtung — auf einem veralteten Zeitstempel starten, obwohl inzwischen
    /// ein Import lief — schließt weiterhin der Token.
    @discardableResult
    public func claim(_ ticket: AutoRefreshTicket, now: Date) -> Bool {
        guard isLatest(ticket), registry.mayCommit(ticket.scanToken) else { return false }
        return lastAttempts.withLock { attempts in
            if let last = attempts[ticket.sourceID], now.timeIntervalSince(last) < rearmInterval {
                return false
            }
            attempts[ticket.sourceID] = now
            return true
        }
    }
}
