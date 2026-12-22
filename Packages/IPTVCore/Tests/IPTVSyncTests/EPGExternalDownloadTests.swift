import Foundation
import Testing
@testable import IPTVSync

/// B-905 PR 2, Plan §8 Nr. 4 und 6: Weiterleitungsregel (reine Funktion plus Integration über ein
/// `URLProtocol` ohne Netz) und der zählende Download.
@Suite struct EPGExternalDownloadTests {
    private func url(_ text: String) -> URL { URL(string: text)! }

    // MARK: - Reine Funktion

    @Test func redirectPolicyTable() {
        let http = url("http://a.example/x"), https = url("https://a.example/x")
        let other = url("https://b.example/y")
        typealias Policy = EPGRedirectPolicy
        #expect(Policy.decide(from: https, to: other, hopsFollowed: 0) == .follow, "Serverwechsel erlaubt")
        #expect(Policy.decide(from: http, to: https, hopsFollowed: 0) == .follow, "HTTP nach HTTPS erlaubt")
        #expect(Policy.decide(from: http, to: url("http://c.example/z"), hopsFollowed: 0) == .follow, "HTTP nach HTTP erlaubt")
        #expect(Policy.decide(from: https, to: url("http://a.example/x"), hopsFollowed: 0) == .rejectInsecure)
        #expect(Policy.decide(from: https, to: url("http://b.example/y"), hopsFollowed: 0) == .rejectInsecure)
        #expect(Policy.decide(from: https, to: url("ftp://a.example/x"), hopsFollowed: 0) == .rejectInsecure)
        #expect(Policy.decide(from: https, to: url("file:///etc/hosts"), hopsFollowed: 0) == .rejectInsecure)
        #expect(Policy.decide(from: https, to: nil, hopsFollowed: 0) == .rejectInsecure)
    }

    @Test func redirectPolicyAllowsFiveHopsAndRejectsTheSixth() {
        let a = url("https://a.example/x"), b = url("https://b.example/y")
        for followed in 0..<5 { #expect(EPGRedirectPolicy.decide(from: a, to: b, hopsFollowed: followed) == .follow) }
        #expect(EPGRedirectPolicy.decide(from: a, to: b, hopsFollowed: 5) == .rejectTooMany)
        #expect(EPGRedirectPolicy.decide(from: a, to: b, hopsFollowed: 9) == .rejectTooMany)
        #expect(EPGRedirectPolicy.maxHops == 5)
    }

    // MARK: - Integration über URLProtocol

    private func downloader() -> EPGExternalDownloader {
        EPGExternalDownloader {
            let configuration = EPGExternalDownloader.liveConfiguration()
            configuration.protocolClasses = [StubExternalProtocol.self]
            return configuration
        }
    }

    private func read(_ file: URL) throws -> String {
        defer { try? FileManager.default.removeItem(at: file) }
        return String(bytes: try Data(contentsOf: file), encoding: .utf8) ?? ""
    }

    @Test func aPlainDownloadWritesTheBodyToAFile() async throws {
        let base = StubExternalProtocol.register(.body("<tv/>"))
        let file = try await downloader().download(from: base, byteLimit: 1_000)
        #expect(try read(file) == "<tv/>")
    }

    @Test func httpToHttpsAndAServerChangeAreFollowed() async throws {
        let final = StubExternalProtocol.register(.body("ziel"), scheme: "https")
        let hop = StubExternalProtocol.register(.redirect(to: final), scheme: "http")
        let file = try await downloader().download(from: hop, byteLimit: 1_000)
        #expect(try read(file) == "ziel")
    }

    @Test func httpsToHttpIsRejectedAsInsecure() async throws {
        let insecure = StubExternalProtocol.register(.body("nie"), scheme: "http")
        let start = StubExternalProtocol.register(.redirect(to: insecure), scheme: "https")
        await #expect(throws: EPGExternalDownloadError.insecureRedirect) {
            _ = try await downloader().download(from: start, byteLimit: 1_000)
        }
    }

