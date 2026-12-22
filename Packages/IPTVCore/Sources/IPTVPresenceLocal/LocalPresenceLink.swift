import Foundation
import IPTVPresence

/// Der Präsenz-Link im lokalen Netz (B-860 PR 3b, Entwurf Abschnitt 4): Handschlag, Rahmen, Deckel und
/// Fristen je Verbindung. Er kennt weder CloudKit noch das `PresenceCenter` (nur `LocalLinkPorts`) und
/// kein Netzwerk-Framework (nur `LocalLinkTransport`), damit der Automat paket-testbar bleibt.
///
/// **Rollen:** Jedes Gerät betreibt Listener (Dienstname = 16 Zufallsbytes hex, je Start neu) und Browser;
/// jeder entdeckte Dienst wird verbunden. Der Dienstname verrät nichts, also gibt es keine Rolle „wer
/// verbindet“: Doppelte Verbindungen zum selben Gerät sind erlaubt (Deckel 2), Nachrichten sind
/// idempotent (Revision).
///
/// **Ablauf je Verbindung:** Hello im Klartext → Pflicht-`presence` als erster versiegelter Rahmen → danach
/// `presence`, `yieldRequest`, `yieldReply`. Jede Verletzung schließt **still** (keine Fehlerantwort, kein
/// Log mit Namen, Kennungen oder Schlüsseln). Es gibt keinen Uhrvergleich im Protokoll: Wiederholschutz
/// sind allein die Zufallswerte (Verbindungsbindung) und `seq` (je Richtung).
///
/// **Nebenläufigkeit:** Ein Actor, ein Treiber-Task je Verbindung, ein Schreib-Task je Verbindung (seriell,
/// damit die Reihenfolge der Rahmen der von `seq` entspricht). Ein beendetes `stop()` oder ein
/// Schlüsselwechsel macht überholte Arbeit wirkungslos (`generation`, `keyEpoch`).
///
/// Die Zustandsfelder sind modul-intern statt `private`, weil der Actor auf mehrere Dateien
/// (`+Connections`, `+Handshake`, `+Frames`, `+Discovery`, `+Yield`) verteilt ist.
public actor LocalPresenceLink {
    let ownDeviceID: PresenceDeviceID
    let transport: any LocalLinkTransport
    let ports: LocalLinkPorts
    let timing: LocalLinkTiming
    let clock: @Sendable () -> Date
    let sleep: @Sendable (Duration) async throws -> Void
    let randomBytes: @Sendable (Int) -> Data

    var running = false
    var generation: UInt64 = 0
    /// Zählt Schlüsselwechsel; ein Verbindungsversuch aus einer früheren Epoche verwirft seinen Kanal.
    var keyEpoch: UInt64 = 0
    var advertisedName: String?
    var connections: [Int: LocalConnection] = [:]
    var nextConnectionID = 0
    /// Ausgehende Verbindungsversuche, die einen Platz belegen, aber noch keinen Kanal haben.
    var pendingConnects = 0
    var knownServices: Set<String> = []
    var ownServices: Set<String> = []
    var foreignServices: Set<String> = []
    var connectors: [String: Task<Void, Never>] = [:]
    var connectorTokens: [String: UInt64] = [:]
    var connectorCounter: UInt64 = 0
    var lifecycleTasks: [Task<Void, Never>] = []
    var lastMismatchReport: Date?
    var browserDenied = false
    var nextYieldTicket: UInt64 = 0

    public init(
        ownDeviceID: PresenceDeviceID,
        transport: any LocalLinkTransport,
        ports: LocalLinkPorts,
        timing: LocalLinkTiming = .standard,
        clock: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        randomBytes: @escaping @Sendable (Int) -> Data = { count in
            var generator = SystemRandomNumberGenerator()
            return Data((0..<count).map { _ in UInt8.random(in: 0...UInt8.max, using: &generator) })
        }
    ) {
        self.ownDeviceID = ownDeviceID
        self.transport = transport
        self.ports = ports
        self.timing = timing
        self.clock = clock
        self.sleep = sleep
        self.randomBytes = randomBytes
    }

    // MARK: - Lebenszyklus

    /// Veröffentlicht den Dienst, nimmt Verbindungen an und sucht fremde Dienste. Idempotent. Aufrufen
    /// nur im Vordergrund und mit abgeglichenem Schlüssel.
    public func start() {
        guard !running else { return }
        running = true
        generation &+= 1
        let current = generation
        let name = randomBytes(16).map { String(format: "%02x", $0) }.joined()
        advertisedName = name
        // Beide Ströme werden **hier** angelegt (nicht im Task), damit der Dienst veröffentlicht ist, sobald
        // `start()` zurückkehrt.
        let incoming = transport.advertise(serviceName: name)
        let discoveries = transport.browse()
        lifecycleTasks = [
            Task { [weak self] in
                for await channel in incoming { await self?.accept(channel, generation: current) }
            },
            Task { [weak self] in
                for await discovery in discoveries { await self?.handle(discovery, generation: current) }
            },
            Task { [weak self] in await self?.renewalLoop(generation: current) }
        ]
    }

    /// Baut alles ab (Hintergrund, Sync aus, Reset): Listener, Browser, Verbindungen und Merker. Die
    /// Peer-Tabelle gehört dem Center und bleibt; lokale Einträge verfallen von selbst.
    public func stop() {
        guard running else { return }
        running = false
        generation &+= 1
        for task in lifecycleTasks { task.cancel() }
        lifecycleTasks = []
        for task in connectors.values { task.cancel() }
        connectors = [:]
        connectorTokens = [:]
        for id in Array(connections.keys) { close(id) }
        knownServices = []
        ownServices = []
        foreignServices = []
        advertisedName = nil
        lastMismatchReport = nil
    }

    /// Der gemeinsame Schlüssel hat gewechselt: **keine** Neuverschlüsselung in offener Verbindung (einfacher
    /// und beweisbar), sondern alles schließen und neu verbinden. Fremd-Merker gelten für den alten
    /// Schlüssel und fallen weg; der Mindestabstand der Verbindungsversuche beginnt neu.
    public func keyDidChange() {
        guard running else { return }
        keyEpoch &+= 1
        for id in Array(connections.keys) { close(id) }
        foreignServices = []
        for name in knownServices where !ownServices.contains(name) { startConnector(name) }
    }

    // MARK: - Abfragen

    /// Der eigene Dienstname (nur für Tests und den Transport; nie loggen).
    public var serviceName: String? { advertisedName }

    /// Geräte mit mindestens einer authentifizierten Verbindung.
    public func reachableDevices() -> Set<PresenceDeviceID> {
        Set(connections.values.filter { $0.phase == .authenticated }.compactMap(\.peerDeviceID))
    }

    public func diagnostics() -> LocalLinkDiagnostics {
        var result = LocalLinkDiagnostics()
        result.connections = connections.count
        result.authenticated = connections.values.filter { $0.phase == .authenticated }.count
        result.unauthenticated = result.connections - result.authenticated
        result.ownServices = ownServices.count
        result.foreignServices = foreignServices.count
        result.pendingYields = connections.values.filter { $0.pendingYield != nil }.count
        result.browserDenied = browserDenied
        return result
    }

    // MARK: - Präsenz senden

    /// Schickt die eigene Präsenz (frische Revision aus dem Center) an alle Verbindungen, die den Handschlag
    /// hinter sich haben. Aufrufer: Zustandswechsel und der Erneuerungstick.
    public func broadcastPresence() async {
        guard running, let payload = await ports.ownPayload() else { return }
        for (id, connection) in connections where connection.phase != .awaitingHello {
            do { try send(.presence(payload), on: id) } catch { close(id) }
        }
    }

    private func renewalLoop(generation current: UInt64) async {
        while !Task.isCancelled {
            do { try await sleep(timing.renewalInterval) } catch { return }
            guard running, generation == current else { return }
            await broadcastPresence()
        }
    }
}
