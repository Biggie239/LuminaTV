import Foundation
import Network
import os
import Testing
@testable import IPTVPlayer_iOS
import IPTVPresenceLocal

/// B-860 PR 3b: Jeder erfolglose Ausgang von `NetworkLocalLinkTransport.connect` endet mit
/// `cancel()` am `NWConnection`; erst nach `.ready` geht die Verbindung an den Link.
///
/// **Gewählt: die Fabrik-Naht (`makeConnection`) plus Loopback gegen einen nicht lauschenden Port.** Die Naht lässt
/// den Test die tatsächlich gebauten `NWConnection`-Objekte einsammeln und deren Zustand lesen (`.cancelled`); Loopback
/// gegen einen geschlossenen Port ergibt ohne Bonjour und ohne Berechtigung einen echten, nicht-erfolgreichen
/// Verbindungsversuch (`.waiting`/`.failed` je nach System). Ein reiner Fake-`NWConnection` gäbe es nicht — der Test
/// liefe dann an `connect` vorbei. Die Tests durchlaufen den echten `connect`.
///
/// Namensliste:
///   aRefusedAttemptThrowsAndCancelsItsConnection
///   cancellingTheTaskCancelsTheConnection
///   aChannelClosedBeforeItStartsEndsCancelled
///   repeatedFailedAttemptsLeaveNoLiveConnectionBehind
///   aSuccessfulAttemptHandsTheLiveConnectionToTheChannel
///   aListenerThatNeverReportsReadyReturnsAtTheDeadlineAndIsReleased
///   aListenerCancelledBeforeReadyEndsTheWaitWithAnError
@Suite(.serialized) struct LinkTransportConnectHostedTests {
    private static let queue = DispatchQueue(label: "de.lokalwerk.iptv.local-link.connect-tests")

