import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVDownloads

/// Eine Uhr, die nur der Test weiterstellt (B-859: Mindestabstand und Pause ohne echte Wartezeit).
private final class VirtualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_000_000)

    func now() -> Date { lock.lock(); defer { lock.unlock() }; return current }
    func advance(_ seconds: TimeInterval) { lock.lock(); current += seconds; lock.unlock() }
}

private final class MemoryCredentials: CredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UUID: Data] = [:]

    func save(credentialRef: UUID, secret: Data) throws { lock.lock(); storage[credentialRef] = secret; lock.unlock() }
    func load(credentialRef: UUID) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        guard let data = storage[credentialRef] else { throw KeychainCredentialStoreError.notFound }
        return data
    }
    func delete(credentialRef: UUID) { lock.lock(); storage[credentialRef] = nil; lock.unlock() }
}

private actor ProbeCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

/// Der Anbieter als Skript: Jede Antwort wird gezählt.
private final class ProviderScript: @unchecked Sendable {
    enum Reply { case maxConnections(String), html, empty, blocked, offline, rejected }

    private let lock = NSLock()
    private var reply: Reply = .maxConnections("\"1\"")
    private(set) var requests = 0

    func set(_ reply: Reply) { lock.lock(); self.reply = reply; lock.unlock() }

