import Foundation
import Testing
import IPTVModels
@testable import IPTVProviders
@testable import IPTVSync

/// Konto-Schlüssel und Grenzen-Abfrage (B-859).
@Suite("ConnectionLimitProbe und Konto-Schlüssel")
struct ConnectionLimitProbeTests {
    private func authJSON(maxConnections: String) -> Data {
        Data("""
        {"user_info": {"username": "demo", "auth": 1, "status": "Active", "max_connections": \(maxConnections), "active_cons": "1"}}
        """.utf8)
    }

    private func xtreamSecret(password: String = "pw") -> Data {
        (try? XtreamCredentialPayload(
            host: "Panel.Example", port: 8080, username: "demo", password: password, https: false
        ).encoded()) ?? Data()
    }

    private func playlistSecret(_ url: String) -> Data { Data(url.utf8) }

    // MARK: Schlüssel

    @Test func theKeyIgnoresThePasswordAndTheHostCase() {
        let first = ConnectionAccountKey.digest(kind: .xtream, secret: xtreamSecret(password: "a"))
        let second = ConnectionAccountKey.digest(kind: .xtream, secret: xtreamSecret(password: "b"))
        #expect(first != nil)
        #expect(first == second)
        #expect(first == ConnectionAccountKey.digest(host: "panel.example", port: 8080, username: "demo"))
        #expect(first?.count == 64)
    }

    @Test func thePlaylistAndTheXtreamTwinShareOneAccount() {
        let twin = playlistSecret(
            "http://panel.example:8080/get.php?username=demo&password=other&type=m3u_plus"
        )
        #expect(
            ConnectionAccountKey.digest(kind: .m3uURL, secret: twin)
                == ConnectionAccountKey.digest(kind: .xtream, secret: xtreamSecret())
        )
    }

    @Test func aDifferentUserOrPortIsAnotherAccount() {
        let base = ConnectionAccountKey.digest(host: "p.example", port: 80, username: "a")
        #expect(base != ConnectionAccountKey.digest(host: "p.example", port: 80, username: "b"))
        #expect(base != ConnectionAccountKey.digest(host: "p.example", port: 81, username: "a"))
    }

    @Test func aPlainPlaylistHasNoAccount() {
        #expect(ConnectionAccountKey.digest(
            kind: .m3uURL, secret: playlistSecret("http://host.example/list.m3u")
        ) == nil)
    }

    // MARK: Grenze

    @Test func aLimitOfOneIsSingleOnlyWithAnAccount() {
        #expect(ConnectionLimit(maxConnections: 1, accountDigest: "abc") == .single(account: "abc"))
        #expect(ConnectionLimit(maxConnections: 1, accountDigest: nil) == .unknown)
        #expect(ConnectionLimit(maxConnections: 4, accountDigest: "abc") == .multiple)
        #expect(ConnectionLimit(maxConnections: nil, accountDigest: "abc") == .unknown)
        #expect(ConnectionLimit(maxConnections: 0, accountDigest: "abc") == .unknown)
    }

    // MARK: Abfrage

    @Test func theXtreamLimitIsRead() async throws {
        let probe = ConnectionLimitProbe(transport: HTTPTransport { _ in self.authJSON(maxConnections: "\"1\"") })
        let reading = try await probe.read(kind: .xtream, secret: xtreamSecret()).get()
        #expect(reading.maxConnections == 1)
        #expect(reading.accountDigest == ConnectionAccountKey.digest(
            host: "panel.example", port: 8080, username: "demo"
        ))
    }

    @Test func aGetPhpPlaylistAsksTheSamePanel() async throws {
        let seen = LockedURLs()
        let probe = ConnectionLimitProbe(transport: HTTPTransport { url in
            seen.append(url)
            return self.authJSON(maxConnections: "2")
        })
        let secret = playlistSecret(
            "http://panel.example:8080/get.php?username=demo&password=pw&type=m3u_plus"
        )
        let reading = try await probe.read(kind: .m3uURL, secret: secret).get()
        #expect(reading.maxConnections == 2)
        #expect(seen.values.count == 1)
        #expect(seen.values.first?.path.hasSuffix("player_api.php") == true)
    }

    @Test func aPlainPlaylistIsAClosedFailureWithoutARequest() async {
        let seen = LockedURLs()
        let probe = ConnectionLimitProbe(transport: HTTPTransport { url in
            seen.append(url)
            return Data()
        })
        let result = await probe.read(
            kind: .m3uURL, secret: playlistSecret("http://host.example/list.m3u")
        )
        #expect(result == .failure(.noPanelCredentials))
        #expect(seen.values.isEmpty)
    }

    @Test func aProviderBlockIsItsOwnClosedCase() async {
        let blocked = ConnectionLimitProbe(transport: HTTPTransport { _ in throw HTTPTransportError.providerBlocked })
        #expect(await blocked.read(kind: .xtream, secret: xtreamSecret()) == .failure(.blocked))
    }

    /// B-994: Eine nicht angenommene Anmeldung belegt hier keine Ablehnung, die Grenze bleibt unbekannt.
    @Test(arguments: [401, 404])
    func aLoginNotAcceptedKeepsTheLimitUnknown(status: Int) async {
        let probe = ConnectionLimitProbe(transport: HTTPTransport { _ in throw URLError.badServerResponse(status: status) })
        #expect(await probe.read(kind: .xtream, secret: xtreamSecret()) == .failure(.unreachable))
    }

    @Test func failuresMapToClosedCases() async {
        let down = ConnectionLimitProbe(transport: HTTPTransport { _ in throw URLError(.notConnectedToInternet) })
        #expect(await down.read(kind: .xtream, secret: xtreamSecret()) == .failure(.unreachable))

        let garbage = ConnectionLimitProbe(transport: HTTPTransport { _ in Data("nope".utf8) })
        #expect(await garbage.read(kind: .xtream, secret: xtreamSecret()) == .failure(.badResponse))

        let denied = ConnectionLimitProbe(transport: HTTPTransport { _ in
            Data(#"{"user_info": {"auth": 0}}"#.utf8)
        })
        #expect(await denied.read(kind: .xtream, secret: xtreamSecret()) == .failure(.rejected))
    }

    @Test func zeroOrMissingLimitReadsAsUnknown() async throws {
        let zero = ConnectionLimitProbe(transport: HTTPTransport { _ in self.authJSON(maxConnections: "\"0\"") })
        #expect(try await zero.read(kind: .xtream, secret: xtreamSecret()).get().maxConnections == nil)
        let missing = ConnectionLimitProbe(transport: HTTPTransport { _ in
            Data(#"{"user_info": {"auth": 1}}"#.utf8)
        })
        #expect(try await missing.read(kind: .xtream, secret: xtreamSecret()).get().maxConnections == nil)
    }
}

private final class LockedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) { lock.lock(); urls.append(url); lock.unlock() }
    var values: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
}
