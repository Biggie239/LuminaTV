import Foundation
import Synchronization

/// **Der Träger des Systemauftrags** (B-905 PR 9, Plan §26.4/§26.14): hält die Zustandsmaschine
/// (`EPGBackgroundCarriage`), zählt **Tragescheine** und rechnet den Fortschritt. Er kennt kein `BackgroundTasks`: Alle
/// Systemzugriffe gehen über `Hooks`, die die iOS-App beim Start setzt (`EPGSyncBackgroundRuntime`). Ohne gesetzte Hooks
/// (Apple TV, Tests, Schalter zu) meldet er nie an — `carry` reicht dann nur durch.
///
/// **Ein Trageschein** umschließt genau den wartenden Aufruf eines Knopfs („Jetzt synchronisieren“ je Quelle und „Alle
/// jetzt“). Der erste Schein im Vordergrund meldet einen Auftrag an; der letzte schließt ihn ab. Mehrere Knöpfe teilen
/// sich einen Auftrag. Nach einem Ablauf meldet sich nichts selbsttätig neu an; erst ein neuer Knopfdruck im Vordergrund
/// darf das (AO9-8).
public final class EPGSyncCarrier: Sendable {
    /// Muss zum Platzhalter `de.lokalwerk.iptv.ios.epgsync.*` in `BGTaskSchedulerPermittedIdentifiers` passen.
    public static let identifierPrefix = "de.lokalwerk.iptv.ios.epgsync."

    /// Der eine Träger der App; die Schreibmodelle (auch auf tvOS, dort ohne Hooks) und die iOS-Runtime teilen ihn.
    public static let shared = EPGSyncCarrier()

    /// Was die Anzeige des Systems bekommt: Skala, Höchststand und die Zahl der Sendungen — nie ein Quellenname.
    public struct Display: Sendable, Equatable {
        public let completedUnits: Int64
        public let totalUnits: Int64
        public let programmes: Int
    }

    /// Die Systemzugriffe, von außen gesetzt. Jede Closure läuft **außerhalb** der Sperre des Trägers.
    public struct Hooks: Sendable {
        /// Meldet den Auftrag mit dieser frischen Kennung an. `false`: nicht möglich (Simulator, Kennung nicht erlaubt,
        /// System lehnt ab) — der Abruf läuft dann wie ohne Träger.
        public var submit: @Sendable (_ id: String) -> Bool
        /// Schließt den Auftrag mit dieser Kennung ab. Wirkt höchstens einmal je Auftrag; für eine unbekannte Kennung ein Nichts.
        public var complete: @Sendable (_ id: String, _ success: Bool) -> Void
        /// Schreibt Fortschritt und Untertitel in den laufenden Auftrag.
        public var publish: @Sendable (_ id: String, _ display: Display) -> Void
        /// **Synchron:** hebt die Hintergrund-Epochen aller Koordinatoren an (`.uncarriedRuns`: nur der Hintergrund-, nicht der
        /// Träger-Zähler), noch bevor der Abbruch selbst läuft (AO9-4).
        public var raiseEpochs: @Sendable (_ ending: EPGBackgroundEnd) -> Void
        /// Der Abbruch selbst (asynchron, auf dem Aktor): hinter dem Anheben der Epochen.
        public var notifyBackground: @Sendable (_ ending: EPGBackgroundEnd) async -> Void

        public init(
            submit: @escaping @Sendable (String) -> Bool,
            complete: @escaping @Sendable (String, Bool) -> Void,
            publish: @escaping @Sendable (String, Display) -> Void,
            raiseEpochs: @escaping @Sendable (EPGBackgroundEnd) -> Void,
            notifyBackground: @escaping @Sendable (EPGBackgroundEnd) async -> Void
        ) {
            self.submit = submit
            self.complete = complete
            self.publish = publish
            self.raiseEpochs = raiseEpochs
            self.notifyBackground = notifyBackground
        }

        /// Ohne Systemzugriff: nichts wird angemeldet.
        public static let none = Hooks(
            submit: { _ in false }, complete: { _, _ in }, publish: { _, _ in },
            raiseEpochs: { _ in }, notifyBackground: { _ in }
        )
    }

    private struct State {
        var carriage = EPGBackgroundCarriage()
        var leases = 0
        var progress = EPGCarrierProgress()
        var hooks = Hooks.none
        var hasHooks = false
    }

