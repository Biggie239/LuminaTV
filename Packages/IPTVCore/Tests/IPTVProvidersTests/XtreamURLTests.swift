import Testing
import Foundation
@testable import IPTVProviders

@Suite struct XtreamURLTests {

    /// Enthalten Username/Passwort einen `/`, muss er percent-encodiert werden, sonst zerfällt
    /// der Pfad in Extra-Segmente und der Stream lädt nicht.
    @Test func streamURLPercentEncodesCredentialsWithReservedChars() throws {
        let client = XtreamClient(
            host: "host",
            port: 8080,
            username: "de/mo",
            password: "p/a/ss",
            transport: HTTPTransport { _ in Data() }
        )
        let url = try client.streamURL(streamID: 101, kind: .live, ext: "ts")
        #expect(url.absoluteString == "http://host:8080/live/de%2Fmo/p%2Fa%2Fss/101.ts")
    }

    /// Normale Credentials bleiben unverändert lesbar.
    @Test func streamURLKeepsPlainCredentials() throws {
        let client = XtreamClient(
            host: "host",
            port: 8080,
            username: "user",
            password: "pass",
            transport: HTTPTransport { _ in Data() }
        )
        let url = try client.streamURL(streamID: 202, kind: .movie, ext: "m3u8")
        #expect(url.absoluteString == "http://host:8080/movie/user/pass/202.m3u8")
    }

    /// `+` in Credentials muss in der API-Query encodiert werden, sonst liest der Server ihn als Leerzeichen.
    @Test func apiQueryPercentEncodesPlusInCredentials() async throws {
        let capture = URLCapture()
        let transport = HTTPTransport { url in
            await capture.set(url)
            return Data(#"{"user_info":{"auth":1}}"#.utf8)
        }
        let client = XtreamClient(host: "host", port: 8080, username: "us+er", password: "pa+ss", transport: transport)
        _ = try await client.authenticate()
        let requested = try #require(await capture.url).absoluteString
        #expect(requested.contains("us%2Ber"))
        #expect(requested.contains("pa%2Bss"))
        #expect(!requested.contains("us+er"))
    }

    /// `ext` (z.B. aus `container_extension`) mit Sonderzeichen darf nicht crashen und muss encodiert sein.
    @Test func streamURLPercentEncodesExtension() throws {
        let client = XtreamClient(host: "host", port: 8080, username: "u", password: "p", transport: HTTPTransport { _ in Data() })
        let url = try client.streamURL(streamID: 1, kind: .movie, ext: "m k v?")
        #expect(url.absoluteString.contains("1.m%20k%20v%3F"))
    }

    /// `xmltv.php` ist der Xtream-Konventions-Pfad für den EPG-Export — reine URL-Konstruktion,
    /// kein `action`-Parameter (anders als `player_api.php`).
    @Test func xmltvURLBuildsExpectedPath() throws {
        let client = XtreamClient(host: "provider.example", port: 8080, username: "demo_user", password: "secret", transport: HTTPTransport { _ in Data() })
        let url = try client.xmltvURL()
        #expect(url.absoluteString == "http://provider.example:8080/xmltv.php?username=demo_user&password=secret")
    }

    /// https-Flag muss auch beim EPG-Endpoint das Schema umschalten.
    @Test func xmltvURLUsesHTTPSWhenFlagIsSet() throws {
        let client = XtreamClient(host: "provider.example", port: 8443, username: "demo_user", password: "secret", transport: HTTPTransport { _ in Data() }, https: true)
        let url = try client.xmltvURL()
        #expect(url.scheme == "https")
    }

    /// Reservierte Zeichen in Credentials müssen auch hier encodiert werden (analog zu `apiURL`).
    @Test func xmltvURLPercentEncodesPlusInCredentials() throws {
        let client = XtreamClient(host: "provider.example", port: 8080, username: "us+er", password: "pa+ss", transport: HTTPTransport { _ in Data() })
        let url = try client.xmltvURL()
        #expect(url.absoluteString.contains("us%2Ber"))
        #expect(url.absoluteString.contains("pa%2Bss"))
    }

    /// Reiner URL-Bau, kein Netzwerk-Call — der übergebene Transport wirft bei jedem Aufruf.
    @Test func xmltvURLDoesNotTouchTransport() throws {
        let client = XtreamClient(host: "provider.example", port: 8080, username: "u", password: "p", transport: HTTPTransport { _ in throw URLError(.unsupportedURL) })
        let url = try client.xmltvURL()
        #expect(url.path == "/xmltv.php")
    }
}

private actor URLCapture {
    var url: URL?
    func set(_ newValue: URL) { url = newValue }
}
