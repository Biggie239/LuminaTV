import Foundation
@testable import IPTVMetadata

/// Erfundener Schlüssel — kein echter. Lang und eindeutig genug, um ihn in Texten wiederzufinden.
let mdblistTestKey = "zzkey0testkey1only2fake3"

/// Zeichnet jede gesendete Adresse auf und antwortet mit einer festen Antwort oder einem Fehler.
final class MDBListRecordingTransport: @unchecked Sendable {
    typealias Responder = @Sendable (URL) async throws -> MDBListTransport.Response

    private let lock = NSLock()
    private var seen: [URL] = []
    private let responder: Responder

    init(_ responder: @escaping Responder) { self.responder = responder }

    convenience init(
        status: Int = 200, json: String = "{}", retryAfter: TimeInterval? = nil,
        limit: Int? = nil, remaining: Int? = nil, reset: Int? = nil
    ) {
        self.init { _ in
            MDBListTransport.Response(
                statusCode: status, data: Data(json.utf8), retryAfter: retryAfter,
                rateLimitLimit: limit, rateLimitRemaining: remaining, rateLimitReset: reset
            )
        }
    }

    var urls: [URL] { lock.withLock { seen } }

    var transport: MDBListTransport {
        MDBListTransport { [self] url in
            lock.withLock { seen.append(url) }
            return try await responder(url)
        }
    }

    func client(key: String = mdblistTestKey) -> MDBListClient {
        MDBListClient(apiKey: key, transport: transport)
    }
}

/// Titeldaten aus dem Spike vom 2026-11-23 (reine Titelantworten, keine Kontodaten).
enum MDBListFixtures {
    static let movieRatings = """
    [{"source":"imdb","value":8.7,"score":87,"votes":2295595,"url":172},
     {"source":"metacritic","value":73,"score":73,"votes":36,"url":"/the-matrix"},
     {"source":"metacriticuser","value":8.9,"score":89.0,"votes":1886,"url":null},
     {"source":"trakt","value":87,"score":87,"votes":62430,"url":null},
     {"source":"tomatoes","value":83,"score":83,"votes":209,"url":"/m/matrix","fresh":1},
     {"source":"popcorn","value":85,"score":85,"votes":250000,"url":"/m/matrix"},
     {"source":"tmdb","value":82,"score":82,"votes":29325,"url":null},
     {"source":"letterboxd","value":4.2,"score":84,"votes":3221040,"url":"/film/the-matrix/"},
     {"source":"rogerebert","value":3.0,"score":null,"votes":null,"url":"the-matrix-1999"},
     {"source":"myanimelist","value":null,"score":null,"votes":null,"url":null}]
    """

    static let showRatings = """
    [{"source":"imdb","value":9.5,"score":95,"votes":2707683,"url":26},
     {"source":"metacritic","value":87,"score":87,"votes":98,"url":"/breaking-bad"},
     {"source":"metacriticuser","value":9.4,"score":94.0,"votes":19552,"url":null},
     {"source":"trakt","value":93,"score":93,"votes":75373,"url":null},
     {"source":"tomatoes","value":96,"score":96,"votes":250,"url":"/tv/breaking_bad","fresh":1},
     {"source":"popcorn","value":97,"score":97,"votes":25000,"url":"/tv/breaking_bad"},
     {"source":"tmdb","value":89,"score":89,"votes":19145,"url":null},
     {"source":"letterboxd","value":null,"score":null,"votes":null,"url":null},
     {"source":"rogerebert","value":null,"score":null,"votes":null,"url":null},
     {"source":"myanimelist","value":null,"score":null,"votes":null,"url":null}]
    """

    static func title(ratings: String) -> String {
        #"{"title":"Erfunden","year":1999,"ratings":\#(ratings),"streams":[]}"#
    }

    static var movie: String { title(ratings: movieRatings) }
    static var show: String { title(ratings: showRatings) }

    /// Erfundenes Minimal-JSON eines Kontoabrufs (nicht die echte Antwort).
    static func account(
        username: String = "erfundener_nutzer", limit: Int = 1000, remaining: Int = 997, reset: Int = 1_795_478_400
    ) -> String {
        """
        {"username":"\(username)","name":null,"plan":"Free","store_account_token":"erfundenes-token",
         "rate_limit":\(limit),"rate_limit_remaining":\(remaining),"rate_limit_reset":\(reset)}
        """
    }
}
