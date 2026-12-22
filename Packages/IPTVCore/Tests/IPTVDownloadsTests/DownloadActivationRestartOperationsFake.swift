import Foundation
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Fehlbare Registry-Nähte für den Aktivierungs-Neustart. Der Erfolg delegiert an die echte
/// Registry; nur die ausdrücklich gezählten Aufrufe werfen, damit der Test echte Übergänge misst.
actor DownloadActivationRestartOperationsFake {
    struct TransientFailure: Error {}

    private let registry: DownloadRegistry
    private var failingLookups = 0
    private var failingRestartRequests = 0
    private var failingWithdrawalRequests = 0
    /// Tore statt Fehlschläge: Sie halten den Durchlauf an einem bestimmten Wartepunkt an, damit
    /// der Test dazwischen die Lage der App ändern kann. Das Fenster des Fundes liegt vor jedem
    /// Transportkontakt — die Tore des Transport-Doppels erreichen es nicht.
    private var lookupGate: TestSignal?
    private var restartRequestGate: TestSignal?
    /// Beobachtbar, weil der Test sonst gegen den Durchlauf rennt: Der Zwischenzustand des
    /// Automaten steht schon, bevor der Durchlauf das Tor überhaupt erreicht.
    private(set) var isWaitingInLookup = false
    private(set) var isWaitingInRestartRequest = false

    init(registry: DownloadRegistry) {
        self.registry = registry
    }

    func failNextLookups(_ count: Int) {
        failingLookups = count
    }

    func failNextRestartRequests(_ count: Int) {
        failingRestartRequests = count
    }

    func failNextWithdrawalRequests(_ count: Int) {
        failingWithdrawalRequests = count
    }

    func setLookupGate(_ signal: TestSignal?) { lookupGate = signal }

    func setRestartRequestGate(_ signal: TestSignal?) { restartRequestGate = signal }

    func lookup(attemptID: UUID) async throws -> DownloadAttemptMatch? {
        if failingLookups > 0 {
            failingLookups -= 1
            throw TransientFailure()
        }
        if let lookupGate {
            self.lookupGate = nil
            isWaitingInLookup = true
            await lookupGate.wait()
            isWaitingInLookup = false
        }
        return try await registry.attemptMatch(attemptID: attemptID)
    }

    func requestRestart(attemptID: UUID, rowID: UUID) async throws -> DownloadApplyResult {
        if failingRestartRequests > 0 {
            failingRestartRequests -= 1
            throw TransientFailure()
        }
        if let restartRequestGate {
            self.restartRequestGate = nil
            isWaitingInRestartRequest = true
            await restartRequestGate.wait()
            isWaitingInRestartRequest = false
        }
        return try await registry.apply(.preemptionRequested(attemptID: attemptID), to: rowID)
    }

    func requestWithdrawal(attemptID: UUID, rowID: UUID) async throws -> DownloadApplyResult {
        if failingWithdrawalRequests > 0 {
            failingWithdrawalRequests -= 1
            throw TransientFailure()
        }
        return try await registry.apply(.preemptionWithdrawn(attemptID: attemptID), to: rowID)
    }
}
