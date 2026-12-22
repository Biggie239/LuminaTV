import Testing
import Foundation
import IPTVModels
@testable import IPTVProviders
@testable import IPTVSync

/// Fixtures spiegeln `SourceImporterXtreamTests` — dieselben Dummy-Werte, kein echtes Secret.
private let xtreamAuthSuccessJSON = """
{
  "user_info": { "username": "demo_user", "auth": 1, "status": "Active", "exp_date": "1893456000", "is_trial": "0" },
  "server_info": { "url": "provider.example", "port": "8080", "https_port": "8443", "server_protocol": "http" }
}
"""

private let xtreamAuthFailJSON = """
{
  "user_info": { "username": "demo_user", "auth": 0 }
}
"""

/// B-892: Das frühere Beispiel für abgelehnte Zugangsdaten war in Wahrheit ein abgelaufener Zugang
/// (`status` „Expired"). Es lebt hier als eigener Fall weiter.
private let xtreamAuthExpiredJSON = """
{
  "user_info": { "username": "demo_user", "auth": 0, "status": "Expired", "exp_date": "0", "is_trial": "0" }
}
"""

private func xtreamSecret() -> Data {
    let payload = XtreamCredentialPayload(
        host: "provider.example",
        port: 8080,
        username: "demo_user",
        password: "demo_pass",
        https: false
    )
    return try! payload.encoded()
}

@Suite("ConnectionTester — Xtream")
struct ConnectionTesterXtreamTests {
    @Test("auth=1 → success ohne Kanalzahl")
    func authSuccess() async throws {
        let transport = HTTPTransport { _ in Data(xtreamAuthSuccessJSON.utf8) }
        let tester = ConnectionTester(transport: transport)
        let outcome = await tester.test(kind: .xtream, secret: xtreamSecret())
        #expect(outcome == .success(channelCount: nil))
    }

    @Test("auth=0 → rejected")
    func authRejected() async throws {
        let transport = HTTPTransport { _ in Data(xtreamAuthFailJSON.utf8) }
        let tester = ConnectionTester(transport: transport)
        let outcome = await tester.test(kind: .xtream, secret: xtreamSecret())
        #expect(outcome == .rejected)
    }

    @Test("Anmeldung mit 401/404 → loginNotAccepted, andere Serverfehler → unreachable (B-994)", arguments: [
        (401, ConnectionTestOutcome.loginNotAccepted), (404, .loginNotAccepted), (500, .unreachable), (502, .unreachable)
    ])
    func loginAnsweredWithStatus(status: Int, expected: ConnectionTestOutcome) async throws {
        let transport = HTTPTransport { _ in throw URLError.badServerResponse(status: status) }
        let outcome = await ConnectionTester(transport: transport).test(kind: .xtream, secret: xtreamSecret())
        #expect(outcome == expected)
    }

    @Test("status Expired → expired (B-892)")
    func authExpired() async throws {
        let transport = HTTPTransport { _ in Data(xtreamAuthExpiredJSON.utf8) }
        let tester = ConnectionTester(transport: transport)
        let outcome = await tester.test(kind: .xtream, secret: xtreamSecret())
        #expect(outcome == .expired)
    }

    @Test("Transport-Fehler → unreachable")
    func transportError() async throws {
        let transport = HTTPTransport { _ in throw URLError(.notConnectedToInternet) }
        let tester = ConnectionTester(transport: transport)
        let outcome = await tester.test(kind: .xtream, secret: xtreamSecret())
        #expect(outcome == .unreachable)
    }

    @Test("Kaputte JSON-Antwort → badResponse")
    func badResponse() async throws {
        let transport = HTTPTransport { _ in Data("not json".utf8) }
        let tester = ConnectionTester(transport: transport)
        let outcome = await tester.test(kind: .xtream, secret: xtreamSecret())
        #expect(outcome == .badResponse)
    }

    @Test("Garbage-Secret → invalidInput")
    func garbageSecret() async throws {
        let transport = HTTPTransport { _ in Data(xtreamAuthSuccessJSON.utf8) }
        let tester = ConnectionTester(transport: transport)
        let outcome = await tester.test(kind: .xtream, secret: Data("not json".utf8))
        #expect(outcome == .invalidInput)
    }

