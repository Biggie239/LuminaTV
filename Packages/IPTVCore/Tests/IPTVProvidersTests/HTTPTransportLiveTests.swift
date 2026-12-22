import Foundation
import Testing
@testable import IPTVProviders

/// Tests für den Byte-Deckel, die Timeouts und die Cache-Policy aus B-766 (Audit-Tranche 1,
/// PR 4). Ergänzt den bestehenden Abbruch-Vertrag (B-612): Ein Abbruch bleibt `CancellationError`,
/// auch unter einem Deckel.
///
/// Läuft über `HTTPTransport.fetchLimited` direkt (intern, per `@testable import` erreichbar)
/// statt über `HTTPTransport.live.data`, damit der Deckel per Parameter klein injiziert werden
/// kann — kein Test muss wirklich 256 MB durch den Stub schicken.
///
/// **Nacheinander:** `HTTPTransportStubProtocol` hält eine einzige Antwort für alle. Parallel laufende
/// Fälle läsen die Antwort eines anderen Tests. `.serialized` gilt auch für die
/// Parameterfälle darin.
@Suite(.serialized) struct HTTPTransportLiveTests {
    private let url = URL(string: "https://transport-stub.example/payload")!

    private func makeStubbedSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HTTPTransportStubProtocol.self]
        return URLSession(configuration: configuration)
    }

    /// Fall 1: `Content-Length` kündigt mehr als den Deckel an → Fehler VOR dem ersten Byte.
    @Test func contentLengthUeberDemDeckelWirftVorDemErstenByte() async {
        HTTPTransportStubProtocol.install(.init(
            statusCode: 200,
            headers: ["Content-Length": "2048"],
            chunks: [Data(repeating: 0x41, count: 2048)]
        ))
        let session = makeStubbedSession()
        await #expect(throws: HTTPTransportError.self) {
            _ = try await HTTPTransport.fetchLimited(session: session, url: url, byteLimit: 1024)
        }
    }

    /// Fall 2: ohne `Content-Length` bricht der Deckel erst beim Lesen ab, sobald er
    /// überschritten ist — nicht vorher, nicht viel später.
    ///
    /// Die Deckelprüfung läuft jetzt je 64-KB-Block, nicht je Byte.
    /// Mit dem Default-Puffer würde dieser Test (2048-Byte-Body) den Deckel nie mitten im Stream
    /// überschreiten — der Block-Check griffe erst beim abschließenden Flush, ununterscheidbar
    /// von „wartet bis zum Streamende". `readBufferSize: 256` macht den Block-Pfad hier
    /// beobachtbar: Der Abbruch kommt nach dem fünften Block (1280 gelesene Bytes von 2048
    /// insgesamt), also nachweislich VOR dem Streamende.
    @Test func ohneContentLengthBrichtDerDeckelBeimLesenAb() async throws {
        HTTPTransportStubProtocol.install(.init(
            statusCode: 200,
            headers: [:],
            chunks: [Data(repeating: 0x41, count: 2048)]
        ))
        let session = makeStubbedSession()
        do {
            _ = try await HTTPTransport.fetchLimited(
                session: session, url: url, byteLimit: 1024, readBufferSize: 256
            )
            Issue.record("erwartete HTTPTransportError.responseTooLarge(read:)")
        } catch HTTPTransportError.responseTooLarge(read: let read) {
            #expect(read > 1024)
            #expect(read < 2048)
        }
    }

    /// Fall 3: Gegenprobe — ein Body unter dem Deckel kommt unverändert an.
    @Test func bodyUnterDemDeckelKommtUnveraendertAn() async throws {
        let payload = Data("hallo welt, das ist die testantwort".utf8)
        HTTPTransportStubProtocol.install(.init(statusCode: 200, headers: [:], chunks: [payload]))
        let session = makeStubbedSession()
        let received = try await HTTPTransport.fetchLimited(session: session, url: url, byteLimit: 1024)
        #expect(received == payload)
    }

    /// Fall 4: Abbruch bleibt `CancellationError` — nicht `responseTooLarge`, nicht `URLError`
    /// (bestehender Vertrag B-612, jetzt auch unter dem neuen Deckel-Pfad).
    @Test func abbruchWirdAlsCancellationErrorGemeldet() async throws {
        HTTPTransportStubProtocol.install(.init(
            statusCode: 200,
            headers: [:],
            chunks: [Data(repeating: 0x41, count: 8), Data(repeating: 0x42, count: 8)],
            chunkDelay: 0.2
        ))
        let session = makeStubbedSession()
        let task = Task {
            try await HTTPTransport.fetchLimited(session: session, url: url, byteLimit: 1024)
        }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }

    /// Fall 5a: Die geteilte `data`-Sitzungskonfiguration setzt Cache-Policy, `urlCache` und
    /// beide Timeouts — Belege der Deckelwerte aus dem Plan (Nutzerentscheid 2026-09-02).
    @Test func sitzungskonfigurationTraegtPolicyUndTimeouts() {
        #expect(HTTPTransport.dataSessionConfiguration.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
        #expect(HTTPTransport.dataSessionConfiguration.timeoutIntervalForRequest == HTTPTransport.requestTimeout)
        #expect(HTTPTransport.dataSessionConfiguration.timeoutIntervalForResource == HTTPTransport.dataResourceTimeout)
        #expect(HTTPTransport.dataSessionConfiguration.urlCache == nil)
        #expect(HTTPTransport.requestTimeout == 30)
        #expect(HTTPTransport.dataResourceTimeout == 10 * 60)
        #expect(HTTPTransport.downloadSessionConfiguration.timeoutIntervalForResource == HTTPTransport.downloadResourceTimeout)
        #expect(HTTPTransport.downloadResourceTimeout == 60 * 60)
        #expect(HTTPTransport.downloadSessionConfiguration.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
        #expect(HTTPTransport.downloadSessionConfiguration.urlCache == nil)
    }

    /// B-858: Der stille Download verzichtet auf Mobilfunk und Datensparmodus, der manuelle nicht.
    @Test func nurDerStilleDownloadSchliesstTeureNetzeAus() throws {
        let url = try #require(URL(string: "https://provider.example/xmltv.php"))
        let still = HTTPTransport.unmeteredDownloadRequest(for: url)
        #expect(!still.allowsCellularAccess)
        #expect(!still.allowsExpensiveNetworkAccess)
        #expect(!still.allowsConstrainedNetworkAccess)
        #expect(still.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData)

        let manuell = HTTPTransport.downloadRequest(for: url)
        #expect(manuell.allowsCellularAccess)
        #expect(manuell.allowsExpensiveNetworkAccess)
        #expect(manuell.allowsConstrainedNetworkAccess)
    }

    /// Fall 5b: Die tatsächlich abgeschickte Anfrage trägt die Cache-Policy — nicht nur die
    /// Sitzungskonfiguration, die eine per-Request-Policy nicht erzwingt.
    @Test func abgeschickteAnfrageTraegtDieCachePolicy() async throws {
        HTTPTransportStubProtocol.install(.init(statusCode: 200, headers: [:], chunks: [Data("ok".utf8)]))
        let session = makeStubbedSession()
        _ = try await HTTPTransport.fetchLimited(session: session, url: url, byteLimit: 1024)
        #expect(HTTPTransportStubProtocol.lastRequest()?.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
    }

    // MARK: Sperr-Antworten (B-859)

    private func providerBlockedError(status: Int) async -> (any Error)? {
        HTTPTransportStubProtocol.install(.init(statusCode: status, headers: [:], chunks: [Data("x".utf8)]))
        do {
            _ = try await HTTPTransport.fetchLimited(session: makeStubbedSession(), url: url, byteLimit: 1024)
            return nil
        } catch {
            return error
        }
    }

    @Test(arguments: [403, 429])
    func blockingStatusesStayRecognisableAsProviderBlocked(status: Int) async {
        let error = await providerBlockedError(status: status)
        #expect((error as? HTTPTransportError) == .providerBlocked)
    }

    @Test func otherErrorStatusesStayABadServerResponse() async {
        let error = await providerBlockedError(status: 500)
        #expect((error as? URLError)?.code == .badServerResponse)
    }

    @Test func aBlockedXtreamRequestKeepsTheCauseInTheClientError() async throws {
        HTTPTransportStubProtocol.install(.init(statusCode: 429, headers: [:], chunks: []))
        let session = makeStubbedSession()
        let client = XtreamClient(
            host: "panel.example", port: 8080, username: "u", password: "p",
            transport: HTTPTransport { url in
                try await HTTPTransport.fetchLimited(session: session, url: url, byteLimit: 1024)
            },
            https: false
        )
        do {
            _ = try await client.authenticate()
            Issue.record("erwartete XtreamError.transport")
        } catch let XtreamError.transport(underlying) {
            #expect((underlying as? HTTPTransportError) == .providerBlocked)
        }
    }

    // MARK: Nicht angenommene Anmeldung (B-994)

    private func stubbedClient(status: Int) -> XtreamClient {
        HTTPTransportStubProtocol.install(.init(statusCode: status, headers: [:], chunks: []))
        let session = makeStubbedSession()
        return XtreamClient(
            host: "panel.example", port: 8080, username: "u", password: "p",
            transport: HTTPTransport { url in
                try await HTTPTransport.fetchLimited(session: session, url: url, byteLimit: 1024)
            }
        )
    }

    @Test(arguments: [401, 404])
    func aLoginAnsweredWith401Or404IsNotAccepted(status: Int) async {
        do {
            _ = try await stubbedClient(status: status).authenticate()
            Issue.record("erwartete XtreamError.loginNotAccepted")
        } catch XtreamError.loginNotAccepted {
            // erwartet
        } catch {
            Issue.record("Falscher Fehler: \(error)")
        }
    }

    @Test func aLoginAnsweredWith500StaysATransportError() async throws {
        do {
            _ = try await stubbedClient(status: 500).authenticate()
            Issue.record("erwartete XtreamError.transport")
        } catch let XtreamError.transport(underlying) {
            #expect((underlying as? URLError)?.code == .badServerResponse)
        }
    }

    /// ADR 0002: Der Fehler trägt nur die Statuszahl — nichts aus Adresse, Kopfzeilen oder Inhalt.
    @Test func theStatusErrorCarriesNothingButTheNumber() async throws {
        HTTPTransportStubProtocol.install(.init(
            statusCode: 404, headers: ["X-Probe": "kopf-geheim"], chunks: [Data("inhalt-geheim".utf8)]
        ))
        let address = try #require(URL(string: "http://panel.example/player_api.php?username=geheim123&password=geheim456"))
        do {
            _ = try await HTTPTransport.fetchLimited(session: makeStubbedSession(), url: address, byteLimit: 1024)
            Issue.record("erwartete URLError")
        } catch let error as URLError {
            #expect(error.providerHTTPStatus == 404)
            #expect(error.errorUserInfo.count == 1)
            #expect(error.failingURL == nil)
            #expect(!String(reflecting: error).contains("geheim"))
        }
    }

    @Test func a404OutsideTheLoginStaysATransportError() async throws {
        do {
            _ = try await stubbedClient(status: 404).liveCategories()
            Issue.record("erwartete XtreamError.transport")
        } catch let XtreamError.transport(underlying) {
            #expect((underlying as? URLError)?.code == .badServerResponse)
        }
    }

    @Test func cancellationStillWinsOverABlockedAnswer() async {
        HTTPTransportStubProtocol.install(.init(statusCode: 429, headers: [:], chunks: [], chunkDelay: 0.2))
        let session = makeStubbedSession()
        let task = Task {
            try await HTTPTransport.fetchLimited(session: session, url: url, byteLimit: 1024)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }
}
