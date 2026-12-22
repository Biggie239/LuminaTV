import Foundation
import SwiftData
import os
import IPTVModels
import IPTVProviders
import IPTVSync

/// Die Produktionsfassung von `ConnectionLimitProviding` (B-859): der lokale Cache, aufgefrischt
/// durch eine **budgetierte** Abfrage beim Anbieter.
///
/// **Zwei Wege, bewusst getrennt:**
/// - `connectionLimit(forSource:)` liest den gespeicherten Wert und fragt nur dann nach, wenn es für
///   die Quelle noch nie einen gegeben hat (Bestandsquellen). Scheduler und Fortschrittspfade
///   rufen nur diesen Weg und lösen sonst keine Abfrage aus.
/// - `refreshConnectionLimit(forSource:)` ist der **Wiedergabestart**: eine Abfrage, soweit das
///   Budget des Kontos sie erlaubt.
///
/// **Nichts Vorübergehendes wird zur Tatsache**: Netzfehler, Sperr-Antworten,
/// unlesbare oder abgelehnte Antworten ändern die gespeicherte Grenze nicht — die zuletzt
/// gelesene bleibt, bis eine neue erfolgreiche Antwort sie ersetzt. Gespeichert wird nur ein
/// Lesen mit brauchbarer Antwort (auch „keine Angabe" gilt als Antwort) und der feste Befund
/// „kein Panel-Zugang".
///
/// Zugangsdaten verlassen diesen Typ nie; er protokolliert nichts. Die Abfrage hat eine Frist von
/// fünf Sekunden — ein hängender Anbieter darf den Wiedergabestart nicht aufhalten.
public actor ConnectionLimitResolver: ConnectionLimitProviding {
    private let sources: SourceRepository
    private let cache: ChannelCacheRepository
    private let store: any CredentialStoring
    private let probe: ConnectionLimitProbe
    private let budget: ConnectionLimitBudget
    private let deadline: Duration
    /// Die zuletzt gelesene Antwort je Konto in diesem Prozesslauf — maßgeblich für alle Quellen.
    private var accountReadings: [String: ConnectionLimitReading] = [:]

    public init(
        modelContainer: ModelContainer,
        store: any CredentialStoring,
        transport: HTTPTransport,
        budget: ConnectionLimitBudget = ConnectionLimitBudget(),
        deadline: Duration = .seconds(5)
    ) {
        self.sources = SourceRepository(modelContainer: modelContainer)
        self.cache = ChannelCacheRepository(modelContainer: modelContainer)
        self.store = store
        self.probe = ConnectionLimitProbe(transport: transport)
        self.budget = budget
        self.deadline = deadline
    }

    public func connectionLimit(forSource sourceID: UUID) async -> ConnectionLimit {
        await resolve(sourceID: sourceID, refresh: false)
    }

    public func refreshConnectionLimit(forSource sourceID: UUID) async -> ConnectionLimit {
        await resolve(sourceID: sourceID, refresh: true)
    }

    private func resolve(sourceID: UUID, refresh: Bool) async -> ConnectionLimit {
        let stored = try? await cache.storedConnectionLimit(sourceID: sourceID)
        if !refresh, let stored, stored.checkedAt != nil { return accountLimit(over: stored) }
        guard let source = try? await sources.source(id: sourceID),
              let credentialRef = source.credentialRef,
              let secret = try? store.load(credentialRef: credentialRef) else {
            return stored.map(accountLimit(over:)) ?? .unknown
        }
        guard let account = ConnectionAccountKey.digest(kind: source.kind, secret: secret) else {
            // Kein Panel-Zugang (reine Playlist): ein fester Befund, keine Abfrage, nie wieder fragen.
            if stored?.checkedAt == nil {
                try? await cache.storeConnectionLimit(
                    sourceID: sourceID, accountDigest: nil, maxConnections: nil
                )
            }
            return .unknown
        }
        if refresh { await budget.beginStart(account: account) }
        let outcome = await budget.read(account: account) { [self] in
            await boundedRead(kind: source.kind, secret: secret)
        }
        switch outcome {
        case let .reading(reading):
            return await keep(reading, for: sourceID)
        case let .suppressed(last):
            // Ein Zwilling desselben Kontos hat die Antwort schon geholt: übernehmen, ohne Anfrage.
            if let last { return await keep(last, for: sourceID) }
            return stored.map(accountLimit(over:)) ?? .unknown
        case .failed:
            // Vorübergehend: Die zuletzt gelesene Grenze bleibt, nur der Versuch ist vermerkt
            // (im Budget des Kontos, nicht in der gespeicherten Grenze).
            return stored.map(accountLimit(over:)) ?? .unknown
        }
    }

    /// **Eine frische Kontoantwort gilt für alle Quellen des Kontos**: Sie wird im
    /// Speicher als maßgeblich gehalten und in jede lokale Zeile desselben Kontos geschrieben, ohne
    /// weitere Anfrage. Sonst läse die Zwillings-Quelle weiter ihren alten Wert, und Wiedergabe-
    /// Sperre, Pause und Claim urteilten über dasselbe Konto verschieden.
    private func keep(_ reading: ConnectionLimitReading, for sourceID: UUID) async -> ConnectionLimit {
        accountReadings[reading.accountDigest] = reading
        var targets: Set<UUID> = [sourceID]
        if let twins = try? await cache.sourceIDs(withAccountDigest: reading.accountDigest) {
            targets.formUnion(twins)
        }
        for target in targets {
            try? await cache.storeConnectionLimit(
                sourceID: target, accountDigest: reading.accountDigest,
                maxConnections: reading.maxConnections, subscription: reading.subscription
            )
        }
        return ConnectionLimit(
            maxConnections: reading.maxConnections, accountDigest: reading.accountDigest
        )
    }

    /// Der gespeicherte Wert einer Quelle, überstimmt vom neueren Kontowert dieses Prozesslaufs.
    private func accountLimit(over stored: StoredConnectionLimit) -> ConnectionLimit {
        guard let digest = stored.accountDigest, let fresh = accountReadings[digest] else {
            return stored.limit
        }
        return ConnectionLimit(maxConnections: fresh.maxConnections, accountDigest: digest)
    }

    private func boundedRead(
        kind: SourceKind, secret: Data
    ) async -> Result<ConnectionLimitReading, ConnectionLimitProbeError> {
        let probe = self.probe
        let box = OSAllocatedUnfairLock<Result<ConnectionLimitReading, ConnectionLimitProbeError>?>(
            initialState: nil
        )
        let task = await DeadlineRace.start({
            let result = await probe.read(kind: kind, secret: secret)
            box.withLock { $0 = result }
        }, waitingAtMost: deadline)
        guard let result = box.withLock({ $0 }) else {
            task.cancel()
            return .failure(.unreachable)
        }
        return result
    }
}