    /// Was ein Ereignis nach dem Verlassen der Sperre braucht: Kennung, Wirkung und die Systemzugriffe.
    private struct Outcome {
        let id: String?
        let effect: EPGBackgroundCarriage.Effect
        let hooks: Hooks
    }

    private let state = Mutex(State())
    private let isOffered: @Sendable () -> Bool

    /// `isOffered`: beide Schalter (`EPGSourcesReleaseGate` und `EPGSyncBackgroundReleaseGate`); Tests setzen eigene.
    public init(
        isOffered: @escaping @Sendable () -> Bool = {
            EPGSourcesReleaseGate.isOfferedInThisBuild && EPGSyncBackgroundReleaseGate.isOfferedInThisBuild
        }
    ) {
        self.isOffered = isOffered
    }

    /// Setzt die Systemzugriffe (einmal beim Start der iOS-App).
    public func install(_ hooks: Hooks) {
        state.withLock {
            $0.hooks = hooks
            $0.hasHooks = true
        }
    }

    // MARK: - Trageschein

    /// Führt `work` unter einem Trageschein aus. **Läuft die App schon im Hintergrund und trägt kein Auftrag, wird `work`
    /// nicht aufgerufen** und das Ergebnis ist `nil` (AO9-5): Sonst begänne ein Abruf, den iOS gleich einfröre. Das Ende des
    /// Scheins (Ergebnis, `nil`, Fehler, Abbruch) zählt per `defer`; der letzte schließt den Auftrag ab.
    public func carry<T>(_ work: () async throws -> T) async rethrows -> T? {
        try await carry(epoch: { 0 }, work: { _ in try await work() })
    }

    /// Wie `carry(_:)`, aber mit der **Epoche der Art**, die der Aufrufer beim Auslösen merkt (G-22).
    /// `epoch` wird **vor** der Phasenprüfung des Scheins gelesen und der Arbeit übergeben: Geht die App danach — etwa
    /// während der Anmeldung — in den Hintergrund, hebt das die Epoche an, und die Arbeit mit der älteren Epoche wird nicht
    /// mehr zugelassen. Ein ungetragener Lauf, der den Abbruch überlebt, kann so nicht entstehen. Läse die Arbeit die Epoche
    /// selbst, läge das Fenster zwischen Prüfung und Lesen offen (Prüfung an der Schreibstelle).
    public func carry<T>(epoch: () -> UInt64, work: (_ since: UInt64) async throws -> T) async rethrows -> T? {
        let since = epoch()
        guard case .admitted(let registered) = beginLease() else { return nil }
        if let registered { submit(registered) }
        defer { endLease() }
        return try await work(since)
    }

    private enum Lease {
        case rejected
        /// Zugelassen; mit der Kennung, wenn dieser Schein einen Auftrag anmelden soll.
        case admitted(registering: String?)
    }

    private func beginLease() -> Lease {
        let offered = isOffered()
        return state.withLock { state -> Lease in
            if state.carriage.isBackground, state.carriage.carrier == nil { return .rejected }
            state.leases += 1
            // Anmelden genau dann, wenn Vordergrund, keine laufende Kennung und beide Schalter offen (AO9-8).
            guard offered, state.hasHooks, !state.carriage.isBackground, state.carriage.registeredID == nil else {
                return .admitted(registering: nil)
            }
            let id = Self.identifierPrefix + UUID().uuidString
            state.carriage.registered(id)
            state.progress = EPGCarrierProgress()
            return .admitted(registering: id)
        }
    }

    private func submit(_ id: String) {
        let hooks = state.withLock { $0.hooks }
        guard !hooks.submit(id) else { return }
        state.withLock { $0.carriage.registrationFailed(id) }
    }

    private func endLease() {
        let ended = state.withLock { state -> Outcome? in
            state.leases -= 1
            guard state.leases <= 0 else { return nil }
            state.leases = 0
            let id = state.carriage.carrier ?? state.carriage.registeredID
            let effect = state.carriage.leasesExhausted()
            state.progress = EPGCarrierProgress()
            return Outcome(id: id, effect: effect, hooks: state.hooks)
        }
        guard let ended else { return }
        finish(id: ended.id, success: true, effect: ended.effect, hooks: ended.hooks)
    }

    // MARK: - Ereignisse des Systems und der App

