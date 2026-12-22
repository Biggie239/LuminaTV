import Foundation
import Network

/// `PairingChannel`-Wrapper um eine verbundene `NWConnection`. TCP kennt keine Nachrichtengrenzen —
/// `receiveMessage` ist dafür FALSCH (K4, das ist ein UDP/Message-Framework-API). Stattdessen ein
/// exaktes Lese-Protokoll: erst GENAU 4 Bytes (Längenpräfix), dann GENAU N Bytes (Body), geschnitten
/// über `LengthPrefixFraming`. `send`/`receive` laufen in `withTaskCancellationHandler` (K4) — bricht
/// der konsumierende Task ab (z. B. `ReceiverCoordinator`s Deadline-Race, Task 5), muss die
/// `NWConnection` sofort mit abgebaut werden, sonst hängt sie offen weiter.
///
/// **W4-Fix:** der reine `onCancel`-Abbau deckte nur den ABGEBROCHENEN Pfad ab — auf dem Happy Path
/// (Nachrichten erfolgreich ausgetauscht, `negotiate`/`SenderCoordinator.run` kehren normal zurück)
/// wurde die `NWConnection` nie geschlossen. `close()` (Teil von `PairingChannel`, W4) gibt
/// Aufrufern einen expliziten, deterministischen Abbaupunkt (`defer` in `ReceiverCoordinator`/
/// `SenderCoordinator`); `deinit` bleibt als LETZTE Absicherung, falls ein Aufrufer `close()` doch
/// vergisst — beide rufen `connection.cancel()`, das laut `Network`-Framework mehrfach aufrufbar ist.
///
/// **B-520:** `onClose(_:)` liefert dem `YieldedChannelTracker` einen
/// Removal-Zeitpunkt — der Tracker hielt bisher JEDEN je akzeptierten Kanal für die gesamte Dauer
/// des Kopplungsfensters (`PairingProtocol.sessionDuration`) fest, weil nichts ihn nach
/// Verhandlungsende (`ReceiverCoordinator`s
/// `defer { channel.close() }`) wieder entfernte. Der Handler feuert GENAU EINMAL, exklusiv über
/// `close()` ODER `deinit` (Sicherung) — nie beide, `didClose` verhindert das doppelte Auslösen.
final class NWConnectionPairingChannel: PairingChannel, @unchecked Sendable {
    private let connection: NWConnection
    private let closeLock = NSLock()
    private var closeHandlers: [() -> Void] = []
    private var didClose = false

    init(connection: NWConnection) { self.connection = connection }

    deinit {
        connection.cancel()
        fireCloseHandlers()
    }

    /// Registriert einen Callback, der GENAU EINMAL beim Schließen dieses Kanals aufgerufen wird —
    /// ist der Kanal beim Aufruf bereits geschlossen, feuert der Handler synchron und sofort (Race
    /// zwischen Tracking und Close, s. `YieldedChannelTracker.track`). Threadsicher über `closeLock`;
    /// der Handler selbst läuft NIE unter Lock, um Reentrancy-Deadlocks mit dem Tracker auszuschließen.
    func onClose(_ handler: @escaping () -> Void) {
        closeLock.lock()
        guard !didClose else {
            closeLock.unlock()
            handler()
            return
        }
        closeHandlers.append(handler)
        closeLock.unlock()
    }

    func close() {
        connection.cancel()
        fireCloseHandlers()
    }

    /// Feuert alle registrierten `onClose`-Callbacks genau einmal — gemeinsamer Pfad für `close()`
    /// und `deinit`, damit ein Aufrufer, der `close()` vergisst, den Tracker trotzdem nicht für immer
    /// belegt, ohne bei normalem Ablauf doppelt auszulösen.
    private func fireCloseHandlers() {
        closeLock.lock()
        guard !didClose else {
            closeLock.unlock()
            return
        }
        didClose = true
        let handlers = closeHandlers
        closeHandlers = []
        closeLock.unlock()
        handlers.forEach { $0() }
    }

    /// B-953: synchrone Einreichung bei `NWConnection` (für `SenderCoordinator.handOff`, Freigabe im selben Schritt).
    func submit(_ data: Data) throws -> PairingSendCompletion {
        let framed = try LengthPrefixFraming.frame(data)
        let completion = PairingSendCompletion()
        connection.send(content: framed, completion: .contentProcessed { error in completion.finish(error) })
        return completion
    }

