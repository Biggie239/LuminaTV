import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVMetadata

/// Gemeinsame Bausteine der TMDB-Prüfungen für 2.0 (B-902). Fixtures tragen das Präfix `tmdb2-`,
/// damit sie nie mit den früheren 1.1-Dateien verwechselt werden.
func tmdbFixture(_ name: String) throws -> Data {
    let bundle = Bundle.module
    let url = bundle.url(forResource: name, withExtension: "json")
        ?? bundle.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")
    return try Data(contentsOf: try #require(url))
}

/// Ob die Tests aus dem veröffentlichten Quelltext laufen: Dort liegt die Datei `.public-export` an der Wurzel.
enum PublicSourceRelease {
    static let isCurrent: Bool = {
        // `<Wurzel>/Packages/IPTVCore/Tests/IPTVMetadataTests/<Datei>.swift`
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return FileManager.default.fileExists(atPath: root.appendingPathComponent(".public-export").path)
    }()
}

/// Eine Fixture als veränderbares JSON-Objekt — für Varianten („ohne Übersetzungen" usw.), ohne
/// für jeden Fall eine neue Datei anzulegen.
func tmdbFixtureObject(_ name: String, _ mutate: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
    var object = try #require(try JSONSerialization.jsonObject(with: try tmdbFixture(name)) as? [String: Any])
    mutate(&object)
    return try JSONSerialization.data(withJSONObject: object)
}

/// Der Test-Schlüssel. Auffällig und eindeutig, damit ein Treffer in einer Ausgabe nicht übersehen wird.
let tmdbTestKey = "tmdb-secret-KEY-0123456789"

/// Fake-Transport: antwortet je Pfadpräfix (längste Übereinstimmung gewinnt), **zählt jede Anfrage
/// mit** und merkt die Reihenfolge — „Cache zuerst" und „Kennung vor Titel" sind sonst nur behauptet.
/// Ein Aufruf ohne passende Route endet als HTTP 599 (also `badResponse`), nie als stiller Erfolg.
final class TMDBRoutedTransport: @unchecked Sendable {
    typealias Responder = @Sendable (URL) async throws -> TMDBTransport.Response

    private let lock = NSLock()
    private var routes: [(prefix: String, respond: Responder)] = []
    private var seen: [URL] = []

    func respond(_ prefix: String, status: Int = 200, data: Data, retryAfter: TimeInterval? = nil) {
        route(prefix) { _ in TMDBTransport.Response(statusCode: status, data: data, retryAfter: retryAfter) }
    }

    func respond(_ prefix: String, status: Int = 200, json: String, retryAfter: TimeInterval? = nil) {
        respond(prefix, status: status, data: Data(json.utf8), retryAfter: retryAfter)
    }

    func fail(_ prefix: String, with error: any Error) {
        route(prefix) { _ in throw error }
    }

    func route(_ prefix: String, _ respond: @escaping Responder) {
        lock.withLock {
            routes.removeAll { $0.prefix == prefix }
            routes.append((prefix, respond))
        }
    }

    /// Jede gesendete Adresse, in der Reihenfolge des Eintreffens.
    var urls: [URL] { lock.withLock { seen } }
    var paths: [String] { urls.map(\.path) }
    func count(prefix: String) -> Int { paths.filter { $0.hasPrefix(prefix) }.count }

    var transport: TMDBTransport {
        TMDBTransport { [self] url in
            let responder: Responder? = lock.withLock {
                seen.append(url)
                return routes.filter { url.path.hasPrefix($0.prefix) }.max { $0.prefix.count < $1.prefix.count }?.respond
            }
            guard let responder else { return TMDBTransport.Response(statusCode: 599, data: Data()) }
            return try await responder(url)
        }
    }
}

extension URL {
    /// Die Query-Parameter als Wörterbuch (letzter Wert gewinnt) — die Reihenfolge ist keine Zusage.
    var tmdbQuery: [String: String] {
        let items = URLComponents(url: self, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
    }
}

/// Merkt sich die Abdrücke, die als abgelehnt gemeldet wurden.
final class TMDBRejectionRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    var fingerprints: [String] { lock.withLock { values } }

    var report: TMDBKeyRejectionReport {
        { [self] fingerprint in lock.withLock { values.append(fingerprint) } }
    }
}

/// Zählt Ereignisse in der Reihenfolge ihres Eintreffens (für „vor der Folgesuche").
final class TMDBEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func append(_ event: String) { lock.withLock { values.append(event) } }
    var events: [String] { lock.withLock { values } }
}

extension TMDBRequestGate {
    /// Ein eigener Deckel je Test: ohne Mindestabstand (die Tests sollen nicht warten), die Drossel-
    /// pause nur dort lang, wo ein Test sie prüft.
    static func test(
        maxConcurrent: Int = 6, minimumSpacing: Duration = .zero, defaultThrottlePause: Duration = .seconds(10)
    ) -> TMDBRequestGate {
        TMDBRequestGate(
            maxConcurrent: maxConcurrent, minimumSpacing: minimumSpacing, defaultThrottlePause: defaultThrottlePause
        )
    }
}

extension TMDBAccess {
    /// Zugang mit Test-Schlüssel, eigenem Deckel und fester Sprache (nie `.current` — sonst hinge
    /// das Ergebnis vom Testgerät ab).
    static func test(
        _ router: TMDBRoutedTransport, recorder: TMDBRejectionRecorder? = nil, fingerprint: String = "fp-test",
        gate: TMDBRequestGate = .test(), language: MetadataContentLanguage = .german
    ) -> TMDBAccess {
        TMDBAccess(
            key: ResolvedTMDBKey(apiKey: tmdbTestKey, fingerprint: fingerprint),
            transport: router.transport, reportRejection: recorder?.report, gate: gate, language: language
        )
    }
}

enum TMDBStoreFixture {
    static func makeStore() throws -> (store: TMDBTitleStore, container: ModelContainer) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        return (TMDBTitleStore.make(modelContainer: container), container)
    }

    static func details(
        _ tmdbID: Int = 603,
        mediaType: TitleMediaType = .movie,
        imdbID: String? = "tt0133093",
        plotDeu: String? = "Deutscher Plot",
        plotEng: String? = "English plot",
        year: Int? = 1999,
        backdrop: String? = "https://image.tmdb.org/t/p/w1280/b.jpg",
        poster: String? = "https://image.tmdb.org/t/p/w500/p.jpg",
        rating: String? = "8.2",
        voteCount: Int? = 25_000,
        full: Bool = true,
        artworkLanguage: String? = MetadataContentLanguage.german.rawValue
    ) -> TMDBTitleDetails {
        TMDBTitleDetails(
            tmdbID: tmdbID, mediaType: mediaType, imdbID: full ? imdbID : nil,
            posterURL: poster, backdropURL: backdrop,
            plotDeu: plotDeu, plotEng: full ? plotEng : nil, genre: full ? "Action" : nil, year: year,
            rating: rating, voteCount: voteCount, matchedTitle: "Matrix", matchedOriginalTitle: "The Matrix",
            hasFullDetails: full, artworkLanguage: artworkLanguage
        )
    }

    static func identity(
        _ title: String = "The Matrix", _ mediaType: TitleMediaType = .movie, id: Int? = nil
    ) throws -> EnrichmentIdentity {
        try #require(EnrichmentIdentity(title: title, mediaType: mediaType, providerTMDBID: id))
    }
}
