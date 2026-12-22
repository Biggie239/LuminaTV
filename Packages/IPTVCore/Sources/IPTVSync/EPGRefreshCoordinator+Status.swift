import Foundation
import Synchronization

/// Die Phase eines Laufs im Status (B-905 PR 5b, K6).
public enum EPGRunPhase: Sendable, Equatable {
    case waiting
    /// `count`: bisher geschriebene Sendungen (nur externe Quellen melden Fortschritt).
    case running(count: Int)
    case finished(EPGRunResult)
}

/// **Der Status eines Ziels:** gehört genau einem Lauf (`runID`); nur dessen Übergänge schreiben ihn.
public struct EPGRunStatus: Sendable, Equatable {
    public let runID: UUID
    public let target: EPGRefreshTarget
    public let phase: EPGRunPhase
}

/// **Das Statusbrett** (K6, Plan §23.11): reiner Wert, jede Änderung trägt die Kennung des Laufs, der sie
/// auslöst, und wird nur im erlaubten Phasenübergang angenommen. Kein Übergang legt je einen Eintrag an —
/// nur `begin` —, deshalb kann ein später Rücklauf einen entfernten Eintrag nie wieder anlegen.
///
/// Besitzer und Übergänge:
///
/// | Änderung | gilt nur, wenn | wirkt |
/// |---|---|---|
/// | `begin` | kein Eintrag oder ein beendeter | Eintrag `waiting` des neuen Laufs |
/// | `start` | gleiche Kennung, Phase `waiting` | `running(0)` |
/// | `progress` | gleiche Kennung, Phase `running`, Zahl nicht kleiner | `running(count)` |
/// | `finish` | gleiche Kennung, Phase nicht `finished` | `finished(result)` |
/// | `cancel` | gleiche Kennung, Phase nicht `finished` | Eintrag entfällt |
/// | `removeTarget` | immer (das Ziel gibt es nicht mehr) | Eintrag entfällt |
struct EPGRunStatusBoard: Sendable, Equatable {
    enum Change: Sendable, Equatable {
        case begin(EPGRefreshTarget, runID: UUID)
        case start(EPGRefreshTarget, runID: UUID)
        case progress(EPGRefreshTarget, runID: UUID, count: Int)
        case finish(EPGRefreshTarget, runID: UUID, EPGRunResult)
        case cancel(EPGRefreshTarget, runID: UUID)
        case removeTarget(EPGRefreshTarget)
    }

    private(set) var statuses: [EPGRefreshTarget: EPGRunStatus] = [:]

    /// Wendet eine Änderung an; `false`, wenn sie nicht zum Besitzer oder zur Phase passt (dann bleibt alles).
    @discardableResult
    mutating func apply(_ change: Change) -> Bool {
        switch change {
        case .begin(let target, let runID): return begin(target, runID)
        case .start(let target, let runID): return start(target, runID)
        case .progress(let target, let runID, let count): return progress(target, runID, count)
        case .finish(let target, let runID, let result): return finish(target, runID, result)
        case .cancel(let target, let runID): return cancel(target, runID)
        case .removeTarget(let target):
            guard statuses[target] != nil else { return false }
            statuses[target] = nil
            return true
        }
    }

    private mutating func begin(_ target: EPGRefreshTarget, _ runID: UUID) -> Bool {
        if let current = statuses[target], !Self.isFinished(current.phase) { return false }
        statuses[target] = EPGRunStatus(runID: runID, target: target, phase: .waiting)
        return true
    }

    private mutating func start(_ target: EPGRefreshTarget, _ runID: UUID) -> Bool {
        guard let current = statuses[target], current.runID == runID, current.phase == .waiting else { return false }
        statuses[target] = EPGRunStatus(runID: runID, target: target, phase: .running(count: 0))
        return true
    }

    private mutating func progress(_ target: EPGRefreshTarget, _ runID: UUID, _ count: Int) -> Bool {
        guard let current = statuses[target], current.runID == runID,
              case .running(let seen) = current.phase, count >= seen else { return false }
        statuses[target] = EPGRunStatus(runID: runID, target: target, phase: .running(count: count))
        return true
    }

    private mutating func finish(_ target: EPGRefreshTarget, _ runID: UUID, _ result: EPGRunResult) -> Bool {
        guard let current = statuses[target], current.runID == runID, !Self.isFinished(current.phase) else { return false }
        statuses[target] = EPGRunStatus(runID: runID, target: target, phase: .finished(result))
        return true
    }

    private mutating func cancel(_ target: EPGRefreshTarget, _ runID: UUID) -> Bool {
        guard let current = statuses[target], current.runID == runID, !Self.isFinished(current.phase) else { return false }
        statuses[target] = nil
        return true
    }

    private static func isFinished(_ phase: EPGRunPhase) -> Bool {
        if case .finished = phase { return true }
        return false
    }
}

/// Verteilt den Stand des Statusbretts an beliebig viele Beobachter. Jeder bekommt zuerst den aktuellen Stand.
final class EPGStatusBroadcaster: Sendable {
    private struct State {
        var latest: [EPGRefreshTarget: EPGRunStatus] = [:]
        var continuations: [UUID: AsyncStream<[EPGRefreshTarget: EPGRunStatus]>.Continuation] = [:]
    }

    private let state = Mutex(State())

    func publish(_ statuses: [EPGRefreshTarget: EPGRunStatus]) {
        let receivers = state.withLock { state -> [AsyncStream<[EPGRefreshTarget: EPGRunStatus]>.Continuation] in
            state.latest = statuses
            return Array(state.continuations.values)
        }
        for receiver in receivers { receiver.yield(statuses) }
    }

    func stream() -> AsyncStream<[EPGRefreshTarget: EPGRunStatus]> {
        let id = UUID()
        return AsyncStream { continuation in
            let latest = state.withLock { state -> [EPGRefreshTarget: EPGRunStatus] in
                state.continuations[id] = continuation
                return state.latest
            }
            continuation.yield(latest)
            continuation.onTermination = { [weak self] _ in
                self?.state.withLock { $0.continuations[id] = nil }
            }
        }
    }
}
