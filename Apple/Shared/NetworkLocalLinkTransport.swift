import Foundation
import Network
import Synchronization
import IPTVPresence
import IPTVPresenceLocal

// Der echte Netz-Transport des Präsenz-Links (B-860 PR 3b): `NWListener`/`NWBrowser`/`NWConnection` hinter den
// Ports aus `IPTVPresenceLocal`. Der Handschlag-Automat dort bleibt netzfrei und paket-getestet; diese Datei ist
// dünn und enthält keine Protokollregeln. **Keine Protokolle** mit Dienstnamen, Gerätenamen oder Adressen.

enum NetworkLinkError: Error {
    case closed
    case policyDenied
    case failed
}

/// Ein `NWConnection` als `LocalLinkChannel`.
///
/// - `receive` liest höchstens 64 KiB + 4 Byte je Aufruf (ein Rahmen plus Kopf) — nie mehr, als der Link in einem
///   Rahmen zulässt.
/// - Nach `close()` und bei Abbruch des wartenden Tasks wirft `receive()`; ein abgebrochenes Warten schließt den
///   Kanal (der Link behandelt Abbruch ohnehin als Ende der Verbindung).
/// - **`cancel()` erreicht den `NWConnection` nie vor `start()`** (B-896). Ein Abbruch vor dem Start lässt sich durch
///   ein späteres `start()` + `cancel()` nicht heilen: Liegt zwischen dem ersten `cancel()` und `start()` auch nur eine
///   kurze Lücke (gemessen ab ~50 µs), bleibt der `NWConnection` dauerhaft im Zustand „setup“ und wird nie `.cancelled`;
///   ohne Lücke gelingt es meist — darum fiel es nur unter Last auf. Ein `close()` vor dem Start merkt sich deshalb nur
///   den Abschluss; der Start holt den Abbruch unmittelbar nach `start()` nach.
final class NetworkLinkChannel: LocalLinkChannel, Sendable {
    static let maximumReceiveLength = PresenceFraming.maxFrameLength + PresenceFraming.headerLength

    /// `started` wird erst gesetzt, nachdem `start()` zurückgekehrt ist. Wer `closed` setzt und `started` noch falsch
    /// sieht, überlässt den Abbruch dem Start; wer startet und danach `closed` sieht, bricht selbst ab. So bekommt jeder
    /// geschlossene, gestartete Kanal genau nach dem Start sein `cancel()`, ohne einen Netzaufruf unter der Sperre.
    private struct Lifecycle {
        var started = false
        var closed = false
    }

    private let connection: NWConnection
    private let lifecycle = Mutex(Lifecycle())

    init(connection: NWConnection) {
        self.connection = connection
    }

    var isClosed: Bool { lifecycle.withLock { $0.closed } }

    /// Startet die Verbindung (angenommene Verbindungen). Ein Fehler oder Abbruch markiert den Kanal als zu.
    func start(on queue: DispatchQueue) {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.markClosed()
            default: break
            }
        }
        startConnection(on: queue)
    }

    /// Startet den `NWConnection` und holt einen schon angeforderten Abbruch nach. Gibt zurück, ob der Kanal beim Start
    /// bereits geschlossen war.
    @discardableResult
    private func startConnection(on queue: DispatchQueue) -> Bool {
        connection.start(queue: queue)
        let closedBeforeStart = lifecycle.withLock { state -> Bool in
            state.started = true
            return state.closed
        }
        if closedBeforeStart { connection.cancel() }
        return closedBeforeStart
    }

    /// Startet die Verbindung und wartet auf `.ready`. `.waiting` gilt als Fehler (der Link versucht es später selbst
    /// wieder), ebenso `.failed` und `.cancelled`. Ein Abbruch des Tasks schließt den Kanal. **Der Aufrufer schließt den
    /// Kanal bei jedem geworfenen Fehler.**
    func waitUntilReady(on queue: DispatchQueue) async throws {
        let gate = OneShot()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                gate.arm(continuation)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: gate.finish(.success(()))
                    case .failed(let error): gate.finish(.failure(error))
                    case .waiting: gate.finish(.failure(NetworkLinkError.failed))
                    case .cancelled: gate.finish(.failure(NetworkLinkError.closed))
                    default: break
                    }
                }
                // Schon vor dem Start geschlossen (der Task war abgebrochen, bevor er lief): Der Start bricht sofort ab;
                // das Warten endet hier, ohne auf die Zustandsmeldung angewiesen zu sein.
                if startConnection(on: queue) {
                    gate.finish(.failure(NetworkLinkError.closed))
                }
            }
        } onCancel: {
            close()
        }
    }

    /// Übernimmt eine schon bereite Verbindung (ausgehende Verbindungen).
    func adoptReadyConnection() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.markClosed()
            default: break
            }
        }
    }

    private func markClosed() { lifecycle.withLock { $0.closed = true } }

    func send(_ data: Data) async throws {
        guard !isClosed else { throw NetworkLinkError.closed }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    func receive() async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
                guard !isClosed else {
                    continuation.resume(throwing: NetworkLinkError.closed)
                    return
                }
                connection.receive(
                    minimumIncompleteLength: 1, maximumLength: Self.maximumReceiveLength
                ) { data, _, _, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else {
                        // Ende des Stroms (oder leerer Block ohne Fehler): für den Link dasselbe.
                        continuation.resume(throwing: NetworkLinkError.closed)
                    }
                }
            }
        } onCancel: {
            close()
        }
    }

    /// Vor dem Start nur vormerken (siehe Typ-Doku), danach sofort abbrechen.
    func close() {
        let started = lifecycle.withLock { state -> Bool in
            state.closed = true
            return state.started
        }
        if started { connection.cancel() }
    }
}

