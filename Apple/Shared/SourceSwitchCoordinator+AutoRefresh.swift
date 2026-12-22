import Foundation
import SwiftData
import IPTVModels
import IPTVSync

private let autoRefreshLogger = Log.autoRefresh

/// Woher der automatische Start ausgelöst wurde — reine Diagnose-Beschriftung für den Lesefehler-
/// Pfad unten. Beide Auslöser rufen denselben Entscheider (Plan §3.3): Kaltstart und Rückkehr in
/// den Vordergrund über `AppRootView`, ein abgeschlossener Wechsel über
/// `SourceSwitchCoordinator+Stages.swift`.
enum AutoRefreshCallSite: String {
    case sourceSwitch = "Wechsel"
    case appForeground = "Start/Vordergrund"
}

/// Der EINE Entscheider für beide Auslöser (B-773/B-774, Plan §3.3) — eigene Datei, damit
/// `SourceSwitchCoordinator.swift` unter der SwiftLint-Zeilengrenze bleibt.
extension SourceSwitchCoordinator {
    /// Zieht ein Ticket, liest Kanalzahl und Zeitstempel aus dem gerätelokalen Katalog-Cache und
    /// ruft `AutoRefreshPolicy.planIgnoringNetwork` (Plan §1.5/§3.2). Die Netzlage wird **nur**
    /// befragt, wenn die netzfreie Vorstufe `.pendingNetwork` liefert — sonst bliebe der
    /// `NetworkClassMonitor` unangetastet.
    ///
    /// **Reihenfolge als Regressionsfix (PR #458).** Vorher wurde die Netzlage VOR der
    /// Kanalzahl abgefragt — der Monitor wartet beim ersten Aufruf gedeckelt bis zu zwei Sekunden
    /// auf seinen ersten Pfadwert (`NetworkClassMonitor.currentState()`). Das traf auch die
    /// B-720-Rückfrage „Jetzt aktualisieren?" für eine leere Quelle, obwohl die dafür gar keine
    /// Netzklasse braucht (`AutoRefreshPreliminaryPlan`-Doku). Jetzt: erst die netzfreie Vorstufe,
    /// dann höchstens einmal der Monitor, genau für den einen Fall, der wirklich auf das Netz
    /// wartet.
    ///
    /// **Bewusst OHNE Mutation.** Die Aufrufer wenden das Ergebnis über
    /// `applyAutomaticRefreshEvaluation(_:source:)` an — genau die Stelle, an der der Wechsel-
    /// Auslöser seinen bestehenden `operationID`-Gültigkeits-Check hat (`SourceSwitchCoordinator
    /// +Stages.swift`, unverändert seit dem B-720-Angebot): Zwischen den Lesevorgängen hier (alle
    /// asynchron) und dem Anwenden kann ein neuerer Wechsel begonnen haben. Würde diese Funktion
    /// selbst mutieren, ginge dieser bestehende Schutz beim Umbau verloren.
    ///
    /// `source`/`container` sind optional, damit der Wechsel-Auslöser sie unverändert aus
    /// `finishSwitch(targetID:)`/`self.modelContainer` durchreichen kann, ohne dafür einen
    /// zusätzlichen Guard zu brauchen (Muster des vormaligen `emptyRefreshOfferIfNeeded`, das
    /// denselben `SourceSnapshot?` genauso entgegennahm) — der bestehende `operationID`-Check am
    /// Aufrufer bleibt dadurch die einzige Stelle, die `candidate` entpackt.
    ///
    /// `nil`, wenn `source`/`container` fehlen, ein Player präsent ist (B-777, eigener Log-Zweig
    /// unten — unterscheidbar vom Lesefehler) oder Kanalzahl/Zeitstempel nicht gelesen werden
    /// konnten — die sichere Richtung ist dieselbe wie beim vormaligen `emptyRefreshOfferIfNeeded`:
    /// ohne verlässliche Zahlen kein automatischer Start, aber sichtbar geloggt statt
    /// ununterscheidbar von „Quelle hat Inhalt".
    func automaticRefreshPlan(
        source: SourceSnapshot?,
        sourceID: UUID,
        container: ModelContainer?,
        trigger: AutoRefreshCallSite,
        evaluationContext: UUID? = nil
    ) async -> (plan: AutoRefreshPlan, ticket: AutoRefreshTicket)? {
        guard let source, let container else { return nil }
        // B-777 (Nutzerentscheid 2026-09-03): Läuft irgendwo ein Player (Vollbild ODER PiP-
        // Weiterlauf, `PlayerPresenceTracker`-Doku), darf hier NICHTS verbraucht werden — weder
        // ein Ticket noch die Wiederbewaffnungsfrist. Sonst wäre die Quelle nach dem Film für eine
        // Stunde gesperrt, obwohl nie wirklich geprüft wurde. Deshalb VOR `beginEvaluation`, nicht
        // danach. `AppRootView` holt die Auswertung nach, sobald der Merker auf null fällt
        // (`AppRootView+AutoRefresh.swift`).
        guard !PlayerPresenceTracker.shared.isPlayerPresent else {
            autoRefreshLogger.info(
                """
                Automatische Aktualisierung (\(trigger.rawValue, privacy: .public)): übersprungen, \
                Player ist präsent.
                """
            )
            return nil
        }
        let ticket = AutoRefreshArbiter.shared.beginEvaluation(sourceID: sourceID, context: evaluationContext)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        do {
            let channelCount = try await cache.channelCount(sourceID: sourceID)
            let lastRefreshedAt = try await cache.lastRefreshed(sourceID: sourceID)
            let preliminary = AutoRefreshPolicy.planIgnoringNetwork(
                sourceKind: source.kind,
                channelCount: channelCount,
                lastRefreshedAt: lastRefreshedAt,
                threshold: AutoRefreshSetting.threshold,
                now: .now
            )
            // `resolve` befragt den Monitor nur für den einen netzabhängigen Fall (s. oben) —
            // die B-720-Rückfrage wartet dadurch nicht mehr auf den ersten Pfadwert. Sowohl die
            // Netzregel als auch die Entscheidung, wann sie überhaupt gebraucht wird, bleiben im
            // Paket; hier steht nur noch, WOHER die Netzklasse kommt.
            let plan = await AutoRefreshPolicy.resolve(preliminary) {
                await NetworkClassMonitor.shared.currentState()
            }
            return (plan, ticket)
        } catch {
            autoRefreshLogger.error(
                """
                Automatische Aktualisierung (\(trigger.rawValue, privacy: .public)): Lesen fehlgeschlagen, \
                kein Start: \(error.localizedDescription, privacy: .public)
                """
            )
            return nil
        }
    }