    @Test(".stalker → invalidInput")
    func stalkerUnsupported() async throws {
        let transport = HTTPTransport { _ in Data(xtreamAuthSuccessJSON.utf8) }
        let tester = ConnectionTester(transport: transport)
        let outcome = await tester.test(kind: .stalker, secret: Data())
        #expect(outcome == .invalidInput)
    }
}

private let sampleM3U = """
#EXTM3U
#EXTINF:-1 tvg-id="das.de" group-title="DE",Das Erste
http://host/stream/1.ts
#EXTINF:-1 tvg-id="zdf.de" group-title="DE",ZDF
http://host/stream/2.ts
"""

@Suite("ConnectionTester — M3U")
struct ConnectionTesterM3UTests {
    private func m3uSecret(_ url: String = "https://provider.example/playlist.m3u") -> Data {
        Data(url.utf8)
    }

    @Test("Playlist mit 2 Einträgen → success(2)")
    func playlistSuccess() async throws {
        let transport = HTTPTransport { _ in Data(sampleM3U.utf8) }
        let tester = ConnectionTester(transport: transport)
        let outcome = await tester.test(kind: .m3uURL, secret: m3uSecret())
        #expect(outcome == .success(channelCount: 2))
    }

    @Test("Kaputte Playlist → badResponse")
    func brokenPlaylist() async throws {
        let transport = HTTPTransport { _ in Data("kein m3u".utf8) }
        let tester = ConnectionTester(transport: transport)
        let outcome = await tester.test(kind: .m3uURL, secret: m3uSecret())
        #expect(outcome == .badResponse)
    }

    @Test("Leere Playlist (nur Header) → badResponse")
    func emptyPlaylist() async throws {
        let transport = HTTPTransport { _ in Data("#EXTM3U\n".utf8) }
        let tester = ConnectionTester(transport: transport)
        let outcome = await tester.test(kind: .m3uURL, secret: m3uSecret())
        #expect(outcome == .badResponse)
    }

    @Test("Transport-Fehler → unreachable")
    func transportError() async throws {
        let transport = HTTPTransport { _ in throw URLError(.notConnectedToInternet) }
        let tester = ConnectionTester(transport: transport)
        let outcome = await tester.test(kind: .m3uURL, secret: m3uSecret())
        #expect(outcome == .unreachable)
    }

    @Test("Unbrauchbare URL → invalidInput")
    func invalidURL() async throws {
        let transport = HTTPTransport { _ in Data(sampleM3U.utf8) }
        let tester = ConnectionTester(transport: transport)
        let outcome = await tester.test(kind: .m3uURL, secret: m3uSecret("kein url"))
        #expect(outcome == .invalidInput)
    }
}

@Suite("ConnectionTester — Timeout")
struct ConnectionTesterTimeoutTests {
    @Test("Hängender Transport → unreachable (kurzer injizierter Timeout, kein echtes Warten)")
    func hangingTransportTimesOut() async throws {
        let transport = HTTPTransport { _ in
            try await Task.sleep(for: .seconds(5))
            return Data()
        }
        let tester = ConnectionTester(transport: transport, timeout: .milliseconds(50))
        let outcome = await tester.test(kind: .m3uURL, secret: Data("https://provider.example/playlist.m3u".utf8))
        #expect(outcome == .unreachable)
    }

    @Test("Cancellation-ignoranter Transport blockiert den Timeout nicht")
    func nonCooperativeTransportDoesNotBlockTimeout() async throws {
        // Nie resümierende Continuation: ignoriert Cancellation vollständig — mit einer
        // withTaskGroup-Race würde der Scope-Exit auf dieses Kind warten und der Test hinge.
        let transport = HTTPTransport { _ in
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
            return Data()
        }
        let tester = ConnectionTester(transport: transport, timeout: .milliseconds(50))
        let outcome = await tester.test(kind: .m3uURL, secret: Data("https://provider.example/playlist.m3u".utf8))
        #expect(outcome == .unreachable)
    }
}