/// Einmaliges Aufwecken einer Fortsetzung aus mehreren Zustandsmeldungen.
private final class OneShot: Sendable {
    private let continuation = Mutex<CheckedContinuation<Void, any Error>?>(nil)

    func arm(_ continuation: CheckedContinuation<Void, any Error>) {
        self.continuation.withLock { $0 = continuation }
    }

    func finish(_ result: Result<Void, any Error>) {
        let pending = continuation.withLock { current -> CheckedContinuation<Void, any Error>? in
            defer { current = nil }
            return current
        }
        pending?.resume(with: result)
    }
}

/// Bonjour-Listener und -Browser (`_luminatvsync._tcp`) plus ausgehende Verbindungen.
struct NetworkLocalLinkTransport: LocalLinkTransport {
    /// Baut die ausgehende Verbindung zu einem entdeckten Dienst. Eigene Naht, damit die Tests den Bau (und damit
    /// den Abbruch jedes fehlgeschlagenen Versuchs) beobachten und auf Loopback umlenken können.
    let makeConnection: @Sendable (NWEndpoint) -> NWConnection

    init(
        makeConnection: @escaping @Sendable (NWEndpoint) -> NWConnection = {
            NWConnection(to: $0, using: NetworkLocalLinkTransport.parameters())
        }
    ) {
        self.makeConnection = makeConnection
    }

    private static let queue = DispatchQueue(label: "de.lokalwerk.iptv.local-link")

    /// `kDNSServiceErr_PolicyDenied`: „Lokales Netzwerk“ wurde verweigert.
    static let policyDeniedCode: Int32 = -65570

    static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        tcp.connectionTimeout = 5
        return NWParameters(tls: nil, tcp: tcp)
    }

    func advertise(serviceName: String) -> AsyncStream<any LocalLinkChannel> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: (any LocalLinkChannel).self, bufferingPolicy: .bufferingOldest(8)
        )
        guard let listener = try? NWListener(using: Self.parameters()) else {
            continuation.finish()
            return stream
        }
        listener.service = NWListener.Service(name: serviceName, type: LocalLinkProtocol.bonjourServiceType)
        listener.newConnectionHandler = { connection in
            let channel = NetworkLinkChannel(connection: connection)
            channel.start(on: Self.queue)
            // Was nicht mehr in die Warteschlange passt, wird abgewiesen.
            if case .dropped = continuation.yield(channel) { channel.close() }
        }
        listener.stateUpdateHandler = { state in
            if case .failed = state { continuation.finish() }
        }
        continuation.onTermination = { _ in listener.cancel() }
        listener.start(queue: Self.queue)
        return stream
    }

    func browse() -> AsyncStream<LocalLinkDiscovery> {
        let (stream, continuation) = AsyncStream.makeStream(of: LocalLinkDiscovery.self)
        let browser = NWBrowser(
            for: .bonjour(type: LocalLinkProtocol.bonjourServiceType, domain: nil), using: Self.parameters()
        )
        browser.browseResultsChangedHandler = { _, changes in
            for change in changes {
                switch change {
                case .added(let result):
                    if case .service(let name, _, _, _) = result.endpoint { continuation.yield(.found(serviceName: name)) }
                case .removed(let result):
                    if case .service(let name, _, _, _) = result.endpoint { continuation.yield(.lost(serviceName: name)) }
                default:
                    break
                }
            }
        }
        browser.stateUpdateHandler = { state in
            switch state {
            case .waiting(let error):
                // Verweigert: nur der Browser endet; der Listener läuft weiter. Nichts wird gemerkt — iOS fragt
                // ohnehin nie erneut, eine spätere Freigabe in den Einstellungen wirkt beim nächsten Vordergrund.
                if case .dns(let code) = error, code == Self.policyDeniedCode {
                    continuation.yield(.permissionDenied)
                    continuation.finish()
                }
            case .failed:
                continuation.finish()
            default:
                break
            }
        }
        continuation.onTermination = { _ in browser.cancel() }
        browser.start(queue: Self.queue)
        return stream
    }

    /// **Besitzübergang:** Bis `.ready` gehört die Verbindung diesem Versuch und wird bei **jedem** erfolglosen Ausgang
    /// geschlossen (`cancel()`) — `.waiting` (nicht terminal, `NWConnection` würde von selbst neu ansetzen und liefe
    /// außerhalb von Deckeln und Besitz weiter), `.failed`, Abbruch des Tasks und jeder geworfene Fehler. Erst nach
    /// `.ready` geht sie an den Link; der Kanal wird nur dann zurückgegeben.
    func connect(to serviceName: String) async throws -> any LocalLinkChannel {
        let endpoint = NWEndpoint.service(
            name: serviceName, type: LocalLinkProtocol.bonjourServiceType, domain: "local", interface: nil
        )
        let channel = NetworkLinkChannel(connection: makeConnection(endpoint))
        do {
            try await channel.waitUntilReady(on: Self.queue)
        } catch {
            channel.close()
            throw error
        }
        channel.adoptReadyConnection()
        return channel
    }
}