    @Test func fiveRedirectsAreFollowedAndTheSixthIsRejected() async throws {
        func chain(hops: Int) -> URL {
            var next = StubExternalProtocol.register(.body("ende"))
            for _ in 0..<hops { next = StubExternalProtocol.register(.redirect(to: next)) }
            return next
        }
        let file = try await downloader().download(from: chain(hops: 5), byteLimit: 1_000)
        #expect(try read(file) == "ende")
        await #expect(throws: EPGExternalDownloadError.tooManyRedirects) {
            _ = try await downloader().download(from: chain(hops: 6), byteLimit: 1_000)
        }
    }

    @Test func aBodyOverTheLimitIsCountedAndAborted() async throws {
        // Ohne Größenangabe: Nur die Zählung kann das erkennen.
        let big = StubExternalProtocol.register(.chunks(count: 40, size: 100, announcesLength: false))
        await #expect(throws: EPGExternalDownloadError.tooLarge) {
            _ = try await downloader().download(from: big, byteLimit: 1_000)
        }
    }

    @Test func anHonestLengthOverTheLimitAbortsEarly() async throws {
        let big = StubExternalProtocol.register(.chunks(count: 40, size: 100, announcesLength: true))
        await #expect(throws: EPGExternalDownloadError.tooLarge) {
            _ = try await downloader().download(from: big, byteLimit: 1_000)
        }
    }

    /// Der Deckel gilt über eine erlaubte Weiterleitung hinweg für den Zielkörper: genau am
    /// Deckel angenommen, ein Byte darüber `tooLarge` — gezählt ohne Größenangabe und früh abgebrochen mit.
    @Test func anAllowedRedirectKeepsTheByteLimitForTheTargetBody() async throws {
        func viaRedirect(_ target: StubExternalProtocol.Behavior) -> URL {
            StubExternalProtocol.register(.redirect(to: StubExternalProtocol.register(target)), scheme: "http")
        }
        let file = try await downloader().download(
            from: viaRedirect(.chunks(count: 10, size: 100, announcesLength: false)), byteLimit: 1_000
        )
        #expect(try read(file).count == 1_000)
        for announces in [false, true] {
            await #expect(throws: EPGExternalDownloadError.tooLarge) {
                _ = try await downloader().download(
                    from: viaRedirect(.chunks(count: 1, size: 1_001, announcesLength: announces)), byteLimit: 1_000
                )
            }
        }
    }

    /// Die **laufende** Zählung bricht am Weiterleitungsziel ab, solange die Antwort noch offen ist:
    /// 20 Stücke zu 100 Byte gegen einen Deckel von 1.000, ohne bzw. mit zu kleiner Größenangabe. Belegt
    /// wird, dass die Sitzung den Transport vor dem regulären Ende stoppt und nicht alle Stücke gelesen werden —
    /// nicht erst die Dateigröße am Ende (zweite Verteidigung). Ergebnis `tooLarge`, keine Datei wird zurückgegeben.
    @Test(arguments: [nil, 500] as [Int?])
    func aRedirectedTrickleIsAbortedWhileStillReceiving(_ announcedLength: Int?) async throws {
        let target = StubExternalProtocol.register(.trickle(count: 20, size: 100, announcedLength: announcedLength))
        let start = StubExternalProtocol.register(.redirect(to: target), scheme: "http")
        do {
            let file = try await downloader().download(from: start, byteLimit: 1_000)
            try? FileManager.default.removeItem(at: file)
            Issue.record("Download über dem Deckel lieferte eine Datei")
        } catch {
            #expect(error as? EPGExternalDownloadError == .tooLarge)
        }
        let record = try #require(StubExternalProtocol.trickleRecord(for: target))
        #expect(record.stoppedEarly, "Abbruch erst am Antwortende statt während des Empfangs")
        #expect(!record.finishedNormally)
        #expect(record.deliveredChunks < 20)
    }

    @Test func aBodyExactlyAtTheLimitIsAccepted() async throws {
        let exact = StubExternalProtocol.register(.chunks(count: 10, size: 100, announcesLength: false))
        let file = try await downloader().download(from: exact, byteLimit: 1_000)
        #expect(try read(file).count == 1_000)
    }

    @Test func aNonSuccessStatusFailsWithTheStatusNumberOnly() async throws {
        let missing = StubExternalProtocol.register(.status(404))
        await #expect(throws: EPGExternalDownloadError.http(404)) {
            _ = try await downloader().download(from: missing, byteLimit: 1_000)
        }
    }

    @Test func aCancelledDownloadEndsAsCancellationNotAsNetworkError() async throws {
        let hanging = StubExternalProtocol.register(.hang)
        let task = Task { try await downloader().download(from: hanging, byteLimit: 1_000) }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func anAlreadyCancelledTaskNeverStartsTheDownload() async throws {
        let base = StubExternalProtocol.register(.body("x"))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await downloader().download(from: base, byteLimit: 1_000)
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
}

/// Ein `URLProtocol` mit einer Antworttabelle je Adresse — Netz und Server entfallen. Die Adressen
/// sind je Test einmalig (UUID im Host), die Tabelle ist gesperrt: Tests laufen parallel.
final class StubExternalProtocol: URLProtocol, @unchecked Sendable {
    enum Behavior: Sendable {
        case body(String)
        case redirect(to: URL)
        case status(Int)
        case chunks(count: Int, size: Int, announcesLength: Bool)
        case hang
        /// Liefert `count` Stücke zu `size` Byte mit kleiner Pause und hält das Ende **offen**; mit
        /// `announcedLength` eine (auch falsche) Größenangabe. Bricht die Sitzung nicht ab, endet die Antwort
        /// erst nach 2 s regulär — der Test hängt nie. `trickleRecord` zeigt, was wirklich geschah.
        case trickle(count: Int, size: Int, announcedLength: Int?)
    }

    /// Was eine `trickle`-Antwort erlebt hat.
    struct TrickleRecord: Sendable, Equatable {
        var deliveredChunks = 0
        /// Die Sitzung hat den Transport vor dem regulären Ende gestoppt.
        var stoppedEarly = false
        /// Die Antwort endete regulär (ohne Abbruch).
        var finishedNormally = false
    }

    nonisolated(unsafe) private static var table: [String: Behavior] = [:]
    nonisolated(unsafe) private static var records: [String: TrickleRecord] = [:]
    private static let lock = NSLock()

    static func trickleRecord(for url: URL) -> TrickleRecord? {
        lock.withLock { records[url.absoluteString] }
    }

    private let stopLock = NSLock()
    private var stopped = false

    static func register(_ behavior: Behavior, scheme: String = "https") -> URL {
        let url = URL(string: "\(scheme)://\(UUID().uuidString.lowercased()).stub.test/feed.xml")!
        lock.withLock { table[url.absoluteString] = behavior }
        return url
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {
        stopLock.withLock { stopped = true }
        guard let key = request.url?.absoluteString else { return }
        Self.lock.withLock {
            if var record = Self.records[key], !record.finishedNormally {
                record.stoppedEarly = true
                Self.records[key] = record
            }
        }
    }

    private var isStopped: Bool { stopLock.withLock { stopped } }

    private func trickle(url: URL, count: Int, size: Int, announcedLength: Int?) {
        let key = url.absoluteString
        Self.lock.withLock { Self.records[key] = TrickleRecord() }
        let headers = announcedLength.map { ["Content-Length": "\($0)"] } ?? [:]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let chunk = Data(repeating: UInt8(ascii: "a"), count: size)
        DispatchQueue.global().async { [self] in
            for _ in 0..<count {
                if isStopped { return }
                client?.urlProtocol(self, didLoad: chunk)
                Self.lock.withLock { Self.records[key]?.deliveredChunks += 1 }
                Thread.sleep(forTimeInterval: 0.02)
            }
            // Ende offen halten: Nur ohne Abbruch schließt die Antwort nach 2 s regulär.
            for _ in 0..<200 {
                if isStopped { return }
                Thread.sleep(forTimeInterval: 0.01)
            }
            Self.lock.withLock { Self.records[key]?.finishedNormally = true }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func startLoading() {
        guard let url = request.url, let behavior = Self.lock.withLock({ Self.table[url.absoluteString] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        switch behavior {
        case .body(let text):
            respond(url: url, status: 200, headers: ["Content-Length": "\(text.utf8.count)"], chunks: [Data(text.utf8)])
        case .status(let code):
            respond(url: url, status: code, headers: [:], chunks: [Data("fehler".utf8)])
        case .redirect(let target):
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        case .chunks(let count, let size, let announces):
            let chunk = Data(repeating: UInt8(ascii: "a"), count: size)
            let headers = announces ? ["Content-Length": "\(count * size)"] : [:]
            respond(url: url, status: 200, headers: headers, chunks: Array(repeating: chunk, count: count))
        case .hang:
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        case .trickle(let count, let size, let announcedLength):
            trickle(url: url, count: count, size: size, announcedLength: announcedLength)
        }
    }

    private func respond(url: URL, status: Int, headers: [String: String], chunks: [Data]) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in chunks { client?.urlProtocol(self, didLoad: chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }
}
