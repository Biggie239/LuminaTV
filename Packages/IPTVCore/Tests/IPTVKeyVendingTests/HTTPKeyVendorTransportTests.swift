import Foundation
import IPTVMetadata
import IPTVSync
import Testing
@testable import IPTVKeyVending

/// Ersatz für das Netz: fängt die Anfragen einer Testsitzung ab und beantwortet sie vorgegeben.
/// Jede Instanz hat einen eigenen, erfundenen Host — parallel laufende Tests stören sich nicht.
final class StubbedNetwork: @unchecked Sendable {
    enum Outcome: Sendable {
        case response(status: Int, body: String)
        case failure(URLError.Code)
        /// Die Anfrage kommt an und wird nie beantwortet — für den Abbruch.
        case hang
        /// 307 auf eine andere Adresse (die ebenfalls einen Ersatz haben kann) — für die Weiterleitung.
        case redirect(to: URL)
    }

    struct Recorded: Sendable {
        let url: URL
        let method: String
        let headers: [String: String]
        let body: Data?
        let timeout: TimeInterval
    }

    let host: String
    let baseURL: URL
    private let lock = NSLock()
    private var outcome: Outcome
    /// Antworten je Pfad; was hier fehlt, beantwortet `outcome`.
    private var routes: [String: Outcome] = [:]
    private var recorded: [Recorded] = []

    init?(outcome: Outcome) {
        let host = "stub-\(UUID().uuidString.lowercased()).invalid"
        guard let baseURL = URL(string: "https://\(host)") else { return nil }
        self.host = host
        self.baseURL = baseURL
        self.outcome = outcome
    }

    var requests: [Recorded] { lock.withLock { recorded } }

    func respond(_ outcome: Outcome) { lock.withLock { self.outcome = outcome } }

    /// Beantwortet genau diesen Pfad abweichend (etwa die Challenge anders als den Schlüsselabruf).
    func respond(path: String, _ outcome: Outcome) { lock.withLock { routes[path] = outcome } }

    fileprivate func record(_ request: URLRequest, body: Data?) -> Outcome {
        lock.withLock {
            guard let url = request.url else { return outcome }
            let answer = routes[url.path] ?? outcome
            recorded.append(
                Recorded(
                    url: url,
                    method: request.httpMethod ?? "",
                    headers: request.allHTTPHeaderFields ?? [:],
                    body: body,
                    timeout: request.timeoutInterval
                )
            )
            return answer
        }
    }

    /// Eine Sitzung, die nur diesen Ersatz kennt — flüchtig, ohne Cache und Cookies.
    func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    func waitForFirstRequest() async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if !requests.isEmpty { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}

final class StubRegistry: @unchecked Sendable {
    static let shared = StubRegistry()
    private let lock = NSLock()
    private var networks: [String: StubbedNetwork] = [:]

