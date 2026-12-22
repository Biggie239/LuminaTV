import Foundation
import Synchronization
import IPTVPresence
@testable import IPTVPresenceLocal

// In-Memory-Netz für den Link (B-860 PR 3b): gekreuzte Kanalpaare, ein Dienstverzeichnis, ein Browser je
// Gerät. Kein Test wartet auf echte Zeit außer kurzen Abfragen (`eventually`).

enum FakeChannelError: Error { case closed }

/// Ein Tor, das der Test von außen öffnet. Es reagiert bewusst nicht auf einen Abbruch.
actor LinkGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

/// Ein Ende eines gekreuzten Paares. `send` landet im Eingang des anderen Endes; `close` schließt beide.
final class FakeChannel: LocalLinkChannel, Sendable {
    private struct State {
        var inbox: [Data] = []
        var waiter: CheckedContinuation<Data, any Error>?
        var closed = false
        var peer: FakeChannel?
        var sentBytes = 0
    }

    private let state = Mutex(State())

    static func makePair() -> (FakeChannel, FakeChannel) {
        let first = FakeChannel()
        let second = FakeChannel()
        first.state.withLock { $0.peer = second }
        second.state.withLock { $0.peer = first }
        return (first, second)
    }

    var isClosed: Bool { state.withLock { $0.closed } }
    var sentBytes: Int { state.withLock { $0.sentBytes } }

    func send(_ data: Data) async throws {
        let peer = state.withLock { state -> FakeChannel? in
            guard !state.closed else { return nil }
            state.sentBytes += data.count
            return state.peer
        }
        guard let peer else { throw FakeChannelError.closed }
        peer.deliver(data)
    }

    private func deliver(_ data: Data) {
        let waiter = state.withLock { state -> CheckedContinuation<Data, any Error>? in
            guard !state.closed else { return nil }
            if let waiter = state.waiter {
                state.waiter = nil
                return waiter
            }
            state.inbox.append(data)
            return nil
        }
        waiter?.resume(returning: data)
    }

    private enum Step {
        case data(Data)
        case fail
        case wait
    }

    func receive() async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
                let step = state.withLock { state -> Step in
                    if !state.inbox.isEmpty { return .data(state.inbox.removeFirst()) }
                    if state.closed || Task.isCancelled { return .fail }
                    state.waiter = continuation
                    return .wait
                }
                switch step {
                case .data(let data): continuation.resume(returning: data)
                case .fail: continuation.resume(throwing: FakeChannelError.closed)
                case .wait: break
                }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<Data, any Error>? in
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume(throwing: CancellationError())
        }
    }

    func close() {
        let (waiter, peer) = state.withLock { state -> (CheckedContinuation<Data, any Error>?, FakeChannel?) in
            guard !state.closed else { return (nil, nil) }
            state.closed = true
            defer {
                state.waiter = nil
                state.peer = nil
            }
            return (state.waiter, state.peer)
        }
        waiter?.resume(throwing: FakeChannelError.closed)
        peer?.close()
    }
}

/// Das gemeinsame „WLAN“: Dienstverzeichnis und Browser aller Geräte.
final class FakeLocalNetwork: Sendable {
    private struct Service {
        let host: Int
        let continuation: AsyncStream<any LocalLinkChannel>.Continuation
    }

    private struct State {
        var nextHost = 0
        var services: [String: Service] = [:]
        var browsers: [Int: Browser] = [:]
    }

    private struct Browser {
        let continuation: AsyncStream<LocalLinkDiscovery>.Continuation
        /// Der Browser überspringt Dienste seines eigenen Geräts (die meisten Tests wollen die Selbstverbindung nicht).
        let hidesOwnServices: Bool
    }

    private let state = Mutex(State())

    func transport(discoversOwnService: Bool = false) -> FakeTransport {
        let host = state.withLock { state -> Int in
            state.nextHost += 1
            return state.nextHost
        }
        return FakeTransport(network: self, host: host, hidesOwnServices: !discoversOwnService)
    }

    fileprivate func publish(_ name: String, host: Int, continuation: AsyncStream<any LocalLinkChannel>.Continuation) {
        let browsers = state.withLock { state -> [AsyncStream<LocalLinkDiscovery>.Continuation] in
            state.services[name] = Service(host: host, continuation: continuation)
            return state.browsers.filter { !($0.value.hidesOwnServices && $0.key == host) }.map(\.value.continuation)
        }
        for browser in browsers { browser.yield(.found(serviceName: name)) }
    }

