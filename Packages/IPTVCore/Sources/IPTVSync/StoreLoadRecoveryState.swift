import Foundation

/// Zustand des Fehlerschirms nach einem gescheiterten Containerstart (B-871): zählt die
/// gescheiterten Wiederholungen und leitet daraus ab, was die Oberfläche anbietet. Reine Werte —
/// die Ausführung (Laden, Neuaufbau) bleibt in der App.
public struct StoreLoadRecoveryState: Sendable, Equatable {
    public private(set) var blame: StoreLoadBlame
    /// Wie oft „Erneut versuchen" schon gescheitert ist. Ein gescheiterter Neuaufbau zählt nicht mit.
    public private(set) var failedRetries: Int
    /// Der letzte Neuaufbau ist gescheitert (Löschen oder anschließendes Laden).
    public private(set) var lastRebuildFailed: Bool
    /// Alle gescheiterten Ladeversuche des Prozesses inklusive des ersten — für das Protokoll.
    public private(set) var attempts: Int

    public init(initialFailure: StoreLoadFailure) {
        blame = initialFailure.blame
        failedRetries = 0
        lastRebuildFailed = false
        attempts = 1
    }

    public mutating func recordFailedRetry(_ failure: StoreLoadFailure) {
        blame = failure.blame
        failedRetries += 1
        lastRebuildFailed = false
        attempts += 1
    }

    public mutating func recordFailedRebuild(_ failure: StoreLoadFailure) {
        blame = failure.blame
        lastRebuildFailed = true
        attempts += 1
    }

    /// Der Knopf „Zwischenspeicher neu aufbauen". Die Probe gilt als belastbar (Gate in PR 1).
    public var offersRebuild: Bool {
        StoreRecoveryPolicy.offersRebuild(
            blame: blame, failedRetries: failedRetries, probeReliable: true
        )
    }

    /// Der lokale Store ist nicht schuld — dann hilft nur Aktualisieren oder Neustart (Entscheid 2).
    public var showsUpdateHint: Bool { blame == .notLocal }
}