    /// Sammelt die Verbindungen, die die Naht baut.
    private final class Built: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<[NWConnection]>(initialState: [])
        var connections: [NWConnection] { lock.withLock { $0 } }
        func add(_ connection: NWConnection) { lock.withLock { $0.append(connection) } }
    }

    private func transport(toPort port: NWEndpoint.Port, built: Built) -> NetworkLocalLinkTransport {
        NetworkLocalLinkTransport(makeConnection: { _ in
            let connection = NWConnection(
                host: "127.0.0.1", port: port, using: NetworkLocalLinkTransport.parameters()
            )
            built.add(connection)
            return connection
        })
    }

    /// Ein Loopback-Port, der abgewiesen wird: Port 1 (tcpmux). Er liegt im privilegierten Bereich — das System vergibt
    /// ihn nie dynamisch, und ein unprivilegierter Test-Prozess (oder ein anderer Test) kann dort nicht lauschen. Damit ist
    /// der Endpunkt gegen Port-Wiedervergabe gesichert, ohne vom Zustand eines eben freigegebenen Listeners abzuhängen.
    /// (Ein gebundener, nicht lauschender Socket wurde probiert: Auf diesem System verwirft er die Verbindung stumm, der
    /// Versuch läuft dann bis zum Verbindungs-Timeout und macht die Suite 30 s langsam.)
    private var refusedPort: NWEndpoint.Port { NWEndpoint.Port(rawValue: 1)! }

    /// Bricht nach `seconds` mit einem Fehler ab, statt unbegrenzt zu warten (Listener-Ready, Connect).
    struct DeadlineError: Error {}

    private func withDeadline<T: Sendable>(
        _ seconds: Double = 5, _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw DeadlineError()
            }
            let first = try await group.next()
            group.cancelAll()
            return try #require(first)
        }
    }

    /// Startet einen echten Listener und wartet auf `.ready` — begrenzt durch die Frist des Aufrufers.
    private func readyListener() async throws -> (NWListener, NWEndpoint.Port) {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { $0.start(queue: Self.queue) }
        let queue = Self.queue
        let port = try await ListenerReadiness.await(
            start: { onState in
                listener.stateUpdateHandler = { onState($0) }
                listener.start(queue: queue)
            },
            cancel: { listener.cancel() },
            port: { listener.port }
        )
        return (listener, port)
    }

    private func isCancelled(_ connection: NWConnection) -> Bool {
        if case .cancelled = connection.state { return true }
        return false
    }

    private func waitUntilCancelled(_ connections: [NWConnection]) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if connections.allSatisfy(isCancelled) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func aRefusedAttemptThrowsAndCancelsItsConnection() async throws {
        let built = Built()
        let transport = transport(toPort: refusedPort, built: built)

        await #expect(throws: (any Error).self) { _ = try await self.withDeadline { try await transport.connect(to: "dienst") } }

        #expect(built.connections.count == 1)
        #expect(await waitUntilCancelled(built.connections), "Der gescheiterte Versuch muss `cancel()` bekommen.")
    }

    @Test func cancellingTheTaskCancelsTheConnection() async throws {
        let built = Built()
        let transport = transport(toPort: refusedPort, built: built)

        let attempt = Task { try await transport.connect(to: "dienst") }
        attempt.cancel()
        await #expect(throws: (any Error).self) { _ = try await attempt.value }

        #expect(built.connections.count == 1)
        #expect(await waitUntilCancelled(built.connections))
    }

    /// B-896: Läuft der Task erst nach `cancel()` an (der Regelfall bei `Task { }` mit sofortigem Abbruch), ist der Kanal
    /// schon vor dem Start geschlossen. Vor der Reparatur ging dann `cancel()` vor `start()` an den `NWConnection`; lag
    /// zwischen beiden auch nur eine kurze Lücke (gemessen ab ~50 µs, unter Last im Test der Fall), blieb er **immer**
    /// dauerhaft in „setup“ und wurde nie `.cancelled`. Die Lücke ist hier ausdrücklich gesetzt — sie ist der Auslöser,
    /// keine Frist —, damit der Test den Fehler deterministisch trifft statt nur unter Last.
    @Test func aChannelClosedBeforeItStartsEndsCancelled() async throws {
        let connection = NWConnection(host: "127.0.0.1", port: refusedPort, using: NetworkLocalLinkTransport.parameters())
        let channel = NetworkLinkChannel(connection: connection)

        channel.close()
        try await Task.sleep(for: .milliseconds(20))
        await #expect(throws: NetworkLinkError.self) { try await channel.waitUntilReady(on: Self.queue) }

        #expect(await waitUntilCancelled([connection]), "Zustand nach dem Start: \(connection.state)")
    }

    @Test func repeatedFailedAttemptsLeaveNoLiveConnectionBehind() async throws {
        let built = Built()
        let transport = transport(toPort: refusedPort, built: built)

        for _ in 0..<5 {
            await #expect(throws: (any Error).self) { _ = try await self.withDeadline { try await transport.connect(to: "dienst") } }
        }

        // Jeder Versuch hat seine eigene Verbindung gebaut — und jede wurde abgebrochen, keine blieb übrig.
        #expect(built.connections.count == 5)
        #expect(await waitUntilCancelled(built.connections))
    }

    /// Bleiben `.ready` und `.failed` aus, muss die Hilfe nach der Frist **tatsächlich** zurückkehren (nicht nur das Kind
    /// der Task-Gruppe abgebrochen werden) und den Listener freigeben: Abbruch beendet Listener und Continuation über
    /// einen einmaligen Abschluss.
    @Test func aListenerThatNeverReportsReadyReturnsAtTheDeadlineAndIsReleased() async throws {
        let cancels = OSAllocatedUnfairLock<Int>(initialState: 0)
        let started = ContinuousClock.now

        await #expect(throws: DeadlineError.self) {
            _ = try await self.withDeadline(0.2) {
                try await ListenerReadiness.await(
                    start: { _ in /* meldet nie einen Zustand */ },
                    cancel: { cancels.withLock { $0 += 1 } },
                    port: { nil }
                )
            }
        }

        #expect(ContinuousClock.now - started < .seconds(3), "Die Frist hat tatsächlich zurückgebracht.")
        #expect(cancels.withLock { $0 } == 1, "Der Listener wurde genau einmal freigegeben.")
    }

    @Test func aListenerCancelledBeforeReadyEndsTheWaitWithAnError() async throws {
        let cancels = OSAllocatedUnfairLock<Int>(initialState: 0)

        await #expect(throws: (any Error).self) {
            _ = try await ListenerReadiness.await(
                start: { onState in onState(.cancelled) },
                cancel: { cancels.withLock { $0 += 1 } },
                port: { nil }
            )
        }
    }

    @Test func aSuccessfulAttemptHandsTheLiveConnectionToTheChannel() async throws {
        let (listener, port) = try await readyListener()
        defer { listener.cancel() }
        let built = Built()
        let transport = transport(toPort: port, built: built)

        let channel = try await withDeadline { try await transport.connect(to: "dienst") }

        let connection = try #require(built.connections.first)
        #expect(!isCancelled(connection), "Nach `.ready` gehört die Verbindung dem Link, nicht dem Versuch.")
        channel.close()
        #expect(await waitUntilCancelled([connection]))
    }
}