    var transport: HTTPTransport {
        HTTPTransport { _ in
            let current: Reply = { self.lock.lock(); defer { self.lock.unlock() }; self.requests += 1; return self.reply }()
            switch current {
            case let .maxConnections(value):
                return Data(#"{"user_info": {"auth": 1, "max_connections": \#(value)}}"#.utf8)
            case .html: return Data("<html><body>Rate limit</body></html>".utf8)
            case .empty: return Data()
            case .blocked: throw HTTPTransportError.providerBlocked
            case .offline: throw URLError(.notConnectedToInternet)
            case .rejected: return Data(#"{"user_info": {"auth": 0}}"#.utf8)
            }
        }
    }
}

/// Grenze auffrischen, Konto-Budget und Pause (B-859).
///
/// **Namensliste dieser Datei:**
/// 1. `twinsShareOneProbe`
/// 2. `theMinimumIntervalReusesTheLastReading`
/// 3. `aStartProbesAtMostFiveTimes`
/// 4. `blockingAnswersPauseAllRequestsForTenMinutes` (3 Argumente)
/// 5. `anOfflineProbeDoesNotPauseTheAccount`
/// 6. `theLimitFollowsTheProviderInBothDirections`
/// 7. `aTransientAnswerKeepsTheLastGoodLimitAndRecovers`
/// 8. `twoSourcesOfOneAccountAskTheProviderOnce`
/// 9. `repeatedBlockingAnswersSendNoRequestDuringTheCooldown`
/// 10. `aPlainPlaylistIsNeverAsked`
/// 11. `aFreshAccountAnswerReachesTheCachedTwinWithoutAnotherRequest` (2 Argumente)
@Suite struct ConnectionLimitResolverTests {

    private let account = "konto-a"

    private func reading(_ max: Int?) -> ConnectionLimitReading {
        ConnectionLimitReading(accountDigest: account, maxConnections: max)
    }

    // MARK: Budget

    /// **Die Abfrage endet erst, wenn der Zwilling nachweislich an ihr hängt** (B-887).
    ///
    /// Vorher öffnete der Test das Tor, sobald die erste Abfrage lief — ob der zweite Aufruf da
    /// schon im Budget angekommen war, entschied die Taskreihenfolge. Unter Last kam er erst nach
    /// dem Ende der Abfrage an und bekam zu Recht den Mindestabstand zu spüren
    /// (`.suppressed(last:)`): 2 von 300 Wiederholungen rot, ohne Fehler im Budget.
    ///
    /// Das Zeichen „er hängt an derselben Abfrage" liefert die Laufzeit selbst: Wer auf den Wert
    /// einer Task wartet, hebt deren Priorität auf die eigene an. Die Abfrage läuft deshalb niedrig,
    /// der Zwilling hoch — und die Abfrage kehrt erst zurück, wenn ihre Priorität gestiegen ist.
    /// Ein zu spät ankommender Zwilling ist damit ausgeschlossen, nicht nur unwahrscheinlich.
    @Test func twinsShareOneProbe() async {
        let budget = ConnectionLimitBudget(now: { Date(timeIntervalSince1970: 0) })
        let calls = ProbeCounter()
        let probe: @Sendable () async -> Result<ConnectionLimitReading, ConnectionLimitProbeError> = {
            await calls.increment()
            await waitUntil("Der Zwilling hängt an derselben Abfrage") {
                Task.currentPriority >= .high
            }
            return .success(self.reading(1))
        }

        let account = self.account
        let first = Task(priority: .low) { await budget.read(account: account, probe: probe) }
        await waitUntil("Eine Abfrage läuft") { await calls.value == 1 }
        let second = Task(priority: .high) { await budget.read(account: account, probe: probe) }
        // Erst auf den Zwilling warten: Wer zuerst auf die erste Task wartete, höbe die Abfrage
        // selbst an — mit der Priorität des Tests statt der des Zwillings.
        let twin = await second.value
        let outcomes = [await first.value, twin]

        #expect(await calls.value == 1, "Zwillinge fragen nie parallel.")
        #expect(outcomes == [.reading(reading(1)), .reading(reading(1))])
    }

    @Test func theMinimumIntervalReusesTheLastReading() async {
        let clock = VirtualClock()
        let budget = ConnectionLimitBudget(now: clock.now)
        let calls = ProbeCounter()
        let probe: @Sendable () async -> Result<ConnectionLimitReading, ConnectionLimitProbeError> = {
            await calls.increment()
            return .success(self.reading(1))
        }

        _ = await budget.read(account: account, probe: probe)
        clock.advance(1.9)
        let tooEarly = await budget.read(account: account, probe: probe)
        #expect(tooEarly == .suppressed(last: reading(1)))
        #expect(await calls.value == 1)

        clock.advance(0.2)
        _ = await budget.read(account: account, probe: probe)
        #expect(await calls.value == 2)
    }

    @Test func aStartProbesAtMostFiveTimes() async {
        let clock = VirtualClock()
        let budget = ConnectionLimitBudget(now: clock.now)
        let calls = ProbeCounter()
        let probe: @Sendable () async -> Result<ConnectionLimitReading, ConnectionLimitProbeError> = {
            await calls.increment()
            return .success(self.reading(1))
        }

        for _ in 0..<7 {
            _ = await budget.read(account: account, probe: probe)
            clock.advance(2.5)
        }
        #expect(await calls.value == 5)

        await budget.beginStart(account: account)
        _ = await budget.read(account: account, probe: probe)
        #expect(await calls.value == 6, "Ein neuer Start hat ein neues Budget.")
    }

    @Test(arguments: [
        Result<ConnectionLimitReading, ConnectionLimitProbeError>.failure(.blocked),
        .failure(.badResponse)
    ])
    func blockingAnswersPauseAllRequestsForTenMinutes(
        answer: Result<ConnectionLimitReading, ConnectionLimitProbeError>
    ) async {
        let clock = VirtualClock()
        let budget = ConnectionLimitBudget(now: clock.now)
        let calls = ProbeCounter()
        let probe: @Sendable () async -> Result<ConnectionLimitReading, ConnectionLimitProbeError> = {
            await calls.increment()
            return answer
        }

        _ = await budget.read(account: account, probe: probe)
        for _ in 0..<5 {
            clock.advance(100)
            await budget.beginStart(account: account)
            let outcome = await budget.read(account: account, probe: probe)
            #expect(outcome == .suppressed(last: nil))
        }
        #expect(await calls.value == 1, "In der Pause geht keine Anfrage hinaus.")

        clock.advance(101)
        _ = await budget.read(account: account, probe: probe)
        #expect(await calls.value == 2, "Nach zehn Minuten wird wieder gefragt.")
    }

    @Test func anOfflineProbeDoesNotPauseTheAccount() async {
        let clock = VirtualClock()
        let budget = ConnectionLimitBudget(now: clock.now)
        let calls = ProbeCounter()
        let probe: @Sendable () async -> Result<ConnectionLimitReading, ConnectionLimitProbeError> = {
            await calls.increment()
            return .failure(.unreachable)
        }

        _ = await budget.read(account: account, probe: probe)
        clock.advance(2.5)
        _ = await budget.read(account: account, probe: probe)

        #expect(await calls.value == 2)
    }

    // MARK: Produktions-Resolver

    private struct Setup {
        let resolver: ConnectionLimitResolver
        let container: ModelContainer
        let provider: ProviderScript
        let clock: VirtualClock
        let store: MemoryCredentials
    }

    private func setup() throws -> Setup {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let provider = ProviderScript()
        let clock = VirtualClock()
        let store = MemoryCredentials()
        let resolver = ConnectionLimitResolver(
            modelContainer: container, store: store, transport: provider.transport,
            budget: ConnectionLimitBudget(now: clock.now)
        )
        return Setup(resolver: resolver, container: container, provider: provider, clock: clock, store: store)
    }

    @discardableResult
    private func addSource(
        _ setup: Setup, kind: SourceKind, secret: Data
    ) throws -> UUID {
        let ref = UUID()
        try setup.store.save(credentialRef: ref, secret: secret)
        let id = UUID()
        let context = ModelContext(setup.container)
        let source = Source(kind: kind, displayName: "Test", credentialRef: ref)
        source.id = id
        context.insert(source)
        try context.save()
        return id
    }

    private func xtreamSecret() throws -> Data {
        try XtreamCredentialPayload(
            host: "panel.example", port: 8080, username: "demo", password: "pw", https: false
        ).encoded()
    }

    private func playlistSecret() -> Data {
        Data("http://panel.example:8080/get.php?username=demo&password=pw&type=m3u_plus".utf8)
    }

    private func expectedAccount() -> String {
        ConnectionAccountKey.digest(host: "panel.example", port: 8080, username: "demo")
    }

    @Test func theLimitFollowsTheProviderInBothDirections() async throws {
        let env = try setup()
        let id = try addSource(env, kind: .xtream, secret: try xtreamSecret())

        env.provider.set(.maxConnections("\"3\""))
        #expect(await env.resolver.refreshConnectionLimit(forSource: id) == .multiple)

        env.clock.advance(5)
        env.provider.set(.maxConnections("\"1\""))
        #expect(await env.resolver.refreshConnectionLimit(forSource: id) == .single(account: expectedAccount()))
        #expect(await env.resolver.connectionLimit(forSource: id) == .single(account: expectedAccount()))

        env.clock.advance(5)
        env.provider.set(.maxConnections("\"4\""))
        #expect(await env.resolver.refreshConnectionLimit(forSource: id) == .multiple)
        #expect(await env.resolver.connectionLimit(forSource: id) == .multiple)
    }

    @Test func aTransientAnswerKeepsTheLastGoodLimitAndRecovers() async throws {
        let env = try setup()
        let id = try addSource(env, kind: .xtream, secret: try xtreamSecret())
        env.provider.set(.maxConnections("\"1\""))
        let single = ConnectionLimit.single(account: expectedAccount())
        #expect(await env.resolver.refreshConnectionLimit(forSource: id) == single)

        // HTML, leer, abgelehnt, offline, gesperrt: Die zuletzt gelesene Grenze bleibt stehen.
        for reply in [ProviderScript.Reply.html, .empty, .rejected, .offline, .blocked] {
            env.clock.advance(601)
            env.provider.set(reply)
            #expect(await env.resolver.refreshConnectionLimit(forSource: id) == single)
            #expect(await env.resolver.connectionLimit(forSource: id) == single, "Nichts Vorübergehendes wird gespeichert.")
        }

        // Erholung: Eine brauchbare Antwort ersetzt den Wert.
        env.clock.advance(601)
        env.provider.set(.maxConnections("2"))
        #expect(await env.resolver.refreshConnectionLimit(forSource: id) == .multiple)
        #expect(await env.resolver.connectionLimit(forSource: id) == .multiple)
    }

    @Test func aFirstReadOnlyBadAnswerLeavesTheSourceUnknownAndAskable() async throws {
        let env = try setup()
        let id = try addSource(env, kind: .xtream, secret: try xtreamSecret())
        env.provider.set(.html)
        #expect(await env.resolver.connectionLimit(forSource: id) == .unknown)

        env.clock.advance(601)
        env.provider.set(.maxConnections("1"))
        #expect(await env.resolver.connectionLimit(forSource: id) == .single(account: expectedAccount()))
    }

    @Test func twoSourcesOfOneAccountAskTheProviderOnce() async throws {
        let env = try setup()
        let xtream = try addSource(env, kind: .xtream, secret: try xtreamSecret())
        let playlist = try addSource(env, kind: .m3uURL, secret: playlistSecret())
        env.provider.set(.maxConnections("\"1\""))
        let single = ConnectionLimit.single(account: expectedAccount())

        #expect(await env.resolver.refreshConnectionLimit(forSource: xtream) == single)
        #expect(await env.resolver.refreshConnectionLimit(forSource: playlist) == single)

        #expect(env.provider.requests == 1, "Das Konto wird einmal gefragt, der Zwilling übernimmt.")
        #expect(await env.resolver.connectionLimit(forSource: playlist) == single)
    }

    @Test func repeatedBlockingAnswersSendNoRequestDuringTheCooldown() async throws {
        let env = try setup()
        let xtream = try addSource(env, kind: .xtream, secret: try xtreamSecret())
        let playlist = try addSource(env, kind: .m3uURL, secret: playlistSecret())
        env.provider.set(.blocked)

        _ = await env.resolver.refreshConnectionLimit(forSource: xtream)
        #expect(env.provider.requests == 1)

        for _ in 0..<4 {
            env.clock.advance(120)
            _ = await env.resolver.refreshConnectionLimit(forSource: xtream)
            _ = await env.resolver.refreshConnectionLimit(forSource: playlist)
            _ = await env.resolver.connectionLimit(forSource: playlist)
        }
        #expect(env.provider.requests == 1, "Während der Pause geht nichts hinaus, auch nicht für den Zwilling.")

        env.clock.advance(300)
        env.provider.set(.maxConnections("1"))
        _ = await env.resolver.refreshConnectionLimit(forSource: xtream)
        #expect(env.provider.requests == 2)
    }

    @Test func aPlainPlaylistIsNeverAsked() async throws {
        let env = try setup()
        let id = try addSource(env, kind: .m3uURL, secret: Data("http://host.example/list.m3u".utf8))

        #expect(await env.resolver.refreshConnectionLimit(forSource: id) == .unknown)
        #expect(await env.resolver.refreshConnectionLimit(forSource: id) == .unknown)

        #expect(env.provider.requests == 0)
    }

    @Test(arguments: [("\"3\"", "\"1\""), ("\"1\"", "\"3\"")])
    func aFreshAccountAnswerReachesTheCachedTwinWithoutAnotherRequest(before: String, after: String) async throws {
        let env = try setup()
        let playlist = try addSource(env, kind: .m3uURL, secret: playlistSecret())
        let xtream = try addSource(env, kind: .xtream, secret: try xtreamSecret())

        // Beide Quellen haben den alten Wert im Cache.
        env.provider.set(.maxConnections(before))
        let old = await env.resolver.refreshConnectionLimit(forSource: playlist)
        env.clock.advance(5)
        #expect(await env.resolver.refreshConnectionLimit(forSource: xtream) == old)

        // Der Anbieter wechselt; nur die Playlist-Quelle startet eine Wiedergabe.
        env.clock.advance(5)
        env.provider.set(.maxConnections(after))
        let requestsBefore = env.provider.requests
        let fresh = await env.resolver.refreshConnectionLimit(forSource: playlist)

        #expect(fresh != old)
        #expect(await env.resolver.connectionLimit(forSource: xtream) == fresh, "Der Zwilling liest den frischen Wert.")
        #expect(env.provider.requests == requestsBefore + 1, "Ohne weitere Anfrage.")
    }
}