    func send(_ data: Data) async throws {
        // Frame-Härtung: `frame(_:)` wirft jetzt selbst bei Überschreitung von
        // `maxFrameLength`, statt eine ungültige Länge stillschweigend zu erzeugen.
        let framed = try LengthPrefixFraming.frame(data)
        // Toolchain-Abweichung: ohne den expliziten `CheckedContinuation<Void, Error>`-Typ bricht der
        // aktuelle Compiler hier mit einem internen "failed to produce diagnostic"-Fehler ab (isoliert
        // reproduziert, s. Task-6-Report) — mit `Data`-Rückgabe (wie in `receive()`) tritt das nicht auf.
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: framed, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
            }
        } onCancel: {
            connection.cancel()
        }
    }

    func receive() async throws -> Data {
        try await withTaskCancellationHandler {
            let lengthBytes = try await receiveExactly(4)
            let length = LengthPrefixFraming.decodeLength(lengthBytes)
            // K4: prüft sowohl Ober- ALS AUCH Untergrenze — vier Null-Bytes von irgendeinem
            // LAN-Gerät (unauthentifiziert vor der Verschlüsselung) dürfen nicht bis zu
            // `receiveExactly(0)` durchlaufen (s. `LengthPrefixFraming.validate` Doku).
            try LengthPrefixFraming.validate(length: length)
            return try await receiveExactly(Int(length))
        } onCancel: {
            connection.cancel()
        }
    }

    private func receiveExactly(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, data.count == count {
                    continuation.resume(returning: data)
                } else {
                    // Verbindung zu, bevor genug Bytes ankamen.
                    continuation.resume(throwing: PairingTransportError.notFound)
                }
            }
        }
    }
}

/// TV-Rolle: bewirbt einen Bonjour-Dienst und liefert JEDE eingehende Verbindung in den Strom (K3) —
/// eine einzelne fehlerhafte/böswillige Verbindung darf die Sitzung nicht beenden, das entscheidet
/// erst `ReceiverCoordinator`.
public struct NetworkPairingAdvertiser: PairingAdvertiser, Sendable {
    /// **Sicherheits-Audit:** Obergrenze für NICHT vom `ReceiverCoordinator` konsumierte,
    /// aber bereits angenommene Verbindungen. Bewusst UNABHÄNGIG von dessen
    /// `maxConcurrentConnections` (Default 6) gewählt — dieser Typ kennt dessen Konfiguration nicht
    /// (eigenes Protokoll, `PairingAdvertiser`, keine Kopplung) — aber komfortabel darüber, damit der
    /// Normalfall (ein iPhone, ggf. ein paar harmlose parallele LAN-Verbindungsversuche) nie
    /// betroffen ist: der Event-Loop in `ReceiverCoordinator.negotiateConcurrently` hält ohnehin nie
    /// mehr als `maxConcurrentConnections` aktive Verhandlungen plus GENAU eine geparkte Verbindung
    /// gleichzeitig aus dem Strom — nur ein LAN-Peer, der DEUTLICH mehr Sockets gleichzeitig öffnet,
    /// als der Empfänger je verarbeiten könnte, trifft auf diese Grenze.
    private static let maxBufferedConnections = 8

    public init() {}