/// Wartet auf den Zustand `.ready` eines Listeners — als Naht (Closures), damit sich ein Listener, der nie etwas meldet,
/// ohne echtes Netz nachstellen lässt.
///
/// **Ein einmaliger Abschluss für alles:** `.ready`, `.failed`, `.cancelled` und der Abbruch des Tasks beenden dieselbe
/// Continuation genau einmal. Der Abbruch bricht außerdem den Listener ab (Freigabe). Ein Abschluss vor dem Anmelden der
/// Continuation (Abbruch kommt zuerst) wird gemerkt und beim Anmelden nachgeholt — sonst hinge die Continuation.
enum ListenerReadiness {
    static func `await`(
        start: @escaping @Sendable (_ onState: @escaping @Sendable (NWListener.State) -> Void) -> Void,
        cancel: @escaping @Sendable () -> Void,
        port: @escaping @Sendable () -> NWEndpoint.Port?
    ) async throws -> NWEndpoint.Port {
        let completion = ListenerCompletion()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion.arm(continuation)
                start { state in
                    switch state {
                    case .ready:
                        if let port = port() { completion.finish(.success(port)) }
                    case .failed(let error):
                        completion.finish(.failure(error))
                    case .cancelled:
                        completion.finish(.failure(CancellationError()))
                    default:
                        break
                    }
                }
            }
        } onCancel: {
            cancel()
            completion.finish(.failure(CancellationError()))
        }
    }
}

/// Der einmalige Abschluss von `ListenerReadiness`.
private struct ListenerCompletionState {
    var continuation: CheckedContinuation<NWEndpoint.Port, any Error>?
    var result: Result<NWEndpoint.Port, any Error>?
    var done = false
}

private final class ListenerCompletion: Sendable {
    private let state = OSAllocatedUnfairLock<ListenerCompletionState>(initialState: ListenerCompletionState())

    func arm(_ continuation: CheckedContinuation<NWEndpoint.Port, any Error>) {
        let ready = state.withLock { state -> Result<NWEndpoint.Port, any Error>? in
            if let result = state.result { return result }
            state.continuation = continuation
            return nil
        }
        if let ready { continuation.resume(with: ready) }
    }

    func finish(_ result: Result<NWEndpoint.Port, any Error>) {
        let pending = state.withLock { state -> CheckedContinuation<NWEndpoint.Port, any Error>? in
            guard !state.done else { return nil }
            state.done = true
            guard let continuation = state.continuation else {
                state.result = result
                return nil
            }
            state.continuation = nil
            return continuation
        }
        pending?.resume(with: result)
    }
}
