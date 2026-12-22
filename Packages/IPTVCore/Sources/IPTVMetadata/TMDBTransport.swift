import Foundation

/// Transport des TMDB-Clients (B-902).
///
/// **Warum nicht `HTTPTransport`:** Der Client muss 401, 404 und 429 unterscheiden und bei 429 die
/// Wartezeit (`Retry-After`) lesen. `HTTPTransport.data` wirft bei jedem Nicht-2xx ein
/// `URLError(.badServerResponse)` ohne Status und ohne Kopfzeilen. Als Closure injizierbar, damit
/// Tests mit Fixtures arbeiten.
public struct TMDBTransport: Sendable {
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

    public var send: @Sendable (URL) async throws -> Response

    public init(send: @escaping @Sendable (URL) async throws -> Response) {
        self.send = send
    }

    /// Obergrenze einer Antwort. Die größte erwartete (Detail mit `append_to_response` samt aller
    /// Übersetzungen) liegt weit darunter; der Deckel schützt nur vor Unsinn.
    static let byteLimit = 4 * 1024 * 1024

    /// Produktiver Transport. Ephemere Sitzung ohne Cookies und ohne URL-Cache: Die Adresse trägt
    /// den Schlüssel, sie darf auf keiner Platte landen. Der Body wird **begrenzt gelesen**.
    public static let live = TMDBTransport { url in
        do {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 30
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (byteStream, response) = try await liveSession.bytes(for: request, delegate: RedirectRefusal.shared)
            defer { byteStream.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            let data = try await readLimited(
                byteStream, expectedLength: http.expectedContentLength, limit: byteLimit
            )
            return Response(
                statusCode: http.statusCode, data: data,
                retryAfter: retryAfterSeconds(http.value(forHTTPHeaderField: "Retry-After"))
            )
        } catch {
            // Abbruchvertrag B-612: ein abgebrochener Task bleibt `CancellationError`.
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    /// Liest höchstens `limit` Bytes (Mechanik des früheren
    /// `TVDBTransport.readLimited`). Eine angekündigte Überlänge bricht vor dem ersten Byte ab; ohne oder mit zu
    /// kleiner `Content-Length` greift der laufende Zähler.
    static func readLimited<Bytes: AsyncSequence>(
        _ bytes: Bytes, expectedLength: Int64, limit: Int, bufferSize: Int = 64 * 1024
    ) async throws -> Data where Bytes.Element == UInt8 {
        if expectedLength > Int64(limit) { throw TMDBError.badResponse }
        var data = Data()
        if expectedLength > 0 { data.reserveCapacity(Int(expectedLength)) }
        var buffer = [UInt8]()
        buffer.reserveCapacity(min(bufferSize, limit))
        for try await byte in bytes {
            if data.count + buffer.count >= limit { throw TMDBError.badResponse }
            buffer.append(byte)
            if buffer.count >= bufferSize {
                data.append(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        data.append(contentsOf: buffer)
        return data
    }

    /// Nur die Sekundenform von `Retry-After`; die Datumsform nutzt TMDB nicht.
    static func retryAfterSeconds(_ header: String?) -> TimeInterval? {
        guard let header, let seconds = Int(header.trimmingCharacters(in: .whitespaces)), seconds >= 0 else {
            return nil
        }
        return TimeInterval(seconds)
    }

    private static let liveSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()
}

/// Lehnt jede HTTP-Weiterleitung ab (B-902). Die Anfragen an TMDB und an den
/// Schlüssel-Dienst tragen den Schlüssel in der Adresse beziehungsweise Bescheinigung, Kennung und
/// Challenge im Körper; ein Redirect — etwa bei Fehlkonfiguration der Gegenstelle — trüge sie an einen
/// anderen Host. Abgelehnt kommt die 3xx-Antwort selbst zurück und wird wie jeder andere Status
/// behandelt (kein Treffer, `unavailable`).
public final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
    public static let shared = RedirectRefusal()

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
