import Foundation
import Network
import Synchronization
import Testing
@testable import IPTVPlayer_iOS
import IPTVPresence

/// B-860 PR 3b: Der echte `NWConnection`-Kanal des Präsenz-Links, über Loopback (kein Bonjour, keine
/// Berechtigung nötig). Belegt die Zusagen, auf die sich der Handschlag-Automat verlässt: Bytes in beide
/// Richtungen, `receive` wirft nach `close()` und bei Ende des Gegenübers, ein abgebrochenes Warten kehrt mit
/// einem Fehler zurück, und ein einzelner Lesevorgang liefert nie mehr als einen Rahmen plus Kopf.
///
/// Namensliste:
///   aLoopbackChannelCarriesBytesBothWays
///   receiveThrowsAfterCloseAndWhenThePeerCloses
///   cancellingAWaitingReceiveThrows
///   oneReceiveNeverReturnsMoreThanOneFramePlusHeader
@Suite(.serialized) struct NetworkLinkChannelHostedTests {
    private static let queue = DispatchQueue(label: "de.lokalwerk.iptv.local-link.tests")

    private final class Once: Sendable {
        private let fired = Mutex(false)
        func claim() -> Bool { fired.withLock { current in
            defer { current = true }
            return !current
        } }
    }

    /// Ein verbundenes Kanalpaar über Loopback. Der Listener bleibt im Rückgabewert am Leben.
    private struct Pair {
        let client: NetworkLinkChannel
        let server: NetworkLinkChannel
        let listener: NWListener
    }

    private func makePair() async throws -> Pair {
        let listener = try NWListener(using: .tcp, on: .any)
        let (accepted, acceptedContinuation) = AsyncStream.makeStream(of: NWConnection.self)
        listener.newConnectionHandler = { acceptedContinuation.yield($0) }
        let ready = Once()
        let port: NWEndpoint.Port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if ready.claim(), let port = listener.port { continuation.resume(returning: port) }
                case .failed(let error):
                    if ready.claim() { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.start(queue: Self.queue)
        }
        let client = NetworkLinkChannel(connection: NWConnection(host: "127.0.0.1", port: port, using: .tcp))
        client.start(on: Self.queue)
        var iterator = accepted.makeAsyncIterator()
        let incoming = try #require(await iterator.next())
        let server = NetworkLinkChannel(connection: incoming)
        server.start(on: Self.queue)
        return Pair(client: client, server: server, listener: listener)
    }

    @Test func aLoopbackChannelCarriesBytesBothWays() async throws {
        let pair = try await makePair()
        let (client, server, listener) = (pair.client, pair.server, pair.listener)
        defer { client.close(); server.close(); listener.cancel() }

        try await client.send(Data("hin".utf8))
        #expect(try await server.receive() == Data("hin".utf8))
        try await server.send(Data("zurück".utf8))
        #expect(try await client.receive() == Data("zurück".utf8))
    }

    @Test func receiveThrowsAfterCloseAndWhenThePeerCloses() async throws {
        let pair = try await makePair()
        let (client, server, listener) = (pair.client, pair.server, pair.listener)
        defer { listener.cancel() }

        // Der eigene Abbau: Danach wirft sowohl `receive` als auch `send`.
        client.close()
        await #expect(throws: (any Error).self) { _ = try await client.receive() }
        await #expect(throws: (any Error).self) { try await client.send(Data([1])) }

        // Das Gegenüber sieht das Ende des Stroms als Fehler, nicht als leeren Erfolg.
        await #expect(throws: (any Error).self) { _ = try await server.receive() }
        server.close()
    }

    @Test func cancellingAWaitingReceiveThrows() async throws {
        let pair = try await makePair()
        let (client, server, listener) = (pair.client, pair.server, pair.listener)
        defer { client.close(); server.close(); listener.cancel() }

        let waiting = Task { try await server.receive() }
        // Das Warten steht, sobald nichts ankommt; ein kurzer Anlauf genügt, der Abbruch wirkt auch davor.
        for _ in 0..<50 { await Task.yield() }
        waiting.cancel()
        await #expect(throws: (any Error).self) { _ = try await waiting.value }
        #expect(server.isClosed)
    }

    @Test func oneReceiveNeverReturnsMoreThanOneFramePlusHeader() async throws {
        let pair = try await makePair()
        let (client, server, listener) = (pair.client, pair.server, pair.listener)
        defer { client.close(); server.close(); listener.cancel() }

        let big = Data(repeating: 0x42, count: NetworkLinkChannel.maximumReceiveLength * 2)
        try await client.send(big)
        let first = try await server.receive()
        #expect(first.count <= PresenceFraming.maxFrameLength + PresenceFraming.headerLength)
        #expect(!first.isEmpty)
    }
}
