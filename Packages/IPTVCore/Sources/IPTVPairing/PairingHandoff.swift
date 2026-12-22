import Foundation

/// B-953: **Freigabe der Übergabe des versiegelten Frames.** `permits` läuft auf dem Hauptakteur im
/// **selben synchronen Schritt** wie die Einreichung beim Transport (`PairingChannel.submit`). Eine Sperre auf dem
/// Hauptakteur (Jugendschutz im Hintergrund) liegt damit entweder ganz davor (kein Versand, Ablehnung an die Gegenseite)
/// oder danach (Frame bereits eingereicht). Pflichtangabe an beiden Sender-Einstiegen, nie eine stille Vorgabe.
public struct PairingHandoffGate: Sendable {
    let permits: @MainActor @Sendable () -> Bool

    public init(_ permits: @escaping @MainActor @Sendable () -> Bool) {
        self.permits = permits
    }

    /// Ohne Schutzgrenze: nur für Aufrufer ohne Jugendschutz und für Tests, immer ausdrücklich gewählt.
    public static let unrestricted = PairingHandoffGate { true }
}

/// Abschluss einer beim Transport eingereichten Sendung (`PairingChannel.submit`). `finish` darf vor oder nach `wait`
/// kommen und wirkt genau einmal.
public final class PairingSendCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Void, Error>?
    private var continuation: CheckedContinuation<Void, Error>?

    public init() {}

    public func finish(_ error: Error?) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        let outcome: Result<Void, Error> = error.map { .failure($0) } ?? .success(())
        result = outcome
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(with: outcome)
    }

    public func wait() async throws {
        try await withCheckedThrowingContinuation { (waiting: CheckedContinuation<Void, Error>) in
            lock.lock()
            if let result {
                lock.unlock()
                waiting.resume(with: result)
                return
            }
            continuation = waiting
            lock.unlock()
        }
    }
}

extension PairingChannel {
    /// Vorgabe für Kanäle ohne synchrone Einreichung (Test-Fakes): reicht über `send` ein. `NetworkPairingTransport`
    /// überschreibt das mit einer synchronen Einreichung bei `NWConnection`.
    public func submit(_ data: Data) throws -> PairingSendCompletion {
        let completion = PairingSendCompletion()
        Task {
            do {
                try await send(data)
                completion.finish(nil)
            } catch {
                completion.finish(error)
            }
        }
        return completion
    }
}

extension SenderCoordinator {
    /// Prüft die Freigabe und reicht den Frame im selben Schritt auf dem Hauptakteur ein; wartet danach auf den Abschluss.
    /// `false`: nicht freigegeben, die Gegenseite bekommt eine Ablehnung (best effort). Sendefehler werfen wie bisher.
    static func handOff(
        _ frame: Data, info: QRHandshakeInfo, channel: any PairingChannel, gate: PairingHandoffGate
    ) async throws -> Bool {
        let submission = try await MainActor.run { () throws -> PairingSendCompletion? in
            guard gate.permits() else { return nil }
            return try channel.submit(frame)
        }
        guard let submission else {
            await sendDeclined(info: info, channel: channel)
            return false
        }
        try await withTaskCancellationHandler {
            try await submission.wait()
        } onCancel: {
            channel.close()
        }
        return true
    }
}