    public func advertise(serviceName: String) async throws -> AsyncThrowingStream<any PairingChannel, Error> {
        let listener = try NWListener(using: .tcp)
        listener.service = NWListener.Service(name: serviceName, type: PairingProtocol.bonjourServiceType)
        let yielded = YieldedChannelTracker()

        // Sicherheits-Audit: vorher puffert `AsyncThrowingStream` per Default UNBEGRENZT —
        // öffnet ein LAN-Peer viele Sockets, während der `ReceiverCoordinator` bereits
        // `maxConcurrentConnections` gefüllt hat (und deshalb keinen neuen Acceptor mehr startet,
        // s. dort), akzeptiert dieser Advertiser trotzdem JEDE weitere `NWConnection`, trackt sie und
        // yieldet sie unbegrenzt in den Stream-Puffer — alle überzähligen Verbindungen blieben bis
        // Timeout/`onTermination` offen (fd-/Speicher-Erschöpfung im Kopplungsfenster). Mit
        // `.bufferingOldest` bleiben bereits gepufferte (ältere, potenziell demnächst vom
        // `ReceiverCoordinator` konsumierte) Verbindungen unangetastet — stattdessen wird die NEUE
        // Verbindung verworfen, sobald der Puffer voll ist; der Rückgabewert von `yield(_:)` liefert
        // GENAU diese verworfene Verbindung zurück, die wir sofort schließen (`close()`/`cancel()`)
        // statt sie als offenen, nie gelesenen Socket im Puffer zu halten.
        return AsyncThrowingStream(bufferingPolicy: .bufferingOldest(Self.maxBufferedConnections)) { continuation in
            listener.newConnectionHandler = { connection in
                connection.start(queue: .main)
                let channel = NWConnectionPairingChannel(connection: connection)
                switch continuation.yield(channel) {
                case .enqueued:
                    // W4: nur ERFOLGREICH gepufferte Verbindungen tracken wir für `closeAll()` bei
                    // Sitzungsende — eine bereits unten verworfene/terminierte Verbindung ist längst
                    // abgebaut und braucht keinen zweiten Abbau-Pfad.
                    yielded.track(channel)
                case .dropped:
                    channel.close()
                case .terminated:
                    // Stream bereits beendet (Deadline/Cancellation lief dem Verbindungsaufbau
                    // knapp zuvor) — dieselbe Behandlung wie ein verworfener Kanal.
                    channel.close()
                @unknown default:
                    channel.close()
                }
            }
            listener.stateUpdateHandler = { state in
                if case .failed(let error) = state { continuation.finish(throwing: error) }
            }
            // K4: konsumierender Task bricht ab (Erfolg oder Deadline in ReceiverCoordinator) →
            // Listener SOFORT abbauen, sonst bewirbt die TV den Bonjour-Dienst unbegrenzt weiter.
            // W4: zusätzlich alle bereits an den Stream gelieferten, aber vom Aufrufer NIE
            // konsumierten Kanäle (im `AsyncThrowingStream`-Puffer verbliebene Verbindungen)
            // explizit abbauen, statt auf den nicht-deterministischen `deinit`-Zeitpunkt zu warten.
            continuation.onTermination = { _ in
                listener.cancel()
                yielded.closeAll()
            }
            listener.start(queue: .main)
        }
    }
}

/// Hält die über `advertise` an den Stream gelieferten Kanäle fest, SOLANGE sie noch leben (W4) —
/// `AsyncThrowingStream` puffert `yield`s unbegrenzt, falls der Konsument nicht mitliest; endet der
/// Stream (Erfolg, Deadline, Cancellation), müssen auch NIE gelesene Verbindungen sofort geschlossen
/// werden.
///
/// **B-520:** vorher wurde ein getrackter Kanal NIE wieder entfernt —
/// ein Peer, der im Kopplungsfenster (`PairingProtocol.sessionDuration`) schnell viele Verbindungen öffnet und ungültige Frames
/// sendet, ließ dieses Array unbegrenzt wachsen (jeder `NWConnectionPairingChannel` blieb bis
/// `onTermination` referenziert), OBWOHL `maxBufferedConnections` nur ungelesene Stream-Elemente
/// deckelt. Jetzt registriert `track(_:)` sich über `NWConnectionPairingChannel.onClose(_:)` für den
/// Abbau: schließt `ReceiverCoordinator` einen konsumierten Kanal (`defer { channel.close() }` nach
/// gewonnener/gescheiterter Verhandlung) oder eine Cancellation, entfernt sich der Kanal selbst aus
/// diesem Tracker. Die Tracker-Größe ist dadurch durch die tatsächlich GLEICHZEITIG lebenden
/// Verbindungen beschränkt (die über `perConnectionTimeout` in Phase 1 zügig wegfallen), nicht mehr
/// durch die Gesamtzahl aller je akzeptierten Verbindungen — ein zusätzlicher Deckel auf gleichzeitig
/// AKZEPTIERTE Verbindungen am Listener ist damit nicht nötig.
private final class YieldedChannelTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var channels: [ObjectIdentifier: NWConnectionPairingChannel] = [:]

    /// Trackt einen frisch akzeptierten Kanal und meldet gleichzeitig dessen Entfernung an, sobald
    /// er sich selbst schließt (`onClose`, s. Typ-Doku) — kein Doppel-Close: `remove` räumt nur den
    /// eigenen Lock ab, `close()` bleibt exklusiv Sache des Aufrufers/`closeAll()`.
    func track(_ channel: NWConnectionPairingChannel) {
        let id = ObjectIdentifier(channel)
        lock.lock()
        channels[id] = channel
        lock.unlock()
        channel.onClose { [weak self] in
            self?.remove(id)
        }
    }

    private func remove(_ id: ObjectIdentifier) {
        lock.lock()
        channels.removeValue(forKey: id)
        lock.unlock()
    }

    func closeAll() {
        lock.lock()
        let toClose = Array(channels.values)
        channels = [:]
        lock.unlock()
        toClose.forEach { $0.close() }
    }
}

