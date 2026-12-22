import CryptoKit
import Foundation
import Synchronization
import Testing
import IPTVPresence
@testable import IPTVPresenceLocal

// Hilfsmittel der Link-Tests (B-860 PR 3b): virtuelle Uhr, Mitschnitt der Ports, ein „rohes“ Gegenüber, das den
// Draht von Hand spricht (mit eigener, von der Umsetzung unabhängiger AAD-Bauanleitung aus Entwurf Abschnitt 4),
// und ein Prüfstand, der Link, Netz und Uhr zusammensteckt.

/// Wartet (echte Zeit, kurz) auf eine Bedingung — für Abläufe, die auf Tasks des Links warten.
func eventually(
    timeout: Duration = .seconds(3),
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @Sendable () async -> Bool
) async {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("Bedingung nicht rechtzeitig erfüllt", sourceLocation: sourceLocation)
}

/// Eine Wartebedingung des Prüfstands ist nicht rechtzeitig eingetreten.
struct HarnessTimeout: Error, CustomStringConvertible {
    let what: String
    var description: String { "Zeitüberschreitung: \(what)" }
}

/// Gibt Tasks des Links eine Gelegenheit zu laufen (ohne auf eine Bedingung zu warten).
func yieldToLink() async {
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(5))
}

/// Virtuelle Zeit: `sleep` hängt, bis `advance` die Frist erreicht. Eine Quelle für Uhr und Schlaf.
final class LinkTestClock: Sendable {
    private struct Waiter {
        let id: UUID
        let deadline: TimeInterval
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var elapsed: TimeInterval = 0
        var waiters: [Waiter] = []
    }

    let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let state = Mutex(State())
    private let restTimeout: Duration
    /// Je Link an dieser Uhr: wie viele Schläfer er gerade haben muss (`nil`: noch im Anlauf).
    private let expectations: Mutex<[@Sendable () async -> Int?]> = Mutex([])

    init(restTimeout: Duration = .seconds(5)) { self.restTimeout = restTimeout }

    func expectSleepers(_ count: @escaping @Sendable () async -> Int?) {
        expectations.withLock { $0.append(count) }
    }

    /// Wartet, bis jeder erwartete Schläfer seine Frist gestellt hat. Eine bloße Pause genügt auf einem
    /// ausgelasteten Rechner nicht: Die Uhr liefe an einem spät gestarteten Schläfer vorbei, und seine Frist
    /// zählte erst ab der neuen Uhrzeit (B-983, dieselbe Schwäche wie `VirtualTime` in `IPTVPresenceCloudTests`).
    ///
    /// **Das deckt nur Fristen ab, die der Link schon kennt.** Einen noch ungelesenen Rahmen, Kanal oder Fund sieht
    /// diese Zählung nicht: Ein Test, dessen Frist davon abhängt, bestätigt vor `advance` zuerst den Empfang
    /// (`awaitAuthenticated`, `ingested`, `attempts`, `isClosed`).
    ///
    /// **Wirft**, statt nur zu melden: Ein Test, der nach einem ausgefallenen Zeitschritt weiterliefe, wartete auf
    /// eine Frist, die nie mehr kommt. Der Wurf führt ihn in das Aufräumen von `withLinkHarness`.
    private func waitForSleepers() async throws {
        let deadline = ContinuousClock.now + restTimeout
        while true {
            await yieldToLink()
            if await allSleepersRegistered() { return }
            guard ContinuousClock.now < deadline else { break }
        }
        throw HarnessTimeout(what: "Ein Schläfer des Links stellte seine Frist nicht; die virtuelle Uhr bleibt stehen")
    }

    private func allSleepersRegistered() async -> Bool {
        var expected = 0
        for count in expectations.withLock({ $0 }) {
            guard let sleepers = await count() else { return false }
            expected += sleepers
        }
        return pendingSleepers == expected
    }

    var now: Date { start.addingTimeInterval(state.withLock { $0.elapsed }) }
    var pendingSleepers: Int { state.withLock { $0.waiters.count } }

