import Foundation

/// Drosselschutz für `get_vod_info` — B-822, Plan 3.5. Eine geteilte, langlebige Instanz je App
/// (die Zustände müssen Detailseiten überleben, sonst drosselte nichts).
///
/// - **Single-Flight je (Quelle, Stream):** Wer dazukommt, wartet auf den laufenden Abruf, statt
///   einen zweiten zu starten.
/// - **Deckel je Quelle:** höchstens `maxConcurrentPerSource` gleichzeitige Netzabrufe; weitere
///   Stream-Abrufe warten in Reihenfolge.
/// - **Fehler-Cooldown wie `CardArtworkLoader`:** Ab `failureCooldownThreshold` AUFEINANDERFOLGENDEN
///   Netzfehlern (Transport, 429, unlesbare Antwort) startet für diese Quelle eine Pause; in ihr
///   wird das Netz nicht betreten. Ein Erfolg setzt die Zählung zurück.
///
/// Der Abruf selbst läuft in einem eigenen `Task`, nicht im Aufrufer: Ein weggewischter Aufrufer
/// bricht sonst den Abruf ab, auf den ein zweiter wartet. Die Zahl der Abrufe bleibt trotzdem
/// durch Single-Flight und Deckel begrenzt.
///
/// **ADR 0002:** kein Logger, keine URLs oder Zugangsdaten in Fehlern.
public actor ProviderDetailThrottle {
    private struct Key: Hashable {
        let sourceID: UUID
        let streamID: String
    }

    private let maxConcurrentPerSource: Int
    private let failureCooldownThreshold: Int
    private let failureCooldownInterval: TimeInterval
    private let now: @Sendable () -> Date

    private var flights: [Key: Task<ItemMetadata, Error>] = [:]
    private var active: [UUID: Int] = [:]
    private var waiting: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var consecutiveFailures: [UUID: Int] = [:]
    private var cooldownUntil: [UUID: Date] = [:]

    public init(
        maxConcurrentPerSource: Int = 2,
        failureCooldownThreshold: Int = 2,
        failureCooldownInterval: TimeInterval = 60,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.maxConcurrentPerSource = max(1, maxConcurrentPerSource)
        self.failureCooldownThreshold = max(1, failureCooldownThreshold)
        self.failureCooldownInterval = failureCooldownInterval
        self.now = now
    }

    /// Führt `fetch` für (Quelle, Stream) aus, sofern dafür nichts läuft und die Quelle nicht in
    /// der Fehler-Pause steckt. In der Pause: `MetadataError.network(nil)` ohne Netzzugriff.
    public func run(
        sourceID: UUID,
        streamID: String,
        fetch: @escaping @Sendable () async throws -> ItemMetadata
    ) async throws -> ItemMetadata {
        let key = Key(sourceID: sourceID, streamID: streamID)
        if let running = flights[key] { return try await running.value }
        if isCoolingDown(sourceID) { throw MetadataError.network(nil) }
        let task = Task { try await self.execute(key, fetch: fetch) }
        flights[key] = task
        return try await task.value
    }

    private func execute(
        _ key: Key, fetch: @Sendable () async throws -> ItemMetadata
    ) async throws -> ItemMetadata {
        await acquireSlot(for: key.sourceID)
        defer {
            releaseSlot(for: key.sourceID)
            flights[key] = nil
        }
        // Wer im Deckel gewartet hat, kann inzwischen in eine Pause geraten sein.
        if isCoolingDown(key.sourceID) { throw MetadataError.network(nil) }
        do {
            let result = try await fetch()
            consecutiveFailures[key.sourceID] = nil
            return result
        } catch {
            if Self.countsAsNetworkFailure(error) { recordFailure(for: key.sourceID) }
            throw error
        }
    }

    /// Nur Fehler, die auf die Gegenstelle oder den Weg dorthin zeigen, zählen. Ein fehlendes
    /// Secret oder eine unbrauchbare Quelle ist lokal und sagt nichts über die Drosselung.
    private static func countsAsNetworkFailure(_ error: Error) -> Bool {
        guard let metadataError = error as? MetadataError else { return false }
        switch metadataError {
        case .network, .badResponse: return true
        case .missingCredential, .invalidSource: return false
        }
    }

    private func recordFailure(for sourceID: UUID) {
        let count = (consecutiveFailures[sourceID] ?? 0) + 1
        if count >= failureCooldownThreshold {
            consecutiveFailures[sourceID] = nil
            cooldownUntil[sourceID] = now().addingTimeInterval(failureCooldownInterval)
        } else {
            consecutiveFailures[sourceID] = count
        }
    }

    private func isCoolingDown(_ sourceID: UUID) -> Bool {
        guard let until = cooldownUntil[sourceID] else { return false }
        if now() < until { return true }
        cooldownUntil[sourceID] = nil
        return false
    }

    private func acquireSlot(for sourceID: UUID) async {
        if (active[sourceID] ?? 0) < maxConcurrentPerSource {
            active[sourceID, default: 0] += 1
            return
        }
        // Der Platz wird beim Freigeben direkt weitergereicht (Zähler bleibt dabei unverändert).
        await withCheckedContinuation { waiting[sourceID, default: []].append($0) }
    }

    private func releaseSlot(for sourceID: UUID) {
        if var queue = waiting[sourceID], !queue.isEmpty {
            let next = queue.removeFirst()
            waiting[sourceID] = queue.isEmpty ? nil : queue
            next.resume()
            return
        }
        let remaining = (active[sourceID] ?? 1) - 1
        active[sourceID] = remaining > 0 ? remaining : nil
    }
}