    fileprivate func unpublish(_ name: String) {
        let browsers = state.withLock { state -> [AsyncStream<LocalLinkDiscovery>.Continuation] in
            state.services[name] = nil
            return state.browsers.values.map(\.continuation)
        }
        for browser in browsers { browser.yield(.lost(serviceName: name)) }
    }

    fileprivate func addBrowser(
        host: Int, continuation: AsyncStream<LocalLinkDiscovery>.Continuation, hidesOwnServices: Bool
    ) {
        let existing = state.withLock { state -> [String] in
            state.browsers[host] = Browser(continuation: continuation, hidesOwnServices: hidesOwnServices)
            return state.services.filter { !(hidesOwnServices && $0.value.host == host) }.map(\.key)
        }
        for name in existing { continuation.yield(.found(serviceName: name)) }
    }

    fileprivate func removeBrowser(host: Int) {
        state.withLock { $0.browsers[host] = nil }
    }

    fileprivate func listener(for name: String) -> AsyncStream<any LocalLinkChannel>.Continuation? {
        state.withLock { $0.services[name]?.continuation }
    }

    func advertisedServiceNames() -> [String] {
        state.withLock { Array($0.services.keys) }
    }
}

final class FakeTransport: LocalLinkTransport, Sendable {
    private struct State {
        var connectAttempts: [String] = []
        var failConnects = false
        var connectGate: LinkGate?
        var browser: AsyncStream<LocalLinkDiscovery>.Continuation?
    }

    private let network: FakeLocalNetwork
    private let host: Int
    private let hidesOwnServices: Bool
    private let state = Mutex(State())

    init(network: FakeLocalNetwork, host: Int, hidesOwnServices: Bool) {
        self.network = network
        self.host = host
        self.hidesOwnServices = hidesOwnServices
    }

    var connectAttempts: [String] { state.withLock { $0.connectAttempts } }
    func attempts(to name: String) -> Int { state.withLock { $0.connectAttempts.filter { $0 == name }.count } }
    /// Hält jeden Verbindungsversuch an, bis das Tor öffnet — auch über einen Abbruch hinweg.
    func setConnectGate(_ gate: LinkGate?) { state.withLock { $0.connectGate = gate } }
    func setFailConnects(_ fail: Bool) { state.withLock { $0.failConnects = fail } }

    /// Schiebt dem Browser dieses Geräts eine Entdeckung unter (etwa `.permissionDenied` oder einen Dienst,
    /// den kein Listener bedient).
    func emit(_ discovery: LocalLinkDiscovery) {
        state.withLock { $0.browser }?.yield(discovery)
    }

    func advertise(serviceName: String) -> AsyncStream<any LocalLinkChannel> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: (any LocalLinkChannel).self, bufferingPolicy: .bufferingOldest(8)
        )
        network.publish(serviceName, host: host, continuation: continuation)
        let network = self.network
        continuation.onTermination = { _ in network.unpublish(serviceName) }
        return stream
    }

    func browse() -> AsyncStream<LocalLinkDiscovery> {
        let (stream, continuation) = AsyncStream.makeStream(of: LocalLinkDiscovery.self)
        state.withLock { $0.browser = continuation }
        network.addBrowser(host: host, continuation: continuation, hidesOwnServices: hidesOwnServices)
        let network = self.network
        let host = self.host
        continuation.onTermination = { _ in network.removeBrowser(host: host) }
        return stream
    }

    func connect(to serviceName: String) async throws -> any LocalLinkChannel {
        let fail = state.withLock { state -> Bool in
            state.connectAttempts.append(serviceName)
            return state.failConnects
        }
        if let gate = state.withLock({ $0.connectGate }) { await gate.wait() }
        guard !fail, let listener = network.listener(for: serviceName) else { throw FakeChannelError.closed }
        let (initiatorEnd, listenerEnd) = FakeChannel.makePair()
        // Wie ein echter Listener: Was nicht mehr in die Warteschlange (8) passt, wird abgewiesen.
        if case .dropped = listener.yield(listenerEnd) { listenerEnd.close() }
        return initiatorEnd
    }
}