    func register(_ network: StubbedNetwork) { lock.withLock { networks[network.host] = network } }
    func unregister(_ network: StubbedNetwork) { lock.withLock { _ = networks.removeValue(forKey: network.host) } }
    func network(for host: String?) -> StubbedNetwork? {
        guard let host else { return nil }
        return lock.withLock { networks[host] }
    }
}

final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    override static func canInit(with request: URLRequest) -> Bool {
        StubRegistry.shared.network(for: request.url?.host) != nil
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let network = StubRegistry.shared.network(for: url.host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        switch network.record(request, body: Self.bodyData(of: request)) {
        case let .response(status, body):
            guard let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        case let .failure(code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .hang:
            break
        case let .redirect(target):
            guard let response = HTTPURLResponse(
                url: url, statusCode: 307, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString]
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            var next = URLRequest(url: target)
            next.httpMethod = request.httpMethod
            next.httpBody = Self.bodyData(of: request)
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            // Lehnt der Delegate die Weiterleitung ab, lädt `URLSession` die ursprüngliche Antwort
            // weiter und erwartet deren Ende — wie bei einem echten Server, der nach dem 307 den
            // Körper liefert. Ohne diese zwei Aufrufe hing die Anfrage bis zur 20-Sekunden-Zeitgrenze
            // des Transports, und der Test prüfte nebenbei die Zeitüberschreitung statt der Ablehnung
            // (2026-11-23: 20 s pro Lauf). Folgt die Sitzung der Weiterleitung doch, hat sie dieses
            // Protokoll bereits gestoppt; die Aufrufe gehen dann ins Leere, und `elsewhere` sieht die
            // Anfrage.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    /// `URLSession` reicht einen gesetzten `httpBody` als Strom weiter — er steht in der Protokoll-
    /// Anfrage nicht mehr unter `httpBody`.
    private static func bodyData(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// Führt `work` gegen einen frisch angemeldeten Netz-Ersatz aus und meldet ihn danach wieder ab.
@discardableResult
func withStubbedNetwork<Result: Sendable>(
    _ outcome: StubbedNetwork.Outcome,
    _ work: (StubbedNetwork) async throws -> Result
) async throws -> Result {
    let network = try #require(StubbedNetwork(outcome: outcome))
    StubRegistry.shared.register(network)
    defer { StubRegistry.shared.unregister(network) }
    return try await work(network)
}

/// Der `/v1`-Transport (B-902, PR 3): Anfrageform, Fehlerabbildung, Abbruch, nichts Geheimes in Fehlern.
@Suite struct HTTPKeyVendorTransportTests {
    private static let leakProbe = "tmdb-leak-probe-key"
    private static let keyBody = #"{"apiKey":"tmdb-test-key-1","expiresIn":1209600}"#

    private func transport(_ network: StubbedNetwork) -> HTTPKeyVendorTransport {
        HTTPKeyVendorTransport(baseURL: network.baseURL, session: network.makeSession())
    }

    private func json(_ data: Data?) throws -> [String: String] {
        let data = try #require(data)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
    }

    // MARK: - Anfrageform

    @Test func theChallengeComesFromTheV1Path() async throws {
        try await withStubbedNetwork(.response(status: 200, body: #"{"challenge":"c-1","expiresIn":300}"#)) { network in
            let challenge = try await transport(network).challenge()

            #expect(challenge == "c-1")
            let request = try #require(network.requests.first)
            #expect(request.url.path == "/v1/challenge")
            #expect(request.method == "POST")
        }
    }

    @Test func attestPostsToV1AttestWithTheExpectedFields() async throws {
        try await withStubbedNetwork(.response(status: 200, body: Self.keyBody)) { network in
            let vended = try await transport(network).attest(
                keyID: "kennung", challenge: "c-1", attestation: Data("beleg".utf8)
            )

            #expect(vended.apiKey == "tmdb-test-key-1")
            #expect(vended.expiresIn == 1_209_600)
            let request = try #require(network.requests.first)
            #expect(request.url.path == "/v1/attest")
            #expect(request.method == "POST")
            #expect(try json(request.body) == [
                "keyId": "kennung", "challenge": "c-1", "attestation": Data("beleg".utf8).base64EncodedString(),
            ])
        }
    }

    @Test func requestKeyPostsToV1KeyWithTheExpectedFields() async throws {
        try await withStubbedNetwork(.response(status: 200, body: Self.keyBody)) { network in
            let vended = try await transport(network).requestKey(
                keyID: "kennung", challenge: "c-2", assertion: Data("signatur".utf8)
            )

            #expect(vended.apiKey == "tmdb-test-key-1")
            let request = try #require(network.requests.first)
            #expect(request.url.path == "/v1/key")
            #expect(try json(request.body) == [
                "keyId": "kennung", "challenge": "c-2", "assertion": Data("signatur".utf8).base64EncodedString(),
            ])
        }
    }

    /// **`/v1` kennt kein Ablehnungsfeld** und weist eine Anfrage damit ab (400). Auch nach einer Ablehnung
    /// des Schlüssels durch TMDB trägt deshalb **keiner** der Körper `rejectedTokenFingerprint` — der Vendor
    /// merkt sich den Abdruck selbst und legt denselben Schlüssel nicht wieder ab. Der Ablauf läuft hier
    /// über den echten Transport gegen den Netz-Ersatz.
    @Test func aRejectionNeverTravelsToTheService() async throws {
        let isolated = try KeyVendorFixtures.isolatedDefaults("HTTPKeyVendorTransportTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        try await withStubbedNetwork(.response(status: 200, body: Self.keyBody)) { network in
            network.respond(path: "/v1/challenge", .response(status: 200, body: #"{"challenge":"c-1","expiresIn":300}"#))
            let store = KeyVendorFixtures.Spy()
            let vendor = MetadataKeyVendor(
                keyTransport: transport(network), attestation: KeyVendorFixtures.Attest(), store: store,
                defaults: DefaultsBox(isolated.defaults)
            )
            await vendor.refreshIfNeeded()
            let key = try #require(TMDBKeyConfiguration.resolvedKey(store: store))
            await vendor.discardAndRefresh(matching: key.fingerprint)

            #expect(TMDBKeyConfiguration.vendedKey(store: store) == nil, "der abgelehnte Schlüssel wird nicht abgelegt")
            let bodies = network.requests.compactMap(\.body)
            #expect(network.requests.count >= 4, "Challenge und Abruf, zweimal")
            for body in bodies {
                let text = String(bytes: body, encoding: .utf8) ?? ""
                #expect(!text.contains("rejectedTokenFingerprint"))
                #expect(!text.contains(key.fingerprint))
            }
            for request in network.requests where request.url.path != "/v1/challenge" {
                #expect(Set(try json(request.body).keys).isSubset(of: ["keyId", "challenge", "attestation", "assertion"]))
            }
        }
    }

    /// Der Dienst antwortet mit 307 auf einen zweiten Host. Der Transport folgt nicht —
    /// Kennung, Challenge und Bescheinigung gingen sonst an eine fremde Adresse. Der zweite Host sieht keine
    /// Anfrage, der Transport meldet `unavailable`.
    @Test(arguments: ["/v1/challenge", "/v1/attest", "/v1/key"])
    func aRedirectIsNeverFollowed(path: String) async throws {
        try await withStubbedNetwork(.response(status: 200, body: Self.keyBody)) { elsewhere in
            try await withStubbedNetwork(.redirect(to: elsewhere.baseURL.appending(path: path))) { service in
                await #expect(throws: KeyVendingError.unavailable) {
                    switch path {
                    case "/v1/challenge": _ = try await transport(service).challenge()
                    case "/v1/attest":
                        _ = try await transport(service).attest(keyID: "k", challenge: "c", attestation: Data("beleg".utf8))
                    default:
                        _ = try await transport(service).requestKey(keyID: "k", challenge: "c", assertion: Data("signatur".utf8))
                    }
                }

                #expect(service.requests.count == 1, "der Dienst bekam genau eine Anfrage")
                #expect(elsewhere.requests.isEmpty, "der zweite Host bekam keine")
            }
        }
    }

    /// Kontrolle für den Test darüber: Ohne die Ablehnung folgt die Sitzung der
    /// Weiterleitung des Netz-Ersatzes wirklich. Sonst könnte `aRedirectIsNeverFollowed` auch dann
    /// grün sein, wenn der Ersatz die Weiterleitung gar nicht auslöst — die abgeschlossene 307
    /// ergäbe ebenfalls `unavailable` und einen leeren zweiten Host.
    @Test func withoutTheRefusalTheStubRedirectIsFollowed() async throws {
        try await withStubbedNetwork(.response(status: 200, body: Self.keyBody)) { elsewhere in
            try await withStubbedNetwork(.redirect(to: elsewhere.baseURL.appending(path: "/v1/key"))) { service in
                var request = URLRequest(url: service.baseURL.appending(path: "/v1/key"))
                request.httpMethod = "POST"
                let (_, response) = try await service.makeSession().data(for: request)

                #expect((response as? HTTPURLResponse)?.statusCode == 200, "die Weiterleitung endet am Ziel")
                #expect(service.requests.count == 1)
                #expect(elsewhere.requests.count == 1, "der zweite Host bekam genau die weitergeleitete Anfrage")
            }
        }
    }

    @Test func theRedirectRefusalReturnsNoNewRequest() async throws {
        let from = try #require(URL(string: "https://a.invalid"))
        let target = try #require(URL(string: "https://b.invalid"))
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: URLRequest(url: from))
        let response = try #require(
            HTTPURLResponse(url: from, statusCode: 307, httpVersion: nil, headerFields: ["Location": target.absoluteString])
        )

        let next = await RedirectRefusal.shared.urlSession(
            session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: target)
        )

        #expect(next == nil)
    }

    @Test func theRequestCarriesNoCredentialsAndHasATimeout() async throws {
        try await withStubbedNetwork(.response(status: 200, body: Self.keyBody)) { network in
            _ = try await transport(network).attest(keyID: "k", challenge: "c", attestation: Data())

            let request = try #require(network.requests.first)
            #expect(request.headers["Content-Type"] == "application/json")
            #expect(request.headers["Authorization"] == nil, "Zugangsdaten holt man hier, man schickt keine mit")
            #expect(request.headers["Cookie"] == nil)
            #expect(request.timeout == 20)
        }
    }

    @Test func theDefaultSessionKeepsNothingOnDisk() {
        let configuration = HTTPKeyVendorTransport.defaultSession.configuration
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpShouldSetCookies == false)
    }