    func sleep(_ duration: Duration) async throws {
        let components = duration.components
        let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled = state.withLock { state -> Bool in
                    if Task.isCancelled { return true }
                    state.waiters.append(Waiter(id: id, deadline: state.elapsed + seconds, continuation: continuation))
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let waiter = state.withLock { state -> Waiter? in
                guard let index = state.waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return state.waiters.remove(at: index)
            }
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Lässt die Zeit voranschreiten und weckt jede fällige Frist der Reihe nach; nach jedem Schritt bekommen
    /// die geweckten Tasks Gelegenheit zu laufen (und neue Fristen zu stellen).
    func advance(by seconds: TimeInterval) async throws {
        try await waitForSleepers()
        let target = state.withLock { $0.elapsed + seconds }
        while true {
            let due = state.withLock { state -> Waiter? in
                guard let next = state.waiters.filter({ $0.deadline <= target })
                    .min(by: { $0.deadline < $1.deadline }) else { return nil }
                state.waiters.removeAll { $0.id == next.id }
                state.elapsed = max(state.elapsed, next.deadline)
                return next
            }
            guard let due else { break }
            due.continuation.resume()
            try await waitForSleepers()
        }
        state.withLock { $0.elapsed = max($0.elapsed, target) }
        try await waitForSleepers()
    }
}

extension LocalPresenceLink {
    /// Wie viele Tasks des Links im Ruhezustand schlafen: der Erneuerungstakt, je Dienst ein Verbinder, je
    /// Verbindung ihre Frist und je offener Anfrage deren Wecker. `nil`, solange eine Verbindung ihre erste Frist
    /// noch nicht gestellt hat oder ein Verbindungsversuch läuft — auch einer, dessen Dienst schon ausgetragen ist;
    /// ihn gegenzurechnen verdeckte einen fehlenden Schläfer.
    var expectedSleepers: Int? {
        guard pendingConnects == 0, connections.values.allSatisfy({ $0.deadlineTask != nil }) else { return nil }
        let pendingYields = connections.values.filter { $0.pendingYield != nil }.count
        return (running ? 1 : 0) + connectors.count + connections.count + pendingYields
    }
}

/// Mitschnitt und Steuerung der Ports eines Links.
final class LinkRecorder: Sendable {
    private struct State {
        var key: LocalLinkKey?
        var revision: UInt64 = 100
        var ingested: [(payload: PresencePayload, receivedAt: Date)] = []
        var mismatches: [String] = []
        var mismatchResult = LocalKeyRefetchResult.completed
        var yieldRequests: [(account: String, from: PresenceDeviceID)] = []
        var yieldAnswer = PresenceYieldResult.granted
        var onMismatch: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())

    init(keyByte: UInt8) {
        state.withLock { $0.key = LocalLinkKey(key: SymmetricKey(data: Data(repeating: keyByte, count: 32))) }
    }

    var key: LocalLinkKey? { state.withLock { $0.key } }
    func setKey(byte: UInt8?) {
        state.withLock { $0.key = byte.map { LocalLinkKey(key: SymmetricKey(data: Data(repeating: $0, count: 32))) } }
    }
    func nextRevision() -> UInt64 {
        state.withLock { state in
            state.revision += 1
            return state.revision
        }
    }
    var ingested: [(payload: PresencePayload, receivedAt: Date)] { state.withLock { $0.ingested } }
    var mismatches: [String] { state.withLock { $0.mismatches } }
    var yieldRequests: [(account: String, from: PresenceDeviceID)] { state.withLock { $0.yieldRequests } }
    func setMismatchResult(_ result: LocalKeyRefetchResult) { state.withLock { $0.mismatchResult = result } }
    func setYieldAnswer(_ answer: PresenceYieldResult) { state.withLock { $0.yieldAnswer = answer } }

    func record(_ payload: PresencePayload, at date: Date) { state.withLock { $0.ingested.append((payload, date)) } }
    func recordMismatch(_ keyID: String) -> LocalKeyRefetchResult {
        state.withLock { state in
            state.mismatches.append(keyID)
            return state.mismatchResult
        }
    }
    func recordYield(_ account: String, _ from: PresenceDeviceID) -> PresenceYieldResult {
        state.withLock { state in
            state.yieldRequests.append((account, from))
            return state.yieldAnswer
        }
    }
}

/// Deterministische „Zufallsbytes“: lauter verschiedene Werte, reproduzierbar.
final class SequentialRandom: Sendable {
    private let counter: Mutex<UInt8>

    init(seed: UInt8 = 0) { counter = Mutex(seed) }

    func bytes(_ count: Int) -> Data {
        let base = counter.withLock { value -> UInt8 in
            value &+= 17
            return value
        }
        return Data((0..<count).map { base &+ UInt8(truncatingIfNeeded: $0 &* 3) })
    }
}

/// Merkt sich die rohen Gegenüber eines Prüfstands, damit der Abbau ihre Kanäle schließen kann.
final class PeerRegistry: Sendable {
    private let state = Mutex<[RawPeer]>([])
    func add(_ peer: RawPeer) { state.withLock { $0.append(peer) } }
    func closeAll() { for peer in state.withLock({ $0 }) { peer.channel.close() } }
}

/// Führt einen Test mit dem Prüfstand aus und baut ihn **garantiert** ab — bei Rückkehr wie bei Wurf
/// (`defer` kann kein `await`). Ein Wurf aus `readMessage()`/`readFrame()` (Lesefrist) lässt so weder Link,
/// Kanäle noch virtuelle Schläfer zurück; der ursprüngliche Fehler wird unverändert weitergereicht.
func withLinkHarness<T>(
    _ harness: LinkHarness, _ body: (LinkHarness) async throws -> T
) async throws -> T {
    let result: T
    do {
        result = try await body(harness)
    } catch {
        await harness.teardown()
        throw error
    }
    await harness.teardown()
    return result
}

/// Link, Netz, Uhr und Mitschnitt zusammengesteckt.
struct LinkHarness {
    let link: LocalPresenceLink
    let network: FakeLocalNetwork
    let transport: FakeTransport
    let clock: LinkTestClock
    let recorder: LinkRecorder
    let deviceID: PresenceDeviceID
    /// Alle rohen Gegenüber, die dieser Prüfstand erzeugt hat — `teardown()` schließt ihre Kanäle.
    let peers = PeerRegistry()

    /// `sleepStartDelay` verzögert jeden Schlaf in **echter** Zeit, bevor er seine Frist stellt (B-983).
    static func make(
        network: FakeLocalNetwork = FakeLocalNetwork(),
        clock: LinkTestClock = LinkTestClock(),
        keyByte: UInt8 = 0x01,
        deviceID: PresenceDeviceID = PresenceDeviceID(),
        timing: LocalLinkTiming = .standard,
        discoversOwnService: Bool = false,
        randomSeed: UInt8 = 0,
        sleepStartDelay: Duration? = nil
    ) -> LinkHarness {
        let transport = network.transport(discoversOwnService: discoversOwnService)
        let recorder = LinkRecorder(keyByte: keyByte)
        let random = SequentialRandom(seed: randomSeed)
        let ports = LocalLinkPorts(
            currentKey: { recorder.key },
            ownPayload: {
                PresencePayload(deviceID: deviceID, deviceName: "Prüfstand", activity: .idle, revision: recorder.nextRevision())
            },
            ingest: { payload, date in recorder.record(payload, at: date) },
            keyIDMismatch: { recorder.recordMismatch($0) },
            yieldRequested: { account, from in recorder.recordYield(account, from) }
        )
        let link = LocalPresenceLink(
            ownDeviceID: deviceID, transport: transport, ports: ports, timing: timing,
            clock: { clock.now },
            sleep: {
                if let sleepStartDelay { try await Task.sleep(for: sleepStartDelay) }
                try await clock.sleep($0)
            },
            randomBytes: { random.bytes($0) }
        )
        clock.expectSleepers { [weak link] in
            guard let link else { return 0 }
            return await link.expectedSleepers
        }
        return LinkHarness(
            link: link, network: network, transport: transport, clock: clock, recorder: recorder, deviceID: deviceID
        )
    }

    /// Startet den Link und liefert seinen Dienstnamen.
    func start() async -> String {
        await link.start()
        return await link.serviceName ?? ""
    }

    /// Wartet, bis der Link das Gegenüber als authentifiziert führt (B-847).
    ///
    /// `RawPeer.handshake()` kehrt zurück, sobald das Gegenüber die erste `presence` des Links gelesen hat.
    /// Der Link schickt sie aber schon nach dem Hello — **bevor** er die erste `presence` des Gegenübers
    /// verarbeitet hat und die Verbindung auf `authenticated` setzt. Eine `requestYield` in dieser Lücke
    /// findet keine Verbindung (`.unreachable`), schickt nichts, und ein folgendes `readMessage()` des Tests
    /// wartet ohne Frist ewig. Wer nach dem Handschlag Link-Aufrufe macht, die `authenticated` voraussetzen,
    /// wartet hier auf die Quittung statt auf Zeit.
    ///
    /// **Wirft bei Fristablauf**: Ein bloßes `Issue.record` ließe den Test weiterlaufen, und das
    /// folgende `readMessage()` hinge wieder ohne Frist. Vorher wird aufgeräumt (Link stoppen, Kanal schließen).
    func awaitAuthenticated(_ peer: RawPeer, timeout: Duration = .seconds(3)) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await link.reachableDevices().contains(peer.deviceID) { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        await teardown()
        throw HarnessTimeout(what: "Authentifizierung des Gegenübers")
    }

    /// Ein rohes Gegenüber, das als Initiator zu unserem Listener verbindet.
    func rawInitiator(
        deviceID: PresenceDeviceID = PresenceDeviceID(), service: String
    ) async throws -> RawPeer {
        let rawTransport = network.transport()
        let channel = try await rawTransport.connect(to: service)
        // swiftlint:disable:next force_cast
        let peer = RawPeer(channel: channel as! FakeChannel, role: .initiator, deviceID: deviceID)
        peers.add(peer)
        return peer
    }

    /// Baut den Prüfstand vollständig ab (B-847): Link stoppen (das löst offene Yield-Anfragen
    /// auf und bricht die virtuellen Schläfer ab), danach alle Kanäle der Gegenüber schließen. Idempotent.
    func teardown() async {
        await link.stop()
        peers.closeAll()
    }
}

/// Das rohe Gegenüber: spricht den Draht von Hand. Die AAD baut es **selbst** nach Entwurf Abschnitt 4 —
/// stimmt die Umsetzung nicht damit überein, scheitert schon der Handschlag.
///
/// `@unchecked Sendable`: Der veränderliche Zustand (`sendSeq`, Leser) gehört genau einem Test-Task; andere Tasks
/// (die `eventually`-Abfrage) lesen nur `isClosed`, und das liegt hinter dem Mutex des Kanals.
final class RawPeer: @unchecked Sendable {
    let channel: FakeChannel
    let role: LocalLinkRole
    let deviceID: PresenceDeviceID
    let nonce: Data
    private(set) var linkNonce: Data?
    private(set) var linkDeviceID: PresenceDeviceID?
    private(set) var sendSeq: UInt32 = 0
    private var reader = LocalFrameReader()

    init(channel: FakeChannel, role: LocalLinkRole, deviceID: PresenceDeviceID = PresenceDeviceID()) {
        self.channel = channel
        self.role = role
        self.deviceID = deviceID
        var generator = SystemRandomNumberGenerator()
        nonce = Data((0..<16).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    static let testKey = SymmetricKey(data: Data(repeating: 0x01, count: 32))
    static func key(_ byte: UInt8) -> SymmetricKey { SymmetricKey(data: Data(repeating: byte, count: 32)) }

    var isClosed: Bool { channel.isClosed }

    func payload(revision: UInt64 = 1, activity: PresenceActivity = .idle, deviceID override: PresenceDeviceID? = nil)
        -> PresencePayload {
        PresencePayload(
            deviceID: override ?? deviceID, deviceName: "Raw", activity: activity, revision: revision
        )
    }

    // MARK: Hello

    func sendHello(version: Int = PresenceProtocol.currentVersion, deviceID override: PresenceDeviceID? = nil) async throws {
        let hello = LocalHello(version: version, nonce: nonce, deviceID: override ?? deviceID)
        try await channel.send(PresenceFraming.frame(hello.encoded()))
    }

    @discardableResult
    func readHello() async throws -> LocalHello {
        let body = try await withReadDeadline { [self] in try await reader.next(from: channel, maximumBody: 1024) }
        let hello = try #require(LocalHello.decode(body))
        linkNonce = hello.nonce
        linkDeviceID = hello.deviceID
        return hello
    }

    /// Reale Frist für jedes Lesen: Bleibt eine erwartete Nachricht aus, scheitert der Test
    /// nach `readTimeout`, statt bis zum Lauf-Wächter zu hängen. Der Leser wird abgebrochen (`FakeChannel.receive`
    /// hat einen Abbruch-Handler), nicht nur überholt.
    private func withReadDeadline<T: Sendable>(
        _ read: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let timeout = readTimeout
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await read() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw HarnessTimeout(what: "Nachricht des Links")
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    var readTimeout: Duration = .seconds(10)

    func sendRaw(_ data: Data) async throws { try await channel.send(data) }

    // MARK: Rahmen

    /// `Richtung ‖ N_listener ‖ N_initiator ‖ Absender(16 B) ‖ seq(4 B BE)` — unabhängig von der Umsetzung gebaut.
    static func specAAD(
        direction: UInt8, listenerNonce: Data, initiatorNonce: Data, sender: PresenceDeviceID, seq: UInt32
    ) -> Data {
        var aad = Data([direction])
        aad += listenerNonce
        aad += initiatorNonce
        let uuid = sender.rawValue.uuid
        aad += Data([uuid.0, uuid.1, uuid.2, uuid.3, uuid.4, uuid.5, uuid.6, uuid.7,
                     uuid.8, uuid.9, uuid.10, uuid.11, uuid.12, uuid.13, uuid.14, uuid.15])
        aad += Data([UInt8(seq >> 24 & 0xFF), UInt8(seq >> 16 & 0xFF), UInt8(seq >> 8 & 0xFF), UInt8(seq & 0xFF)])
        return aad
    }

    /// Baut einen Rahmen des rohen Gegenübers. Die Vorgaben lassen sich einzeln verbiegen.
    func makeFrame(
        _ message: PresenceMessage,
        key: SymmetricKey = RawPeer.testKey,
        seq: UInt32? = nil,
        listenerNonce: Data? = nil,
        initiatorNonce: Data? = nil
    ) throws -> LocalFrame {
        let used = seq ?? sendSeq + 1
        let linkNonce = try #require(self.linkNonce)
        let listener = listenerNonce ?? (role == .listener ? nonce : linkNonce)
        let initiator = initiatorNonce ?? (role == .initiator ? nonce : linkNonce)
        let aad = Self.specAAD(
            direction: role == .initiator ? 1 : 2, listenerNonce: listener, initiatorNonce: initiator,
            sender: deviceID, seq: used
        )
        let sealed = try PresenceSealing.seal(
            PresenceMessageCodec.encode(message), kind: message.kind, key: key, extraAAD: aad
        )
        return LocalFrame(kind: message.kind, seq: used, sealed: sealed)
    }

    func send(_ frame: LocalFrame) async throws {
        sendSeq = max(sendSeq, frame.seq)
        try await channel.send(PresenceFraming.frame(frame.encoded()))
    }

    @discardableResult
    func send(
        _ message: PresenceMessage, key: SymmetricKey = RawPeer.testKey, seq: UInt32? = nil
    ) async throws -> LocalFrame {
        let frame = try makeFrame(message, key: key, seq: seq)
        try await send(frame)
        return frame
    }

    func readFrame() async throws -> LocalFrame {
        let maximum = PresenceFraming.maxFrameLength
        let body = try await withReadDeadline { [self] in try await reader.next(from: channel, maximumBody: maximum) }
        return try #require(LocalFrame.decode(body))
    }

    /// Öffnet einen Rahmen des Links mit der AAD nach Entwurf (Absender = Link).
    func open(_ frame: LocalFrame, key: SymmetricKey = RawPeer.testKey) throws -> PresenceMessage {
        let linkNonce = try #require(self.linkNonce)
        let linkID = try #require(linkDeviceID)
        let aad = Self.specAAD(
            direction: role == .initiator ? 2 : 1,
            listenerNonce: role == .listener ? nonce : linkNonce,
            initiatorNonce: role == .initiator ? nonce : linkNonce,
            sender: linkID, seq: frame.seq
        )
        let plain = try PresenceSealing.open(Data.self, from: frame.sealed, kind: frame.kind, key: key, extraAAD: aad)
        return try PresenceMessageCodec.decode(plain)
    }

    func readMessage(key: SymmetricKey = RawPeer.testKey) async throws -> PresenceMessage {
        try open(try await readFrame(), key: key)
    }

    /// Hello, Hello der Gegenseite, eigene erste `presence`; liefert die erste `presence` des Links.
    @discardableResult
    func handshake(key: SymmetricKey = RawPeer.testKey, revision: UInt64 = 1) async throws -> PresencePayload {
        try await sendHello()
        try await readHello()
        try await send(.presence(payload(revision: revision)), key: key)
        guard case .presence(let linkPresence) = try await readMessage(key: key) else {
            throw FakeChannelError.closed
        }
        return linkPresence
    }

    /// Alles, was der Link noch geschickt hat, bevor er zu war (leer, wenn er nur stumm schloss).
    func drainRemaining() async -> Data {
        var collected = Data()
        while let chunk = try? await channel.receive() { collected.append(chunk) }
        return collected
    }
}

extension LocalPresenceLink {
    /// Die Aufrufform der Tests vor B-907 PR 3b: ein Tor, das immer offen ist. Es gibt sie nur im
    /// Testziel; in Produktionscode steht das Tor immer ausdrücklich da.
    func requestYield(to device: PresenceDeviceID, account: String) async -> LocalYieldOutcome {
        await requestYield(to: device, account: account, sendingIf: { body in
            body()
            return true
        })
    }
}
