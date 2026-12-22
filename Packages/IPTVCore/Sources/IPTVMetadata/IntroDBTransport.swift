import Foundation

/// Transport des IntroDB-Clients (B-907). Gleiche Lage wie `MDBListTransport`: Der Client muss 400 und 429
/// unterscheiden und `Retry-After` lesen. Als Closure injizierbar — sie bekommt die fertige Anfrage samt
/// Kopfzeilen, damit Tests sie prüfen können.
///
/// Ephemere Sitzung ohne Cookies und ohne URL-Cache, keine Weiterleitung (`IntroDBLiveCollector`), **kein Logger**
/// (die Adresse verriete die laufende Serie).
public struct IntroDBTransport: Sendable {
    public struct Response: Sendable, Equatable {
        public var statusCode: Int
        public var data: Data
        /// `Retry-After` in Sekunden, falls der Server ihn als Zahl nennt.
        public var retryAfter: TimeInterval?

        public init(statusCode: Int, data: Data, retryAfter: TimeInterval? = nil) {
            self.statusCode = statusCode
            self.data = data
            self.retryAfter = retryAfter
        }
    }

    /// Ein vorbereiteter Abruf in zwei Phasen: `start` setzt den Netzauftrag in Gang, `response`
    /// wartet auf seine Antwort. **Vertrag:** `start` wird synchron und genau einmal gerufen, und zwar dort, wo
    /// der Aufrufer unter seiner Sperre die Freigabe geprüft hat; `response` nie vor `start`.
    public struct Call: Sendable {
        public var start: @Sendable () -> Void
        public var response: @Sendable () async throws -> Response

        public init(
            start: @escaping @Sendable () -> Void, response: @escaping @Sendable () async throws -> Response
        ) {
            self.start = start
            self.response = response
        }
    }

    /// Bereitet die Anfrage vor, **ohne etwas zu senden**.
    public var prepare: @Sendable (URLRequest) -> Call

    public init(prepare: @escaping @Sendable (URLRequest) -> Call) {
        self.prepare = prepare
    }

    /// Obergrenze einer Antwort. Die gemessenen Antworten liegen unter 0,5 KB (Messung 2026-11-25).
    static let byteLimit = 64 * 1024

    /// Zeitlimit je Abruf in Sekunden.
    static let requestTimeout: TimeInterval = 8

    /// Produktiver Transport. Ein Datenauftrag mit eigenem Delegaten: `prepare` legt nur den Collector an,
    /// `start` legt den Auftrag an und setzt ihn fort, `response` wartet darauf. Liest höchstens `byteLimit`
    /// Bytes und folgt keiner Weiterleitung.
    public static let live = IntroDBTransport { request in
        let collector = IntroDBLiveCollector(limit: byteLimit)
        return Call(
            start: {
                let task = liveSession.dataTask(with: request)
                task.delegate = collector
                collector.start(task)
            },
            response: {
                do {
                    let response = try await withTaskCancellationHandler {
                        try await collector.result()
                    } onCancel: {
                        collector.cancel()
                    }
                    // Ein fertiger Erfolg in einem abgebrochenen Task zählt als Abbruch.
                    try Task.checkCancellation()
                    return response
                } catch {
                    // Abbruchvertrag B-612: ein abgebrochener Task bleibt `CancellationError`.
                    if Task.isCancelled { throw CancellationError() }
                    throw error
                }
            }
        )
    }

    /// Ephemere Sitzung: kein URL-Cache, kein Cookie-Speicher.
    static func makeSessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout
        return configuration
    }

    private static let liveSession = URLSession(configuration: makeSessionConfiguration())
}