    /// Der Phasenwechsel der App (auch im Hintergrund erreichbar, daher ohne Wartepunkt).
    public func appPhaseChanged(isBackground: Bool) {
        let outcome = state.withLock { state -> Outcome in
            guard isBackground else {
                state.carriage.enterForeground()
                return Outcome(id: nil, effect: .none, hooks: state.hooks)
            }
            return Outcome(id: nil, effect: state.carriage.enterBackground(), hooks: state.hooks)
        }
        switch outcome.effect {
        case .none: break
        case .endUncarried: spawnEnd(.uncarriedRuns, hooks: outcome.hooks, completing: nil)
        case .endAll: spawnEnd(.allRuns, hooks: outcome.hooks, completing: nil)
        }
    }

    /// Das System startete den Auftrag `id`. `false`: nicht mehr gewünscht (Arbeit schon beendet, App im Hintergrund,
    /// fremde Kennung) — der Aufrufer schließt ihn sofort ab; es entsteht kein Zustand.
    public func systemDidStart(id: String) -> Bool {
        let (accepted, shown) = state.withLock { state -> (Bool, (display: Display, hooks: Hooks)) in
            let accepted = state.carriage.carrierAttached(id, hasLeases: state.leases > 0)
            return (accepted, (Self.display(state.progress), state.hooks))
        }
        if accepted { shown.hooks.publish(id, shown.display) }
        return accepted
    }

    /// Der Auftrag `id` läuft ab (Ressourcen, stehender Fortschritt, „Abbrechen“ in Apples Anzeige). Der Handler wirkt nur
    /// für den Träger; ein veralteter ändert nichts. **Die Epochen steigen synchron hier** (AO9-4), der Abbruch und der
    /// Abschluss folgen danach: So kann iOS die App nicht zwischen Abschluss und Abbruch einfrieren.
    public func systemDidExpire(id: String) {
        let outcome = state.withLock { Outcome(id: id, effect: $0.carriage.carrierEnded(id), hooks: $0.hooks) }
        finish(id: id, success: false, effect: outcome.effect, hooks: outcome.hooks)
    }

    /// Ein Ereignis eines getragenen Laufs (vom Koordinator). Wirkt nur, solange ein Auftrag angemeldet ist; ein später
    /// Stand eines anderen Laufs senkt den Anteil nie (`EPGCarrierProgress`).
    public func runDidChange(_ event: EPGCarriedRunEvent) {
        let out = state.withLock { state -> (id: String, shown: (display: Display, hooks: Hooks))? in
            guard state.carriage.registeredID != nil, state.progress.apply(event),
                  let carrier = state.carriage.carrier else { return nil }
            return (carrier, (Self.display(state.progress), state.hooks))
        }
        if let out { out.shown.hooks.publish(out.id, out.shown.display) }
    }

    // MARK: - Intern

    /// Das Ende eines Auftrags: Hintergrund heißt „alles endet“ (Epochen sofort, Abbruch dann, Abschluss zuletzt),
    /// sonst wird gleich abgeschlossen.
    private func finish(id: String?, success: Bool, effect: EPGBackgroundCarriage.Effect, hooks: Hooks) {
        switch effect {
        case .endAll:
            spawnEnd(.allRuns, hooks: hooks, completing: id.map { ($0, success) })
        case .none, .endUncarried:
            if let id { hooks.complete(id, success) }
        }
    }

    private func spawnEnd(_ ending: EPGBackgroundEnd, hooks: Hooks, completing: (id: String, success: Bool)?) {
        hooks.raiseEpochs(ending)
        Task {
            await hooks.notifyBackground(ending)
            if let completing { hooks.complete(completing.id, completing.success) }
        }
    }

    private static func display(_ progress: EPGCarrierProgress) -> Display {
        Display(
            completedUnits: progress.completedUnits, totalUnits: progress.totalUnits, programmes: progress.programmesLoaded
        )
    }

    /// Für Tests: offene Scheine und die Kennungen.
    struct Snapshot {
        let leases: Int
        let registered: String?
        let carrier: String?
        let isBackground: Bool
    }

    func snapshot() -> Snapshot {
        state.withLock {
            Snapshot(
                leases: $0.leases, registered: $0.carriage.registeredID, carrier: $0.carriage.carrier,
                isBackground: $0.carriage.isBackground
            )
        }
    }
}
