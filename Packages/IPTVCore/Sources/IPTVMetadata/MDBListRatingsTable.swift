import Foundation
import IPTVModels
import SwiftData

/// Was der Wertungsspeicher zu einem Werk weiß.
public struct MDBListStoredRatings: Sendable, Equatable {
    /// `nil`, wenn MDBList den Titel nicht kennt (`isUnknown`).
    public var ratings: ExternalRatings?
    public var fetchedAt: Date
    /// MDBList kennt den Titel nicht (`404`).
    public var isUnknown: Bool

    public init(ratings: ExternalRatings?, fetchedAt: Date, isUnknown: Bool) {
        self.ratings = ratings
        self.fetchedAt = fetchedAt
        self.isUnknown = isUnknown
    }
}

/// Die Zeilen der MDBList-Wertungen (B-909) als **synchrone** Funktionen über einem übergebenen
/// `ModelContext`. **Kein eigener Actor**: Den Kontext besitzt allein
/// `MDBListService`, und jeder schreibende Aufruf geschieht dort im zugelassenen Abschnitt ohne `await`.
///
/// Der Speicherweg ist `saveUnlessResetting()` — er trägt die Reset-Zusage (`ResetWriteCoverage`) auch dann,
/// wenn eine Sperre mitten in einem Abschnitt zufällt: Der Aufruf wirft, die Mutation wird zurückgerollt.
///
/// **Frische entscheidet der Aufrufer** (`MDBListFreshness`); die Tabelle liefert auch Veraltetes, denn eine
/// alte IMDb-Wertung ist besser als keine.
struct MDBListRatingsTable {
    /// Fassung der Nutzlast-Kodierung. Eine andere zählt beim Lesen als „nicht vorhanden“.
    static let payloadVersion = 1

    /// Zeilendeckel (Regel 7).
    static let rowLimit = 2_000

    /// Höchstens so viele Zeilen löscht eine Bereinigung auf einmal.
    static let trimBatchSize = 500

    let context: ModelContext

    // MARK: - Lesen

    /// `nil`, wenn es keine Zeile gibt oder ihre Nutzlast unlesbar ist (unbekannte Fassung, kaputte Daten).
    func cached(tmdbID: Int, mediaType: TitleMediaType) throws -> MDBListStoredRatings? {
        guard let row = try existingRow(tmdbID: tmdbID, mediaType: mediaType) else { return nil }
        if row.isUnknown {
            return MDBListStoredRatings(ratings: nil, fetchedAt: row.fetchedAt, isUnknown: true)
        }
        guard row.payloadVersion == Self.payloadVersion, let payload = row.payload,
              let ratings = try? JSONDecoder().decode(ExternalRatings.self, from: payload)
        else { return nil }
        return MDBListStoredRatings(ratings: ratings, fetchedAt: row.fetchedAt, isUnknown: false)
    }

    // MARK: - Schreiben

    /// Upsert der Wertungen eines Werks.
    func store(_ ratings: ExternalRatings, tmdbID: Int, mediaType: TitleMediaType, fetchedAt: Date = Date()) throws {
        guard tmdbID > 0 else { return }
        let payload = try JSONEncoder().encode(ratings)
        let row = try row(tmdbID: tmdbID, mediaType: mediaType)
        row.payload = payload
        row.payloadVersion = Self.payloadVersion
        row.isUnknown = false
        row.fetchedAt = fetchedAt
        try commitAndTrim()
    }

    /// Merkt, dass MDBList das Werk nicht kennt. Ersetzt vorhandene Wertungen.
    func storeUnknown(tmdbID: Int, mediaType: TitleMediaType, fetchedAt: Date = Date()) throws {
        guard tmdbID > 0 else { return }
        let row = try row(tmdbID: tmdbID, mediaType: mediaType)
        row.payload = nil
        row.payloadVersion = 0
        row.isUnknown = true
        row.fetchedAt = fetchedAt
        try commitAndTrim()
    }

    /// Löscht alle Zeilen („MDBList trennen“), in gedeckelten Stapeln.
    /// Anzahl der Zeilen (indexfrei, nur `fetchCount`).
    func count() throws -> Int {
        try context.fetchCount(FetchDescriptor<CachedMDBListRating>())
    }

    func removeAll() throws {
        while true {
            var descriptor = FetchDescriptor<CachedMDBListRating>()
            descriptor.fetchLimit = Self.trimBatchSize
            let rows = try context.fetch(descriptor)
            if rows.isEmpty { return }
            for row in rows { context.delete(row) }
            try context.saveUnlessResetting()
        }
    }

    // MARK: - Intern

    private func existingRow(tmdbID: Int, mediaType: TitleMediaType) throws -> CachedMDBListRating? {
        let key = CachedMDBListRating.workKey(tmdbID: tmdbID, mediaTypeRawValue: mediaType.rawValue)
        var descriptor = FetchDescriptor<CachedMDBListRating>(predicate: #Predicate { $0.workKey == key })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    /// Die Zeile des Werks; eine neue, schon eingefügte, wenn es keine gibt.
    private func row(tmdbID: Int, mediaType: TitleMediaType) throws -> CachedMDBListRating {
        if let row = try existingRow(tmdbID: tmdbID, mediaType: mediaType) { return row }
        let row = CachedMDBListRating(tmdbID: tmdbID, mediaTypeRawValue: mediaType.rawValue)
        context.insert(row)
        return row
    }

    /// Speichert über den reset-getorten Weg und räumt danach auf den Zeilendeckel auf: älteste Zeilen
    /// (nach `fetchedAt`, indexgestützt) zuerst, höchstens ein Stapel je Aufruf.
    private func commitAndTrim() throws {
        try context.saveUnlessResetting()
        let count = try context.fetchCount(FetchDescriptor<CachedMDBListRating>())
        guard count > Self.rowLimit else { return }
        var descriptor = FetchDescriptor<CachedMDBListRating>(sortBy: [SortDescriptor(\.fetchedAt)])
        descriptor.fetchLimit = min(count - Self.rowLimit, Self.trimBatchSize)
        for row in try context.fetch(descriptor) { context.delete(row) }
        try context.saveUnlessResetting()
    }
}