    // MARK: - Fehlerabbildung

    @Test(arguments: [
        (401, KeyVendingError.untrusted),
        (403, KeyVendingError.blocked),
        (429, KeyVendingError.throttled),
        (400, KeyVendingError.unavailable),
        (404, KeyVendingError.unavailable),
        (500, KeyVendingError.unavailable),
        (503, KeyVendingError.unavailable),
        (302, KeyVendingError.unavailable),
    ])
    func statusCodesMapToTheErrorContract(status: Int, expected: KeyVendingError) async throws {
        // Die Antwort trägt Text, der in keinem Fehler wieder auftauchen darf. Das Urteil steht im Körper wie beim Dienst.
        let verdict = [401: "untrusted", 403: "blocked"][status] ?? "x"
        let body = #"{"error":"\#(verdict)","apiKey":"\#(Self.leakProbe)"}"#
        try await withStubbedNetwork(.response(status: status, body: body)) { network in
            await #expect(throws: expected) {
                _ = try await transport(network).attest(keyID: "k", challenge: "c", attestation: Data())
            }
            await #expect(throws: expected) {
                _ = try await transport(network).requestKey(keyID: "k", challenge: "c", assertion: Data())
            }
            await #expect(throws: expected) {
                _ = try await transport(network).challenge()
            }
        }
    }

    @Test(arguments: [
        URLError.Code.notConnectedToInternet, .timedOut, .cannotConnectToHost, .networkConnectionLost,
    ])
    func networkFailuresAreUnavailable(code: URLError.Code) async throws {
        try await withStubbedNetwork(.failure(code)) { network in
            await #expect(throws: KeyVendingError.unavailable) {
                _ = try await transport(network).attest(keyID: "k", challenge: "c", attestation: Data())
            }
        }
    }

    @Test(arguments: [
        "kein json",
        "{}",
        #"{"apiKey":"abc"}"#,
        #"{"expiresIn":1209600}"#,
        #"{"apiKey":123,"expiresIn":1209600}"#,
        // Die Form des früheren TheTVDB-Wegs (`/v2`) ist keine `/v1`-Antwort.
        #"{"token":"tmdb-leak-probe-key","expiresIn":604800}"#,
    ])
    func anUnreadableSuccessBodyIsUnavailableAndNeverEchoed(body: String) async throws {
        try await withStubbedNetwork(.response(status: 200, body: body)) { network in
            do {
                _ = try await transport(network).attest(keyID: "k", challenge: "c", attestation: Data())
                Issue.record("haette scheitern muessen")
            } catch {
                #expect(error as? KeyVendingError == .unavailable)
                #expect(!String(reflecting: error).contains(Self.leakProbe))
            }
        }
    }

    /// Ein Schlüssel, der nicht abgelegt würde, oder eine Frische, die zu ständigem Nachfragen führte, ist
    /// keine Antwort, die man annehmen darf — sonst gälte die Abholung als erledigt, obwohl nichts da ist.
    @Test(arguments: [
        #"{"apiKey":"","expiresIn":1209600}"#,
        #"{"apiKey":"   ","expiresIn":1209600}"#,
        #"{"apiKey":"tmdb-test-key-1","expiresIn":0}"#,
        #"{"apiKey":"tmdb-test-key-1","expiresIn":-5}"#,
    ])
    func anUnusableKeyOrFreshnessIsRejected(body: String) async throws {
        try await withStubbedNetwork(.response(status: 200, body: body)) { network in
            await #expect(throws: KeyVendingError.unavailable) {
                _ = try await transport(network).requestKey(keyID: "k", challenge: "c", assertion: Data())
            }
            await #expect(throws: KeyVendingError.unavailable) {
                _ = try await transport(network).attest(keyID: "k", challenge: "c", attestation: Data())
            }
        }
    }

    @Test func surroundingWhitespaceOfTheKeyIsDropped() async throws {
        try await withStubbedNetwork(.response(status: 200, body: #"{"apiKey":" tmdb-test-key-1\n","expiresIn":60}"#)) { network in
            let vended = try await transport(network).attest(keyID: "k", challenge: "c", attestation: Data())
            #expect(vended.apiKey == "tmdb-test-key-1")
        }
    }

    // MARK: - Abbruch ist Abbruch (B-612)

    @Test func aCancelledRequestStaysACancellation() async throws {
        try await withStubbedNetwork(.hang) { network in
            let transport = transport(network)
            let task = Task { try await transport.attest(keyID: "k", challenge: "c", attestation: Data()) }
            #expect(await network.waitForFirstRequest(), "die Anfrage ist angekommen")

            task.cancel()

            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }

    // MARK: - Nichts Geheimes im Fehler

    @Test func theKeyOfAHalfGoodResponseNeverEndsUpInAnError() async throws {
        // Gegenprobe zur Statusabbildung: Selbst wenn eine Antwort einen Schlüssel trägt, aber unvollständig
        // ist, entsteht daraus kein Fehler, der ihn trägt. Fehler sind `KeyVendingError` — ohne Nutzlast.
        try await withStubbedNetwork(.response(status: 200, body: #"{"apiKey":"tmdb-leak-probe-key"}"#)) { network in
            do {
                _ = try await transport(network).attest(keyID: "k", challenge: "c", attestation: Data())
                Issue.record("haette scheitern muessen")
            } catch {
                #expect("\(error)" == "unavailable")
                #expect(!String(describing: error).contains(Self.leakProbe))
                #expect(!String(reflecting: error).contains(Self.leakProbe))
                #expect(!(error as NSError).userInfo.description.contains(Self.leakProbe))
            }
        }
    }

    @Test func aVendedKeyNeverPrintsItself() {
        let vended = VendedKey(apiKey: Self.leakProbe, expiresIn: 1_209_600)
        var dumped = ""
        dump(vended, to: &dumped)

        for text in ["\(vended)", String(describing: vended), String(reflecting: vended), vended.description, dumped] {
            #expect(!text.contains(Self.leakProbe), "Schlüssel im Klartext: \(text.prefix(40))")
        }
        #expect(Mirror(reflecting: vended).children.count == 1, "der Spiegel zeigt nur die Frische")
        #expect("\(vended)".contains("verdeckt"))
    }
}
