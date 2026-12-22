import Foundation

/// Wertungen eines Titels von IMDb, Rotten Tomatoes (Kritiker), Metacritic und Letterboxd — so, wie
/// MDBList sie liefert (B-909). Jede ist optional; was fehlt, null oder außerhalb seiner Skala ist,
/// ist `nil`. **Keine Formatierung hier** — die geschieht zur Anzeige und nach Gerätesprache.
///
/// Gespeichert wird genau dieser Wert (kodiert, versioniert), nie die ganze MDBList-Antwort.
public struct ExternalRatings: Sendable, Equatable, Codable {
    public struct IMDb: Sendable, Equatable, Codable {
        /// 0 (ausgeschlossen) bis 10.
        public var value: Double
        public var votes: Int?

        public init(value: Double, votes: Int? = nil) {
            self.value = value
            self.votes = votes
        }
    }

    public var imdb: IMDb?
    /// Kritikerwertung in Prozent, 1 bis 100. Die Publikumswertung wird nicht gelesen (F4).
    public var rottenTomatoes: Int?
    /// 1 bis 100.
    public var metacritic: Int?
    /// 0 (ausgeschlossen) bis 5.
    public var letterboxd: Double?

    public init(imdb: IMDb? = nil, rottenTomatoes: Int? = nil, metacritic: Int? = nil, letterboxd: Double? = nil) {
        self.imdb = imdb
        self.rottenTomatoes = rottenTomatoes
        self.metacritic = metacritic
        self.letterboxd = letterboxd
    }

    public var isEmpty: Bool {
        imdb == nil && rottenTomatoes == nil && metacritic == nil && letterboxd == nil
    }
}

extension ExternalRatings {
    /// Zahlenregel je Dienst (Plan 7.1): `nil` für alles außerhalb der Skala, `null`, 0, negativ oder
    /// nicht endlich. Rotten Tomatoes und Metacritic werden auf ganze Zahlen gerundet; wer dabei auf
    /// 0 fiele, entfällt ebenfalls.
    static func imdbValue(_ raw: Double?) -> Double? { scaled(raw, upTo: 10) }
    static func letterboxdValue(_ raw: Double?) -> Double? { scaled(raw, upTo: 5) }
    static func percentValue(_ raw: Double?) -> Int? {
        guard let value = scaled(raw, upTo: 100) else { return nil }
        let rounded = Int(value.rounded())
        return rounded >= 1 ? rounded : nil
    }

    private static func scaled(_ raw: Double?, upTo maximum: Double) -> Double? {
        guard let raw, raw.isFinite, raw > 0, raw <= maximum else { return nil }
        return raw
    }
}
