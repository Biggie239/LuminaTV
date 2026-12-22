import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Kombinatorischer Test von `TMDBLookup.resolve` (B-902): statt weiterer Einzelfälle das
/// ganze Eingabe-Alphabet. Jede Kombination läuft gegen einen eigenen Speicher und einen Stub, der jede
/// Anfrage samt Antwort mitschreibt; danach werden die Invarianten geprüft und **alle** Verletzungen
/// gesammelt (nicht nur die erste).
///
/// Invarianten:
/// 1. höchstens 3 HTTP-Anfragen je `resolve`;
/// 2. keine Nummer wird per Detail-Pfad zweimal angefragt;
/// 3. eine gelieferte `details.tmdbID` hat im selben Durchlauf keine 404 bekommen;
/// 4. `onRejectedProviderKey`: höchstens einmal, vor der ersten Suche, nur wenn 603 wirklich 404 lieferte;
/// 5. Ausgang ist `Resolution` oder `TMDBError`/`CancellationError`;
/// 6. keine Zeile einer 404-Nummer wird geschrieben;
/// 7. nach der Rückweisung der Kennung (404 auf 603 bei Kennung) ist die nächste Anfrage die Suche oder es
///    folgt keine: Eine Namens-Teilzeile wird nicht vervollständigt, sie bleibt nur Rückfall (Plan 10.3;
///    `TMDBLookup.resolveFromCache` und `resolveByProviderID`).
/// Dazu getrennt (5b): Teil-Zeile bei `requiresFullDetails` ohne `completionError`.
///
/// Die Fälle laufen über den Klassen-Treiber (`TMDBClassDriver`): Fälle, die in allen tatsächlich
/// gelesenen Antworten übereinstimmen, teilen eine Ausführung; geprüft wird trotzdem jeder Fall.
/// `TMDBLookupExhaustiveTests` führt jeden Fall echt aus und gleicht ihn mit seiner Klasse ab.
@Suite struct TMDBLookupCombinatorialTests {
    private typealias Fixture = TMDBStoreFixture

    // MARK: - Alphabet

    enum Reply: String, CaseIterable, Sendable { case ok, notFound, throttled }
    enum RowCache: String, CaseIterable, Sendable { case none, partial, full }
    enum NameCache: String, CaseIterable, Sendable { case none, partial700, full700, partial603 }
    enum Search: String, CaseIterable, Sendable { case noHit, hit604, hit700, hit603, throttled }

    struct Case: Sendable, CustomStringConvertible {
        let full: Bool
        let withID: Bool
        let cache603: RowCache
        let nameCache: NameCache
        let r603: Reply
        let r700: Reply
        let search: Search
        let r604: Reply

        var description: String {
            "full=\(full) id=\(withID) c603=\(cache603) name=\(nameCache) 603=\(r603) 700=\(r700) search=\(search) 604=\(r604)"
        }

        /// Alle Dimensionen außer den Antworten des Stubs. Der Zugang ist hier immer da; gäbe es ihn als
        /// Dimension, gehörte er hierher (K2): Er wirkt ohne jede Anfrage.
        var basis: Basis { Basis(full: full, withID: withID, cache603: cache603, nameCache: nameCache) }

        /// Die Antworten des Stubs, unter den Feldnamen, die `Stub` beim Lesen notiert.
        var answers: [String: String] {
            ["search": search.rawValue, "r603": r603.rawValue, "r700": r700.rawValue, "r604": r604.rawValue]
        }
    }

    /// Feste Erwartung des Klassen-Treibers: Jeder Fall ist abgedeckt, und so viele laufen echt.
    static let expectedCoverage = TMDBClassDriver.Coverage(cases: 4_320, executions: 140)
    /// Dasselbe für den 5b-Test (nur `full = true`).
    static let expectedCoverageFull = TMDBClassDriver.Coverage(cases: 2_160, executions: 110)