/// Verbindet den `NWBrowser`-Abbau bei Task-Cancellation zuverlässig mit der wartenden Continuation
/// (W3-Fix): `withTaskCancellationHandler`s `onCancel` kann VOR, WÄHREND oder NACH dem Registrieren
/// der Continuation feuern (Swift garantiert hier keine Reihenfolge) — dieser Typ macht das exakte
/// Timing über einen gemeinsamen Lock unproblematisch, identisch zum `cancelledBeforeRegistration`-
/// Muster in `FakePairingTransport.FakeQueue` (Testseite). Vorher hing `connect(to:)` bei Cancellation
/// (z. B. durch `PairingTimeout`) für immer: die Continuation wurde nie bedient, `defer { browser.cancel() }`
/// lief nie, und sowohl der `NWBrowser` als auch eine eventuell schon aufgebaute `NWConnection` leakten.
private final class ConnectCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private let browser: NWBrowser
    private var continuation: CheckedContinuation<any PairingChannel, Error>?
    private var resolved = false
    private var cancelledBeforeRegistration = false

    init(browser: NWBrowser) { self.browser = browser }

    /// Registriert die frisch erzeugte Continuation. War `cancel()` bereits VOR dieser Registrierung
    /// dran, wird sofort mit `CancellationError` bedient statt für immer zu warten.
    func register(_ continuation: CheckedContinuation<any PairingChannel, Error>) {
        lock.lock()
        guard !cancelledBeforeRegistration else {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    /// Liefert `true`, wenn DIESER Aufruf die Continuation bedienen darf (Erfolgs-/Fehlerfall aus
    /// den Browser-Callbacks) — jeder weitere Aufruf (inkl. `cancel()`) ist danach ein No-op.
    @discardableResult
    func resume(with result: Result<any PairingChannel, Error>) -> Bool {
        lock.lock()
        guard !resolved, let continuation else {
            lock.unlock()
            return false
        }
        resolved = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(with: result)
        return true
    }

    /// `onCancel`-Handler: baut den `NWBrowser` sofort ab und bedient eine bereits wartende
    /// Continuation mit `CancellationError` — oder merkt sich den Abbruch für eine noch nicht
    /// registrierte Continuation (Race, s. Typ-Doku).
    func cancel() {
        lock.lock()
        guard !resolved else {
            lock.unlock()
            return
        }
        resolved = true
        let pending = continuation
        continuation = nil
        cancelledBeforeRegistration = (pending == nil)
        lock.unlock()
        browser.cancel()
        pending?.resume(throwing: CancellationError())
    }
}

/// iPhone-Rolle: sucht per `NWBrowser` nach dem auf der Apple TV per QR beworbenen Bonjour-Dienst und
/// baut die Verbindung auf.
public struct NetworkPairingTransport: PairingTransport, Sendable {
    public init() {}

    public func connect(to info: QRHandshakeInfo) async throws -> any PairingChannel {
        let browser = NWBrowser(for: .bonjour(type: PairingProtocol.bonjourServiceType, domain: nil), using: .tcp)
        let cancellation = ConnectCancellation(browser: browser)
        defer { browser.cancel() }

        typealias Continuation = CheckedContinuation<any PairingChannel, Error>
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: Continuation) in
                cancellation.register(continuation)
                browser.stateUpdateHandler = { state in
                    // W6: eine verweigerte Local-Network-Berechtigung meldet sich NICHT als eigener
                    // Fehlerfall, sondern als `.waiting` mit `kDNSServiceErr_PolicyDenied` (-65570) —
                    // ohne diese Auswertung sucht der Browser still und endlos weiter.
                    guard case .waiting(let error) = state, case .dns(let dnsCode) = error, dnsCode == -65570 else {
                        return
                    }
                    cancellation.resume(with: .failure(PairingTransportError.localNetworkDenied))
                }
                browser.browseResultsChangedHandler = { results, _ in
                    guard let match = results.first(where: { result in
                        if case .service(let name, _, _, _) = result.endpoint { return name == info.serviceName }
                        return false
                    }) else { return }
                    let connection = NWConnection(to: match.endpoint, using: .tcp)
                    connection.start(queue: .main)
                    let channel = NWConnectionPairingChannel(connection: connection)
                    guard cancellation.resume(with: .success(channel)) else {
                        // Continuation bereits anderweitig bedient (Cancel/DNS-Fehler zwischen
                        // Verbindungsaufbau und `resume`) — diese überflüssige Verbindung sofort
                        // wieder abbauen statt sie leaken zu lassen.
                        channel.close()
                        return
                    }
                }
                browser.start(queue: .main)
            }
        } onCancel: {
            cancellation.cancel()
        }
    }
}
