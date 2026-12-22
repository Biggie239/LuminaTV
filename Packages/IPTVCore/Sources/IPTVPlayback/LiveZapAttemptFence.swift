import IPTVModels

/// Ordnet Engine-Zustände und Watchdog-Ausgänge einem Zappversuch zu (B-562).
///
/// `load` registriert Generation und `playbackAttemptID`, das synchron ausgesendete `.loading`
/// bindet sie, spätere Zustände gehören bis zur nächsten Ladegrenze zu diesem Versuch. Der erste
/// Terminalausgang eines Versuchs wird verriegelt.
///
/// Drei Invarianten, die der Zaun einhält:
/// 1. Jede angenommene Anfrage wird **genau einmal** abgerechnet — durch einen Ladevorgang
///    (`registerLoad`) oder durch `handleRequestSettledWithoutLoad`.
/// 2. Ein jüngerer offener Request hält einen Terminalausgang zurück. Erfolg der Jüngeren verwirft
///    ihn; **scheitert oder neutralisiert sie sich** (Resolve-Fehler, Gruppenrand, Lesefehler,
///    Abbruch), gibt die Abrechnung ihn genau einmal frei.
/// 3. Ein gehaltener Terminalausgang ist selbsttragend: Er trägt alles mit, was seine spätere
///    Anwendung braucht — insbesondere den Engine-Fehler, denn der Wiedergabezustand wurde beim
///    Zurückhalten bewusst nicht gesetzt.
public struct LiveZapAttemptFence: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case ignore
        case publish
        case markPlaying(disarmWatchdog: Bool, endZapSequence: Bool)
        case hold
        case applyEngineFailure(didPlaySinceLoading: Bool, error: PlaybackError)
        case applyStartupTimeout
        case continueDraining

        /// Einzige Autorität für das Entwaffnen des Live-Start-Watchdogs.
        public var disarmsWatchdog: Bool {
            guard case .markPlaying(let disarmWatchdog, _) = self else { return false }
            return disarmWatchdog
        }
    }

    private struct Attempt: Sendable, Equatable {
        var generation: Int
        var attemptID: Int
        var didPlaySinceLoading = false
        var firstTerminal: Terminal?
        var released = false
        var bound = false
    }

    private enum Terminal: Sendable, Equatable {
        case engineFailed(PlaybackError)
        case startupTimedOut
    }

    private struct RegisteredLoad: Sendable, Equatable {
        var generation: Int
        var attemptID: Int
    }

    private var unmatchedLoads: [RegisteredLoad] = []
    private var attempts: [Int: Attempt] = [:]
    private var boundOrder: [Int] = []
    private var currentBoundAttemptID: Int?
    private var pendingRequestCount = 0
    private var latestPendingGeneration: Int?
    private var heldRelease: Action?

    public init() {}

    /// Offene Zapp-Arbeit aus Sicht der Bedienung: eine angenommene Anfrage, ein angemeldeter, noch
    /// nicht gebundener Ladevorgang — **oder** ein gebundener Versuch, der noch startet. Der letzte
    /// Fall zählt bewusst mit: Scheitert eine jüngere Anforderung, während der Sender davor noch
    /// lädt, darf die Zappfolge nicht schon enden. Sie endet erst mit dessen Bild oder Fehler.
    public var hasOpenZapWork: Bool {
        if pendingRequestCount > 0 || !unmatchedLoads.isEmpty { return true }
        guard let attemptID = currentBoundAttemptID, let attempt = attempts[attemptID] else {
            return false
        }
        return attempt.firstTerminal == nil && !attempt.didPlaySinceLoading
    }

    public mutating func reset() {
        unmatchedLoads.removeAll()
        attempts.removeAll()
        boundOrder.removeAll()
        currentBoundAttemptID = nil
        pendingRequestCount = 0
        latestPendingGeneration = nil
        heldRelease = nil
    }

    /// Eine neue Eingabe ist angenommen, das Ziel steht aber noch nicht fest.
    public mutating func notePendingRequest(generation: Int? = nil) {
        pendingRequestCount += 1
        if let generation {
            latestPendingGeneration = max(latestPendingGeneration ?? generation, generation)
        }
    }

    /// Bindet den bereits beim Öffnen gestarteten Live-Versuch, bevor der erste Zap angenommen
    /// wird. Anders als `registerLoad` rechnet diese Operation keine Zap-Anfrage ab: Der initiale
    /// Versuch stammt aus dem normalen Player-Lifecycle und nicht aus der Navigations-Session.
    public mutating func bindInitialAttempt(playbackAttemptID: Int) {
        guard currentBoundAttemptID == nil, unmatchedLoads.isEmpty else { return }
        let attempt = Attempt(generation: 0, attemptID: playbackAttemptID)
        attempts[playbackAttemptID] = attempt
        boundOrder.append(playbackAttemptID)
        currentBoundAttemptID = playbackAttemptID
    }

    private mutating func decrementPendingRequest() {
        if pendingRequestCount > 0 { pendingRequestCount -= 1 }
        if pendingRequestCount == 0 { latestPendingGeneration = nil }
    }

    public mutating func registerLoad(generation: Int, playbackAttemptID: Int) {
        if pendingRequestCount > 0 { pendingRequestCount -= 1 }
        unmatchedLoads.append(RegisteredLoad(generation: generation, attemptID: playbackAttemptID))
        attempts[playbackAttemptID] = Attempt(generation: generation, attemptID: playbackAttemptID)
        latestPendingGeneration = nil
    }

    public mutating func handleLoading() -> Action {
        if let current = currentBoundAttemptID, attempts[current]?.bound == false {
            attempts[current]?.bound = true
            return .publish
        }
        guard let next = unmatchedLoads.first else {
            return .publish
        }
        unmatchedLoads.removeFirst()
        if let current = currentBoundAttemptID {
            attempts[current]?.bound = true
        }
        attempts[next.attemptID]?.bound = true
        attempts[next.attemptID]?.didPlaySinceLoading = false
        boundOrder.append(next.attemptID)
        currentBoundAttemptID = next.attemptID
        quarantinePredecessors(of: next.attemptID)
        heldRelease = nil
        return .publish
    }

    public mutating func handlePlaying() -> Action {
        guard let attemptID = currentBoundAttemptID, var attempt = attempts[attemptID] else {
            return hasNewerOpenWork ? .publish : .markPlaying(disarmWatchdog: true, endZapSequence: true)
        }
        attempt.didPlaySinceLoading = true
        attempts[attemptID] = attempt
        if attempt.firstTerminal != nil { return .ignore }
        let isLatest = isLatestBound(attemptID)
        let disarm = isLatest && !hasNewerOpenWork
        let endSequence = isLatest && !hasNewerOpenWork
        return .markPlaying(disarmWatchdog: disarm, endZapSequence: endSequence)
    }

    public mutating func handleNonTerminal() -> Action {
        guard let attemptID = currentBoundAttemptID, let attempt = attempts[attemptID] else {
            return .publish
        }
        if attempt.firstTerminal != nil { return .ignore }
        return .publish
    }

    public mutating func handleEngineFailed(_ error: PlaybackError) -> Action {
        lockTerminal(.engineFailed(error))
    }

    public mutating func handleStartupTimedOut(attemptID: Int) -> Action {
        guard var attempt = attempts[attemptID] else {
            return hasNewerOpenWork ? .ignore : .applyStartupTimeout
        }
        if attempt.firstTerminal != nil { return .ignore }
        attempt.firstTerminal = .startupTimedOut
        attempts[attemptID] = attempt
        // Nach einer jüngeren Ladegrenze gehören Nachzügler von B in die Quarantäne.
        if currentBoundAttemptID != attemptID {
            return .ignore
        }
        if hasNewerOpenWork {
            heldRelease = .applyStartupTimeout
            return .hold
        }
        return release(attemptID, terminal: .startupTimedOut)
    }

    /// **Die** Abrechnung für jede angenommene Anfrage, die nie zu einem Ladevorgang wird:
    /// Resolve-Fehler, Gruppenrand, Lesefehler, abgewiesenes Commit/Reject oder Abbruch.
    ///
    /// Rechnet die Anfrage ab und gibt einen gehaltenen Terminalausgang genau einmal frei. Es gibt
    /// bewusst keine zweite, ausgangslose Variante mehr: Genau deren Existenz ließ am Gruppenrand
    /// einen toten Sender dauerhaft in der Ladephase stehen, weil der gehaltene Ausgang nie
    /// freigegeben wurde.
    public mutating func handleRequestSettledWithoutLoad() -> Action {
        decrementPendingRequest()
        // Solange noch jüngere Arbeit offen ist, bleibt ein gehaltener Ausgang gehalten — sonst
        // erschiene Bs Fehler, während C noch auflöst.
        guard !hasNewerOpenWork else { return .ignore }
        if let held = heldRelease {
            heldRelease = nil
            return held
        }
        if let attemptID = currentBoundAttemptID, let attempt = attempts[attemptID] {
            if attempt.didPlaySinceLoading && attempt.firstTerminal == nil {
                return .markPlaying(disarmWatchdog: true, endZapSequence: true)
            }
        }
        return .ignore
    }

    private var hasNewerOpenWork: Bool {
        pendingRequestCount > 0 || !unmatchedLoads.isEmpty
    }

    private func isLatestBound(_ attemptID: Int) -> Bool {
        currentBoundAttemptID == attemptID
    }

    private mutating func quarantinePredecessors(of attemptID: Int) {
        for priorID in boundOrder where priorID != attemptID {
            if attempts[priorID]?.firstTerminal != nil {
                attempts[priorID]?.released = true
            }
        }
        heldRelease = nil
    }

    private mutating func lockTerminal(_ terminal: Terminal) -> Action {
        guard let attemptID = currentBoundAttemptID, var attempt = attempts[attemptID] else {
            if case .engineFailed(let error) = terminal {
                return .applyEngineFailure(didPlaySinceLoading: false, error: error)
            }
            return .applyStartupTimeout
        }
        if attempt.firstTerminal != nil { return .ignore }
        attempt.firstTerminal = terminal
        attempts[attemptID] = attempt
        if hasNewerOpenWork || !isLatestBound(attemptID) {
            heldRelease = action(for: attempt, terminal: terminal)
            return .hold
        }
        return release(attemptID, terminal: terminal)
    }

    private mutating func release(_ attemptID: Int, terminal: Terminal) -> Action {
        guard var attempt = attempts[attemptID], !attempt.released else { return .ignore }
        attempt.released = true
        attempts[attemptID] = attempt
        return action(for: attempt, terminal: terminal)
    }

    private func action(for attempt: Attempt, terminal: Terminal) -> Action {
        switch terminal {
        case .engineFailed(let error):
            return .applyEngineFailure(didPlaySinceLoading: attempt.didPlaySinceLoading, error: error)
        case .startupTimedOut:
            return .applyStartupTimeout
        }
    }
}