    static let cases: [Case] = {
        var result: [Case] = []
        for full in [true, false] {
            for withID in [true, false] {
                for cache603 in RowCache.allCases where withID || cache603 == .none {
                    for nameCache in NameCache.allCases {
                        for r603 in Reply.allCases {
                            for r700 in Reply.allCases {
                                for search in Search.allCases {
                                    for r604 in Reply.allCases {
                                        result.append(Case(
                                            full: full, withID: withID, cache603: cache603, nameCache: nameCache,
                                            r603: r603, r700: r700, search: search, r604: r604
                                        ))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return result
    }()

    // MARK: - Stub

    struct Logged: Sendable, Equatable, CustomStringConvertible {
        let path: String
        let withAppend: Bool
        let status: Int

        var description: String { path + (withAppend ? "[full]" : "") + "→\(status)" }
    }

    /// Ein Aufruf von `onRejectedProviderKey`: welche Kennung, nach wie vielen Suchanfragen (typisiert).
    struct Rejection: Sendable, Equatable, CustomStringConvertible {
        let id: Int
        let searchesBefore: Int

        var description: String { "rejected(\(id))@search=\(searchesBefore)" }
    }

    final class Stub: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [Logged] = []
        private var events: [Rejection] = []
        let replies: [Int: Reply]
        let search: Search
        let partialData: Data
        let fullData: Data
        /// Gelesene Antwortfelder — der Klassenschlüssel des Treibers (K1), auch für
        /// `TMDBEnrichmentCombinatorialTests`.
        let reads: TMDBAnswerReads

        init(replies: [Int: Reply], search: Search, partialData: Data, fullData: Data, reads: TMDBAnswerReads) {
            self.replies = replies
            self.search = search
            self.partialData = partialData
            self.fullData = fullData
            self.reads = reads
        }

        var log: [Logged] { lock.withLock { entries } }
        var callbackEvents: [Rejection] { lock.withLock { events } }

        func noteRejected(_ key: EnrichmentIdentity.ProviderKey) {
            lock.withLock {
                events.append(Rejection(id: key.id, searchesBefore: entries.filter { $0.path.hasPrefix("/3/search") }.count))
            }
        }

        var transport: TMDBTransport {
            TMDBTransport { [self] url in
                let append = url.tmdbQuery["append_to_response"] != nil
                let response = answer(path: url.path, append: append)
                lock.withLock { entries.append(Logged(path: url.path, withAppend: append, status: response.statusCode)) }
                return response
            }
        }

        private func answer(path: String, append: Bool) -> TMDBTransport.Response {
            if path == "/3/search/movie" {
                reads.note("search", search.rawValue)
                switch search {
                case .noHit: return .init(statusCode: 200, data: Data(#"{"results":[]}"#.utf8))
                case .throttled: return .init(statusCode: 429, data: Data("{}".utf8))
                case .hit604: return .init(statusCode: 200, data: searchBody(604))
                case .hit700: return .init(statusCode: 200, data: searchBody(700))
                case .hit603: return .init(statusCode: 200, data: searchBody(603))
                }
            }
            let parts = path.split(separator: "/")
            guard parts.count == 3, parts[0] == "3", parts[1] == "movie", let id = Int(parts[2]),
                  let reply = replies[id] else { return .init(statusCode: 599, data: Data()) }
            reads.note("r\(id)", reply.rawValue)
            switch reply {
            case .ok: return .init(statusCode: 200, data: body(id: id, full: append))
            case .notFound: return .init(statusCode: 404, data: Data(#"{"status_code":34,"success":false}"#.utf8))
            case .throttled: return .init(statusCode: 429, data: Data("{}".utf8))
            }
        }

        private func searchBody(_ id: Int) -> Data {
            Data(#"{"results":[{"id":\#(id),"title":"The Matrix","release_date":"1999-03-30"}]}"#.utf8)
        }

        private func body(id: Int, full: Bool) -> Data {
            guard var object = (try? JSONSerialization.jsonObject(with: full ? fullData : partialData)) as? [String: Any],
                  let data = { tmdbPersonalize(&object, id: id, full: full); return try? JSONSerialization.data(withJSONObject: object) }()
            else { return Data() }
            return data
        }
    }

    // MARK: - Invarianten

    private func violations(of o: Outcome) -> [(Int, String)] {
        var found: [(Int, String)] = []
        let detailLog = o.log.filter { !$0.path.hasPrefix("/3/search") }
        let dead = Set(o.log.filter { $0.status == 404 }.compactMap { Int($0.path.split(separator: "/").last ?? "") })

        if o.log.count > 3 { found.append((1, "\(o.log.count) Anfragen")) }

        let numbers = detailLog.compactMap { Int($0.path.split(separator: "/").last ?? "") }
        for number in Set(numbers) where numbers.filter({ $0 == number }).count > 1 {
            found.append((2, "Nummer \(number) mehrfach per Detail angefragt"))
        }
        if let id = o.result?.details?.tmdbID, dead.contains(id) {
            found.append((3, "details.tmdbID \(id) lieferte 404"))
        }

        let rejectedCalls = o.callbacks
        if rejectedCalls.count > 1 { found.append((4, "\(rejectedCalls.count)× gerufen")) }
        if rejectedCalls.contains(where: { $0.searchesBefore != 0 }) { found.append((4, "nach einer Suche gerufen")) }
        if !rejectedCalls.isEmpty, !dead.contains(603) { found.append((4, "gerufen, obwohl 603 nicht 404 lieferte")) }
        if o.log.contains(where: { $0.status == 599 }) { found.append((5, "Teststub: unbekannter Pfad")) }

        if o.foreignError { found.append((5, "fremder Fehlertyp: \(o.thrown.map { "\($0)" } ?? "?")")) }
        if o.result == nil && o.thrown == nil { found.append((5, "weder Ergebnis noch Fehler")) }

        if !o.writtenDead.isEmpty { found.append((6, "Zeile(n) \(o.writtenDead) nach 404 geschrieben")) }
        found += requestAfterRejection(o)
        return found
    }

    /// Invariante 7: Nach der Kennungs-404 kommt die Suche (oder nichts) — keine Vervollständigung einer Namens-Teilzeile.
    private func requestAfterRejection(_ o: Outcome) -> [(Int, String)] {
        guard o.c.withID, let rejected = o.log.firstIndex(where: { $0.path == "/3/movie/603" && $0.status == 404 }),
              rejected + 1 < o.log.count, !o.log[rejected + 1].path.hasPrefix("/3/search") else { return [] }
        return [(7, "nach der Kennungs-404 folgt \(o.log[rejected + 1]) statt der Suche")]
    }

    /// 5b: Teil-Zeile ohne Fehlerangabe bei verlangten Volldetails; `searchFallback` ist der erlaubte Fall.
    enum PartialNote: String { case searchFallback = "Suche ohne Treffer mit Rückfall", withoutSearch = "OHNE Suche (unerwartet)" }

    private func partialWithoutError(_ o: Outcome) -> PartialNote? {
        guard o.c.full, let result = o.result, let details = result.details, !details.hasFullDetails,
              result.completionError == nil else { return nil }
        let searchedWithoutHit = o.log.contains { $0.path.hasPrefix("/3/search") && $0.status == 200 }
        return searchedWithoutHit ? .searchFallback : .withoutSearch
    }

    // MARK: - Tests

    @Test func theAlphabetHasTheExpectedSize() {
        // 2 (voll) × [mit Kennung: 3 × 4; ohne: 1 × 4] × 3 × 3 × 5 × 3
        #expect(Self.cases.count == 2 * (3 * 4 + 1 * 4) * 3 * 3 * 5 * 3)
    }

    @Test func everyCombinationHoldsTheInvariants() async throws {
        let partialData = try tmdbFixture("tmdb2-movie-partial")
        let fullData = try tmdbFixture("tmdb2-movie-full")
        var byInvariant: [Int: [String]] = [:]
        var noteCounts: [PartialNote: Int] = [:]
        var rejectedMissing = 0

        let coverage = try await TMDBClassDriver.run(
            Self.cases, basis: \.basis, answers: \.answers,
            execute: { c, reads in try await run(c, reads: reads, partialData: partialData, fullData: fullData) },
            evaluate: { c, shared in
                let outcome = shared.rebound(to: c)
                for (invariant, text) in violations(of: outcome) {
                    byInvariant[invariant, default: []].append(
                        "[\(c)] \(text) | \(outcome.paths) | \(outcome.thrown.map { "\($0)" } ?? "Resolution")"
                    )
                }
                if let note = partialWithoutError(outcome) { noteCounts[note, default: 0] += 1 }
                if c.withID, outcome.log.contains(where: { $0.path == "/3/movie/603" && $0.status == 404 }),
                   outcome.callbacks.isEmpty { rejectedMissing += 1 }
            }
        )
        #expect(coverage == Self.expectedCoverage, "Klassen-Treiber: \(coverage)")

        let total = byInvariant.values.reduce(0) { $0 + $1.count }
        var report = "\(Self.cases.count) Kombinationen, \(total) Verletzungen"
        for invariant in byInvariant.keys.sorted() {
            let list = byInvariant[invariant] ?? []
            report += "\n\nInvariante \(invariant): \(list.count) Fälle (erste 25)\n" + list.prefix(25).joined(separator: "\n")
        }
        let notes = noteCounts.map { "\($0.key.rawValue): \($0.value)" }.sorted()
        report += "\n\nNotiz: Teil-Zeile ohne Fehler bei full=true: \(notes); 603=404 ohne Rückruf bei Kennung: \(rejectedMissing)"
        #expect(total == 0, Comment(rawValue: report))
    }

    /// 5b — getrennt, damit die Entscheidung („gewollt?") beim Koordinator liegt und die Liste vollständig ist.
    @Test func partialRowsWithoutErrorAreOnlyTheSearchFallback() async throws {
        let partialData = try tmdbFixture("tmdb2-movie-partial")
        let fullData = try tmdbFixture("tmdb2-movie-full")
        var unexpected: [String] = []
        var fallback = 0

        let coverage = try await TMDBClassDriver.run(
            Self.cases.filter(\.full), basis: \.basis, answers: \.answers,
            execute: { c, reads in try await run(c, reads: reads, partialData: partialData, fullData: fullData) },
            evaluate: { c, shared in
                let outcome = shared.rebound(to: c)
                guard let note = partialWithoutError(outcome) else { return }
                if note == .searchFallback { fallback += 1 } else {
                    unexpected.append("[\(c)] \(outcome.paths) | details=\(outcome.result?.details?.tmdbID ?? 0)")
                }
            }
        )
        #expect(coverage == Self.expectedCoverageFull, "Klassen-Treiber: \(coverage)")
        let report = "Rückfall nach Suche ohne Treffer: \(fallback); unerwartet ohne Suche: \(unexpected.count)\n"
            + unexpected.prefix(40).joined(separator: "\n")
        #expect(unexpected.isEmpty, Comment(rawValue: report))
    }
}

// MARK: - Lauf einer Kombination

extension TMDBLookupCombinatorialTests {

    struct Outcome {
        /// Der Fall, für den ausgewertet wird. Bei geteilter Ausführung setzt der Treiber-Aufrufer hier
        /// den eigenen Fall ein (`rebound(to:)`).
        private(set) var c: Case
        let log: [Logged]
        let result: TMDBLookup.Resolution?
        let thrown: TMDBThrown?
        let callbacks: [Rejection]
        let writtenDead: [Int]
        /// Zeilenstand nach dem Lauf, typisiert und ohne absolute Zeiten (K3).
        let rowState: [TMDBRowState]

        var foreignError: Bool { thrown?.isForeign == true }
        /// Nur für Meldungen.
        var paths: [String] { log.map(\.description) }

        func rebound(to other: Case) -> Outcome {
            var copy = self
            copy.c = other
            return copy
        }

        /// Was der Volllauf zwischen Fall und Klasse vergleicht: Protokoll, Ergebnis, Fehler, Rückrufe,
        /// Zeilenstand — alles typisiert.
        var observation: Observation {
            Observation(
                requests: log, result: result, thrown: thrown, callbacks: callbacks, writtenDead: writtenDead,
                rowState: rowState
            )
        }
    }

    struct Observation: Equatable, CustomStringConvertible {
        let requests: [Logged]
        let result: TMDBLookup.Resolution?
        let thrown: TMDBThrown?
        let callbacks: [Rejection]
        let writtenDead: [Int]
        let rowState: [TMDBRowState]

        var description: String {
            "\(requests) | \(result.map { "\($0)" } ?? thrown.map { "\($0)" } ?? "-") | Rückrufe \(callbacks) | Zeilen \(rowState)"
        }
    }

    /// Die Felder, an denen Invariante 6 ein Neuschreiben erkennt (seit B-902), typisiert statt als Text.
    private struct Content: Equatable {
        let searchKey: String?
        let alternateSearchKey: String?
        let hasFullDetails: Bool
        let plotDeu: String?

        init(_ columns: TMDBRowSnapshot.Columns) {
            searchKey = columns.searchKey
            alternateSearchKey = columns.alternateSearchKey
            hasFullDetails = columns.hasFullDetails
            plotDeu = columns.plotDeu
        }
    }

    private func rows(_ container: ModelContainer) throws -> [Int: TMDBRowSnapshot] {
        Dictionary(uniqueKeysWithValues: try TMDBRowSnapshot.all(in: container).map { ($0.columns.tmdbID, $0) })
    }

    func run(_ c: Case, reads: TMDBAnswerReads, partialData: Data, fullData: Data) async throws -> Outcome {
        let (store, container) = try Fixture.makeStore()
        let identity = try Fixture.identity("The Matrix", .movie, id: c.withID ? 603 : nil)
        let nameKey = identity.searchKey
        try await seed(c, store: store, nameKey: nameKey)
        let before = try rows(container)

        let stub = Stub(
            replies: [603: c.r603, 700: c.r700, 604: c.r604], search: c.search,
            partialData: partialData, fullData: fullData, reads: reads
        )
        let access = TMDBAccess(
            key: ResolvedTMDBKey(apiKey: tmdbTestKey, fingerprint: "fp"), transport: stub.transport,
            reportRejection: nil, gate: .test(defaultThrottlePause: .milliseconds(1)), language: .german
        )
        let lookup = TMDBLookup(access: access, store: store)

        var result: TMDBLookup.Resolution?
        var thrown: TMDBThrown?
        do {
            result = try await lookup.resolve(identity, requiresFullDetails: c.full) { key in
                stub.noteRejected(key)
            }
        } catch {
            thrown = TMDBThrown(error)
        }

        let after = try rows(container)
        let dead = Set(stub.log.filter { $0.status == 404 }.compactMap { Int($0.path.split(separator: "/").last ?? "") })
        // Wie seit B-902: Stempel und die vier Inhaltsfelder; die übrigen Spalten bleiben dem Volllauf vorbehalten.
        let writtenDead = dead.filter { id in
            guard let now = after[id] else { return false }
            return before[id].map { $0.fetchedAt == now.fetchedAt && Content($0.columns) == Content(now.columns) } != true
        }.sorted()
        let rowState = after.sorted { $0.key < $1.key }.map { id, row in TMDBRowState(row, before: before[id]) }
        return Outcome(
            c: c, log: stub.log, result: result, thrown: thrown, callbacks: stub.callbackEvents,
            writtenDead: writtenDead, rowState: rowState
        )
    }

    /// Legt die Zeilen des Falls an (Basis, ohne Netz).
    private func seed(_ c: Case, store: TMDBTitleStore, nameKey: String) async throws {
        let old = Date(timeIntervalSinceNow: -60)
        switch c.cache603 {
        case .none: break
        case .partial: try await store.store(Fixture.details(603, full: false), fetchedAt: old)
        case .full: try await store.store(Fixture.details(603, full: true), fetchedAt: old)
        }
        switch c.nameCache {
        case .none: break
        case .partial700: try await store.store(Fixture.details(700, full: false), searchKey: nameKey, fetchedAt: old)
        case .full700: try await store.store(Fixture.details(700, full: true), searchKey: nameKey, fetchedAt: old)
        case .partial603: try await store.store(Fixture.details(603, full: false), searchKey: nameKey, fetchedAt: old)
        }
    }
}

/// Jedes Werk antwortet mit eigenen Angaben (Plakat, Laufzeit, Regie, Altersfreigabe tragen die Nummer),
/// damit vertauschte Zeilen oder reiche Angaben zweier Werke in `TMDBEnrichmentCombinatorialTests`
/// auffallen. Für `TMDBLookup` ändert das nichts: Er liest nur die Zeile.
func tmdbPersonalize(_ object: inout [String: Any], id: Int, full: Bool) {
    object["id"] = id
    object["poster_path"] = "/\(id).jpg"
    guard full else { return }
    object["runtime"] = id
    object["credits"] = ["cast": [["name": "Darsteller \(id)", "character": "Rolle"]], "crew": [["name": "Regie \(id)", "job": "Director"]]]
    object["release_dates"] = ["results": [["iso_3166_1": "DE", "release_dates": [["certification": "\(id)"]]]]]
}

extension TMDBLookupCombinatorialTests {
    /// Typisiert statt als Text: Zwei Basen sind genau dann gleich, wenn alle Felder gleich sind.
    struct Basis: Hashable {
        let full: Bool
        let withID: Bool
        let cache603: RowCache
        let nameCache: NameCache
    }
}