    /// Wendet eine berechnete Entscheidung an — geteilt von beiden Auslösern, damit die
    /// Fallunterscheidung `.offerEmptyRefresh`/`.refresh`/`.none` nur an einer Stelle steht.
    /// `evaluation == nil` (Lesefehler) tut nichts, wie `.none` auch.
    ///
    /// **Eine zu alte Quelle wird gefragt, nicht mehr still gestartet** (Nutzerentscheid
    /// 2026-10-13): Beide Fälle münden in dieselbe Rückfrage „Jetzt aktualisieren?". Der Import
    /// startet erst aus dem Dialog (`EmptySourceRefreshDialog.swift`).
    ///
    /// **Das Ticket wird deshalb HIER eingelöst, nicht erst beim Antippen.** `claim` beantwortet
    /// zwei Fragen: ob seit dem Lesen des Zeitstempels ein Import dieser Quelle lief (dann ist die
    /// Entscheidung wertlos) und ob die Wiederbewaffnungsfrist abgelaufen ist. Beides muss
    /// feststehen, BEVOR die Frage erscheint — sonst stünde sie bei jeder Rückkehr in den
    /// Vordergrund erneut da, und „Jetzt" liefe innerhalb der Frist ins Leere. Die Frist zählt
    /// damit ab der gestellten Frage, gleich ob sie mit „Jetzt" oder „Später" beantwortet wird.
    /// Beginnt ein Import, während der Dialog steht, nimmt `setImportPresented(true)` das Angebot
    /// zurück.
    ///
    /// **Die Mutationsgrenze** (B-777): Die Vorprüfung im Planer liegt
    /// vor dessen `await`s. Erscheint ein Player währenddessen, wäre sie überholt — deshalb hier
    /// erneut, unmittelbar bevor ein Angebot entsteht, und VOR `claim`: Eine Ablehnung verbraucht
    /// nichts. Begründung des Musters in der Doku von `AutoRefreshStartGate`.
    ///
    /// **Die B-720-Rückfrage bei leerer Quelle bleibt ungetort und ohne Frist:** Sie kommt bei
    /// jedem Wechsel in eine leere Quelle, wie bisher.
    func applyAutomaticRefreshEvaluation(
        _ evaluation: (plan: AutoRefreshPlan, ticket: AutoRefreshTicket)?,
        source: SourceSnapshot
    ) {
        guard let evaluation else { return }
        // Nur die jüngste Bewertung dieser Quelle im selben Zusammenhang wirkt (B-985): Ein älterer Rücklauf desselben Fensters,
        // etwa die Prüfung nach Playerschluss nach einer neueren Bewertung, zeigt keine Frage, die die neuere nicht vorsah.
        // Und nur, wenn die Frage seit Beginn dieser Bewertung nicht schon aus einem anderen Zusammenhang gestellt wurde.
        guard AutoRefreshArbiter.shared.isLatest(evaluation.ticket), !AutoRefreshArbiter.shared.hasOfferSince(evaluation.ticket)
        else { return }
        // **Eine Bereitschaftsgrenze für beide Auslöser**: Der
        // Wechsel-Auslöser ruft diese Funktion direkt, ohne die Prüfungen des Start-Auslösers —
        // ein unter dem Startbild beendeter Wechsel löste sonst das Ticket ein, das Angebot fiele
        // der Sperre zum Opfer, und die Stundenfrist wäre für eine Frage verbraucht, die nie
        // jemand sah. Unter einer Sperre entsteht deshalb nichts und wird nichts verbraucht; der
        // Start-Auslöser prüft neu, sobald der Baum bedienbar ist.
        guard isRefreshOfferPresentable else { return }
        switch evaluation.plan {
        case .none:
            break
        case .offerEmptyRefresh:
            presentRefreshOffer(source)
            AutoRefreshArbiter.shared.noteOfferPresented(sourceID: source.id)
        case .refresh:
            guard AutoRefreshStartGate.mayStart() else {
                autoRefreshLogger.info(
                    "Automatische Aktualisierung: Angebot verworfen, Player ist inzwischen präsent."
                )
                return
            }
            guard AutoRefreshArbiter.shared.claim(evaluation.ticket, now: .now) else { return }
            presentRefreshOffer(source)
            AutoRefreshArbiter.shared.noteOfferPresented(sourceID: source.id)
        }
    }
}
