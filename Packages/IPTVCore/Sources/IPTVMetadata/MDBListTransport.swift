import Foundation

/// Transport des MDBList-Clients (B-909). Gleiche Lage wie `TMDBTransport`: Der Client muss 401, 403,
/// 404 und 429 unterscheiden und Wartezeit sowie Kontingent aus den Kopfzeilen lesen — das
/// `HTTPTransport` wirft bei jedem Nicht-2xx ohne Status. Als Closure injizierbar.
///
/// **Der Schlüssel steht in der Adresse.** Ephemere Sitzung ohne Cookies und ohne URL-Cache, keine
/// Weiterleitung (`RedirectRefusal`), **kein Logger**.
public struct MDBListTransport: Sendable {
    public struct Response: Sendable, Equatable {
        public var statusCode: Int
        public var data: Data
        /// `Retry-After` in Sekunden, falls der Server ihn als Zahl nennt.
        public var retryAfter: TimeInterval?
        /// `X-RateLimit-Limit`, roh. Nur an Titelantworten.
        public var rateLimitLimit: Int?
        /// `X-RateLimit-Remaining`, roh.
        public var rateLimitRemaining: Int?
        /// `X-RateLimit-Reset` in Unix-Sekunden, roh.
        public var rateLimitReset: Int?

        public init(
            statusCode: Int, data: Data, retryAfter: TimeInterval? = nil,
            rateLimitLimit: Int? = nil, rateLimitRemaining: Int? = nil, rateLimitReset: Int? = nil
        ) {
            self.statusCode = statusCode
            self.data = data
            self.retryAfter = retryAfter
            self.rateLimitLimit = rateLimitLimit
            self.rateLimitRemaining = rateLimitRemaining
            self.rateLimitReset = rateLimitReset
        }
    }

    public var send: @Sendable (URL) async throws -> Response

    public init(send: @escaping @Sendable (URL) async throws -> Response) {
        self.send = send
    }

    /// Obergrenze einer Antwort. Die gemessenen Titelantworten liegen bei höchstens ~6 KB (Spike); der
    /// Deckel schützt nur vor Unsinn.
    static let byteLimit = 512 * 1024

    /// Zeitlimit je Abruf in Sekunden.
    static let requestTimeout: TimeInterval = 8

    /// Produktiver Transport (Sitzung wie bei TMDB: ephemer, ohne Cookies, ohne Cache).
    public static let live = MDBListTransport { url in
        do {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = requestTimeout
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (byteStream, response) = try await liveSession.bytes(for: request, delegate: RedirectRefusal.shared)
            defer { byteStream.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            let data = try await readLimited(byteStream, expectedLength: http.expectedContentLength)
            return Response(
                statusCode: http.statusCode, data: data,
                retryAfter: TMDBTransport.retryAfterSeconds(http.value(forHTTPHeaderField: "Retry-After")),
                rateLimitLimit: integerHeader(http.value(forHTTPHeaderField: "X-RateLimit-Limit")),
                rateLimitRemaining: integerHeader(http.value(forHTTPHeaderField: "X-RateLimit-Remaining")),
                rateLimitReset: integerHeader(http.value(forHTTPHeaderField: "X-RateLimit-Reset"))
            )
        } catch {
            // Abbruchvertrag B-612: ein abgebrochener Task bleibt `CancellationError`.
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    /// Begrenztes Lesen — die Mechanik von `TMDBTransport.readLimited`, nur mit dem Fehler dieses
    /// Clients statt eines TMDB-Fehlers.
    static func readLimited<Bytes: AsyncSequence>(
        _ bytes: Bytes, expectedLength: Int64, limit: Int = byteLimit, bufferSize: Int = 64 * 1024
    ) async throws -> Data where Bytes.Element == UInt8 {
        do {
            return try await TMDBTransport.readLimited(
                bytes, expectedLength: expectedLength, limit: limit, bufferSize: bufferSize
            )
        } catch TMDBError.badResponse {
            throw MDBListError.badResponse
        }
    }

    /// Eine ganze, nicht negative Zahl aus einer Kopfzeile; sonst `nil`. Eine Kommazahl wird abgeschnitten.
    static func integerHeader(_ header: String?) -> Int? {
        guard let text = header?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if let value = Int(text) { return value >= 0 ? value : nil }
        if let value = Double(text), value.isFinite, value >= 0, value < Double(Int.max) { return Int(value) }
        return nil
    }

    private static let liveSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()
}
