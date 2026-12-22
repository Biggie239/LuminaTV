import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Kombinatorischer Test von `TMDBEnrichment.detail` (B-902 PR 5a): statt weiterer
/// Einzelfälle das ganze Eingabe-Alphabet — Nachfolger von `TMDBLookupCombinatorialTests` für die Fassade.
/// Jede Kombination läuft gegen einen eigenen Speicher und denselben Stub (jede Anfrage samt Antwort wird
/// mitgeschrieben); danach werden die Invarianten geprüft und **alle** Verletzungen gesammelt.
///
/// Alphabet: Anbieter-Kennung {keine, 603} · Zeile unter der Kennung {keine, Teil, voll} · Zeile unter dem Namen
/// {keine, Teil-700, voll-700, Teil-603} · reiche Angaben {keine, gültig, nach Quellenaktualisierung veraltet} ·
/// Suche {kein Treffer, 603 (tot nach 404), 604, 700, gedrosselt} · Detailabruf je 603/700/604 {ok, 404, gedrosselt} ·
/// Zugang {da, fehlt}. Ohne Zugang sind Suche und Antworten bedeutungslos und werden festgehalten. Dazu
/// „Namenszeile neuer“ (700 eine Sekunde nach 603 gespeichert) nur für Kennung + Vollzeile 603 + Namenszeile 700.
///
/// Invarianten:
/// - **I1** Nie ein Treffer, dessen Nummer in diesem Durchlauf 404 lieferte.
/// - **I2** Die gelieferten reichen Angaben gehören zur Nummer und Medienart des gelieferten Treffers.
/// - **I3** Bei `isComplete` stammen Werkzeile **und** reiche Angaben aus dem gültigen Speicherstand
///   (keine Mischung aus Zuständen vor und nach einer Erneuerung).
/// - **I4** Anfragen: höchstens 3 für die Auflösung plus 1 zusätzlicher Detailabruf; 0, wenn alles Gültige im
///   Speicher liegt.
/// - **I6** Erwarteter Treffer: auf den Hauptpfaden steht der Treffer fest (gültige Kennung → 603; Kennung 404 →
///   Suchtreffer oder nichts; vollständiger gültiger Speicher; ohne Zugang der gespeicherte Stand).
/// - **I7** `onRejectedProviderKey` genau dann (einmal, vor jeder Suche), wenn die Anbieter-Kennung 404 bekam;
///   dabei Anfragereihenfolge: Kennung, Suche, Detail des Treffers.
/// - **I5** Ohne Zugang liefern gespeicherte Daten weiter einen Treffer; vollständig gespeicherte, gültige
///   Daten sind vollständig.
/// - **I8** Höchstens **ein** Ergänzungsabruf je Durchlauf (`TMDBLookup.resolveForDetail`): höchstens
///   ein Detailabruf auf eine Nummer, deren Vollzeile schon vor dem Lauf im Speicher lag, außer dem Abruf eines
///   Suchtreffers (er folgt unmittelbar auf die Suche). Sonst fragt nur der Ergänzungsabruf eine solche Nummer an:
///   Eine gültige Vollzeile beantwortet der Speicher, die Vervollständigung gilt nur Teil-Zeilen. Gesucht wird eine
///   gespeicherte Nummer etwa, wenn der Name nach dem Lesen über die Kennung an deren (danach toter) Zeile hängt.
///   Erreichbar ist ein zweiter Ergänzungsabruf nur mit „Namenszeile neuer“: Bei gleichem Stempel zeigt der Name
///   nach dem Lesen über die Kennung auf deren (danach tote) Zeile 603, und es wird gesucht.
/// - **I9** Nachabruf nach Kennungs-404 (`TMDBEnrichment.detail`, Nutzerentscheid 2026-12-01): Weist TMDB die Kennung
///   zurück, ohne dass ihre 404 der Ergänzungsabruf war, und liegt unter dem Namen die Vollzeile 700 ohne gültige
///   reiche Angaben, folgt als nächste Anfrage deren Ergänzungsabruf.
///
/// Die Fälle laufen über den Klassen-Treiber (`TMDBClassDriver`, Plan „Paket-Tests kürzen“, PR 3): Fälle, die
/// in allen tatsächlich gelesenen Antworten übereinstimmen, teilen eine Ausführung; geprüft wird trotzdem jeder
/// Fall mit seinem eigenen `Case`. `TMDBEnrichmentExhaustiveTests` führt jeden Fall echt aus und gleicht ihn mit
/// seiner Klasse ab.
@Suite struct TMDBEnrichmentCombinatorialTests {
    typealias Fixture = TMDBStoreFixture
    typealias Lookup = TMDBLookupCombinatorialTests

    enum RichState: String, CaseIterable, Sendable { case none, valid, stale }

    struct Case: Sendable, CustomStringConvertible {
        let withID: Bool
        let cache603: Lookup.RowCache
        let nameCache: Lookup.NameCache
        let rich: RichState
        let search: Lookup.Search
        let r603: Lookup.Reply
        let r700: Lookup.Reply
        let r604: Lookup.Reply
        let hasAccess: Bool
        /// Die Namenszeile 700 ist eine Sekunde neuer als die Zeile 603 (sonst gleicher Stempel, und bei Gleichstand
        /// gewinnt die kleinere Nummer). Nur dort, wo es wirkt (`hasNewerVariant`).
        var nameNewer = false

        var description: String {
            "id=\(withID) c603=\(cache603) name=\(nameCache)\(nameNewer ? "(neuer)" : "") rich=\(rich) search=\(search) "
                + "603=\(r603) 700=\(r700) 604=\(r604) access=\(hasAccess)"
        }

        /// Alle Dimensionen außer den Antworten des Stubs. Der Zugang gehört hierher (K2): Er wirkt ohne jede
        /// Anfrage — ohne ihn liest der Stub nie etwas, und der Fall endet am gespeicherten Stand.
        var basis: Basis {
            Basis(withID: withID, cache603: cache603, nameCache: nameCache, nameNewer: nameNewer, rich: rich, hasAccess: hasAccess)
        }

        /// Die Antworten des Stubs, unter den Feldnamen, die `Lookup.Stub` beim Lesen notiert.
        var answers: [String: String] {
            ["search": search.rawValue, "r603": r603.rawValue, "r700": r700.rawValue, "r604": r604.rawValue]
        }

        /// Alles Gültige liegt im Speicher: gültige Werkzeile (unter Kennung beziehungsweise Name) und gültige reiche Angaben.
        var isFullyCached: Bool {
            rich == .valid && ((withID && cache603 == .full) || (!withID && nameCache == .full700))
        }

        /// Gespeicherte Daten sind für diesen Durchlauf überhaupt erreichbar.
        var hasReachableStoredRow: Bool {
            (withID && cache603 != .none) || (!withID && nameCache != .none)
        }
    }

    /// Feste Erwartung des Klassen-Treibers: Jeder Fall ist abgedeckt, und so viele laufen echt.
    /// Ohne die Dimension „Namenszeile neuer“ waren es 6.528 Fälle und 510 echte Läufe.
    static let expectedCoverage = TMDBClassDriver.Coverage(cases: 7_344, executions: 546)

    private static let searches: [Lookup.Search] = [.noHit, .hit603, .hit604, .hit700, .throttled]

    static let cases: [Case] = {
        var result: [Case] = []
        for withID in [true, false] {
            for cache603 in Lookup.RowCache.allCases where withID || cache603 == .none {
                for nameCache in Lookup.NameCache.allCases {
                    for nameNewer in [false, true] where !nameNewer || hasNewerVariant(withID, cache603, nameCache) {
                        for rich in RichState.allCases {
                            // Ohne Zugang: nichts davon wird je gefragt.
                            result.append(Case(
                                withID: withID, cache603: cache603, nameCache: nameCache, rich: rich,
                                search: .hit700, r603: .ok, r700: .ok, r604: .ok, hasAccess: false, nameNewer: nameNewer
                            ))
                            for search in searches {
                                for r603 in Lookup.Reply.allCases {
                                    for r700 in Lookup.Reply.allCases {
                                        for r604 in Lookup.Reply.allCases {
                                            result.append(Case(
                                                withID: withID, cache603: cache603, nameCache: nameCache, rich: rich,
                                                search: search, r603: r603, r700: r700, r604: r604, hasAccess: true,
                                                nameNewer: nameNewer
                                            ))
                                        }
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

    // MARK: - Lauf einer Kombination

    struct Outcome {
        /// Der Fall, für den ausgewertet wird. Bei geteilter Ausführung setzt der Treiber-Aufrufer hier
        /// den eigenen Fall ein (`rebound(to:)`).
        private(set) var c: Case
        let log: [Lookup.Logged]
        let detail: TMDBEnrichment.Detail?
        let thrown: TMDBThrown?
        let expectedRich: TMDBRichDetail?
        let currentWork: TMDBTitleDetails?
        let callbacks: [Lookup.Rejection]
        /// Zeilenstand nach dem Lauf, typisiert und ohne absolute Zeiten (K3).
        let rowState: [TMDBRowState]
        /// Nummern mit Vollzeile im Speicher vor dem Lauf (I8). Hängt nur an der Basis, gehört deshalb nicht
        /// in die Beobachtung des Volllaufs.
        let seededFull: Set<Int>

        func rebound(to other: Case) -> Outcome {
            var copy = self
            copy.c = other
            return copy
        }

        /// Was der Volllauf zwischen Fall und Klasse vergleicht: Protokoll, Ergebnis, Fehler, gespeicherter Stand,
        /// Rückrufe, Zeilenstand — alles typisiert.
        var observation: Observation {
            Observation(
                requests: log, detail: detail, thrown: thrown, expectedRich: expectedRich, currentWork: currentWork,
                callbacks: callbacks, rowState: rowState
            )
        }
    }

    struct Observation: Equatable, CustomStringConvertible {
        let requests: [Lookup.Logged]
        let detail: TMDBEnrichment.Detail?
        let thrown: TMDBThrown?
        let expectedRich: TMDBRichDetail?
        let currentWork: TMDBTitleDetails?
        let callbacks: [Lookup.Rejection]
        let rowState: [TMDBRowState]

        var description: String {
            "\(requests) | \(detail.map { "\($0)" } ?? thrown.map { "\($0)" } ?? "-") | gespeichert \(currentWork.map { "\($0)" } ?? "-") "
                + "/ \(expectedRich.map { "\($0)" } ?? "-") | Rückrufe \(callbacks) | Zeilen \(rowState)"
        }
    }

    /// Legt Zeilen und reiche Angaben des Falls an.
    private func seed(_ c: Case, identity: EnrichmentIdentity, store: TMDBTitleStore, container: ModelContainer, source: UUID) async throws {
        let nameKey = identity.searchKey
        let old = Date(timeIntervalSinceNow: -120)
        let old700 = c.nameNewer ? old.addingTimeInterval(1) : old

        switch c.cache603 {
        case .none: break
        case .partial: try await store.store(Fixture.details(603, full: false), fetchedAt: old)
        case .full: try await store.store(Fixture.details(603, full: true), fetchedAt: old)
        }
        switch c.nameCache {
        case .none: break
        case .partial700: try await store.store(Fixture.details(700, full: false), searchKey: nameKey, fetchedAt: old700)
        case .full700: try await store.store(Fixture.details(700, full: true), searchKey: nameKey, fetchedAt: old700)
        case .partial603: try await store.store(Fixture.details(603, full: false), searchKey: nameKey, fetchedAt: old)
        }
        if c.rich != .none {
            let has603 = c.cache603 != .none || c.nameCache == .partial603
            let has700 = c.nameCache == .partial700 || c.nameCache == .full700
            // `veraltet`: Die Quelle wurde **nach** dem Speichern der reichen Angaben aktualisiert.
            let stamp = Date(timeIntervalSinceNow: c.rich == .valid ? -60 : -90)
            for (id, present) in [(603, has603), (700, has700)] where present {
                // Je Werk eigene Angaben (Laufzeit, Regie, FSK tragen die Nummer), genau wie der Stub sie liefert.
                let stored = TMDBRichDetail(
                    cast: [], director: "Regie \(id)", writers: [], runtimeMinutes: id, ageRating: "\(id)", ageRatingRegion: "DE"
                )
                try await store.storeRichDetail(stored, tmdbID: id, mediaType: .movie, sourceID: source, fetchedAt: stamp)
            }
            if c.rich == .stale {
                let context = ModelContext(container)
                context.insert(CachedSourceMeta(sourceID: source, lastRefreshedAt: Date(timeIntervalSinceNow: -30)))
                try context.save()
            }
        }
    }

    func run(_ c: Case, reads: TMDBAnswerReads, partialData: Data, fullData: Data) async throws -> Outcome {
        let (store, container) = try Fixture.makeStore()
        let identity = try Fixture.identity("The Matrix", .movie, id: c.withID ? 603 : nil)
        let source = UUID()
        try await seed(c, identity: identity, store: store, container: container, source: source)
        let before = try TMDBRowSnapshot.all(in: container)

        let stub = Lookup.Stub(
            replies: [603: c.r603, 700: c.r700, 604: c.r604], search: c.search,
            partialData: partialData, fullData: fullData, reads: reads
        )
        let access = TMDBAccess(
            key: ResolvedTMDBKey(apiKey: tmdbTestKey, fingerprint: "fp"), transport: stub.transport,
            reportRejection: nil, gate: .test(defaultThrottlePause: .milliseconds(1)), language: .german
        )
        let available: TMDBAccess? = c.hasAccess ? access : nil

        var detail: TMDBEnrichment.Detail?
        var thrown: TMDBThrown?
        do {
            detail = try await TMDBEnrichment.detail(
                for: identity, sourceID: source, store: store, language: .german, makeAccess: { available },
                onRejectedProviderKey: { key in stub.noteRejected(key) }
            )
        } catch {
            thrown = TMDBThrown(error)
        }
        let id = detail?.match.details.tmdbID
        var currentWork: TMDBTitleDetails?
        var storedRich: TMDBRichDetail?
        if let id {
            currentWork = try? await store.cachedWork(tmdbID: id, mediaType: .movie, contentLanguage: .german)
            storedRich = try? await store.cachedRichDetail(tmdbID: id, mediaType: .movie, sourceID: source)
        }
        return Outcome(
            c: c, log: stub.log, detail: detail, thrown: thrown, expectedRich: storedRich, currentWork: currentWork,
            callbacks: stub.callbackEvents,
            rowState: TMDBRowState.states(after: try TMDBRowSnapshot.all(in: container), before: before),
            seededFull: Set(before.filter(\.columns.hasFullDetails).map(\.columns.tmdbID))
        )
    }

    // MARK: - Invarianten

    private func signature(_ details: TMDBTitleDetails) -> Signature {
        Signature(
            posterURL: details.posterURL, backdropURL: details.backdropURL, genre: details.genre,
            plotDeu: details.plotDeu, plotEng: details.plotEng, matchedTitle: details.matchedTitle,
            year: details.year, hasFullDetails: details.hasFullDetails
        )
    }

    private func violations(of o: Outcome) -> [(String, String)] {
        var found: [(String, String)] = []
        if let thrown = o.thrown { found.append(("Fehler", "geworfen: \(thrown)")) }
        if o.log.contains(where: { $0.status == 599 }) { found.append(("Stub", "unbekannter Pfad")) }
        found += matchViolations(o)
        found += budgetViolations(o)
        found += expectationViolations(o)
        return found
    }

    /// I1 bis I3: welcher Treffer, welche reichen Angaben, welche Vollständigkeit.
    private func matchViolations(_ o: Outcome) -> [(String, String)] {
        guard let detail = o.detail else { return [] }
        var found: [(String, String)] = []
        let dead = Set(o.log.filter { $0.status == 404 && !$0.path.hasPrefix("/3/search") }
            .compactMap { Int($0.path.split(separator: "/").last ?? "") })
        let id = detail.match.details.tmdbID
        if dead.contains(id) { found.append(("I1", "Treffer \(id) lieferte 404")) }
        if detail.match.details.mediaType != .movie { found.append(("I2", "falsche Medienart")) }
        if let rich = detail.rich, rich != o.expectedRich {
            found.append(("I2", "reiche Angaben gehören nicht zu \(id)"))
        }
        if let rich = detail.rich, rich.runtimeMinutes != id || rich.director != "Regie \(id)" || rich.ageRating != "\(id)" {
            found.append(("I2", "reiche Angaben eines anderen Werks: Laufzeit \(rich.runtimeMinutes ?? 0) bei Treffer \(id)"))
        }
        if detail.isComplete, detail.match.details.posterURL?.hasSuffix("\(id).jpg") == false,
           detail.match.details.posterURL?.hasSuffix("p.jpg") == false {
            found.append(("I3", "Plakat gehört nicht zu \(id): \(detail.match.details.posterURL ?? "-")"))
        }
        guard detail.isComplete else { return found }
        if !detail.match.details.hasFullDetails || detail.rich == nil {
            found.append(("I3", "vollständig ohne Vollzeile oder reiche Angaben"))
        }
        if let current = o.currentWork {
            if signature(current) != signature(detail.match.details) {
                found.append(("I3", "Werkzeile weicht vom Speicherstand ab: \(signature(detail.match.details)) ≠ \(signature(current))"))
            }
        } else {
            found.append(("I3", "vollständig, aber keine gültige Zeile im Speicher"))
        }
        return found
    }

    // MARK: - Tests

    @Test func theAlphabetHasTheExpectedSize() {
        // Basis: [mit Kennung: 3 Zeilenzustände; ohne: 1] × 4 Namenszeilen × 3 reiche Zustände = 48, dazu
        // „Namenszeile neuer“ für Kennung + Vollzeile 603 + Namenszeile 700 (2) × 3 reiche Zustände = 6;
        // je Basis: 1 Fall ohne Zugang + 5 Suchen × 3 × 3 × 3 Antworten mit Zugang.
        #expect(Self.cases.count == ((3 + 1) * 4 * 3 + 2 * 3) * (1 + 5 * 27))
        #expect(Self.cases.count == 7_344)
    }

    /// Früher in 4 × 3 Teile geschnitten (Namenszeile × reicher Zustand), damit die 6.528 echten Läufe den
    /// 480-s-Deckel des Wächters nicht reißen. Mit dem Klassen-Treiber laufen nur noch die Klassen echt;
    /// Namenszeile und reicher Zustand gehören zur Basis (K2), die Teilung entfällt.
    @Test func everyCombinationHoldsTheInvariants() async throws {
        let partialData = try tmdbFixture("tmdb2-movie-partial")
        let fullData = try tmdbFixture("tmdb2-movie-full")
        var byInvariant: [String: [String]] = [:]
        var inNewerPart: [String: Int] = [:]

        let coverage = try await TMDBClassDriver.run(
            Self.cases, basis: \.basis, answers: \.answers,
            execute: { c, reads in try await run(c, reads: reads, partialData: partialData, fullData: fullData) },
            evaluate: { c, shared in
                let outcome = shared.rebound(to: c)
                for (invariant, text) in violations(of: outcome) {
                    if c.nameNewer { inNewerPart[invariant, default: 0] += 1 }
                    byInvariant[invariant, default: []].append(
                        "[\(c)] \(text) | \(outcome.log.map { "\($0.path)[\($0.withAppend ? "full" : "kurz")]→\($0.status)" })"
                            + " | \(outcome.detail.map { "match=\($0.match.details.tmdbID) complete=\($0.isComplete)" } ?? "nil")"
                    )
                }
            }
        )
        #expect(coverage == Self.expectedCoverage, "Klassen-Treiber: \(coverage)")

        let total = byInvariant.values.reduce(0) { $0 + $1.count }
        var report = "\(Self.cases.count) Kombinationen, \(total) Verletzungen"
        for invariant in byInvariant.keys.sorted() {
            let list = byInvariant[invariant] ?? []
            report += "\n\n\(invariant): \(list.count) Fälle, davon \(inNewerPart[invariant] ?? 0) mit Namenszeile neuer (erste 25)\n"
                + list.prefix(25).joined(separator: "\n")
        }
        #expect(total == 0, Comment(rawValue: report))
    }
}

// MARK: - Anfragebudget

extension TMDBEnrichmentCombinatorialTests {
    /// I4, I5 und I8: Anfragebudget, Verhalten ohne Zugang, höchstens ein Ergänzungsabruf.
    private func budgetViolations(_ o: Outcome) -> [(String, String)] {
        var found: [(String, String)] = []
        if o.log.count > 4 { found.append(("I4", "\(o.log.count) Anfragen")) }
        found += supplementViolations(o)
        found += supplementAfterRejectionViolations(o)
        if o.c.isFullyCached, !o.log.isEmpty { found.append(("I4", "\(o.log.count) Anfragen trotz vollständigem Speicher")) }
        guard !o.c.hasAccess else { return found }
        if !o.log.isEmpty { found.append(("I5", "Anfragen ohne Zugang")) }
        if o.c.hasReachableStoredRow, o.detail == nil { found.append(("I5", "gespeicherte Daten verschwunden")) }
        if o.c.isFullyCached, o.detail?.isComplete != true { found.append(("I5", "gültiger Speicher nicht vollständig")) }
        return found
    }

    /// I8: höchstens ein Ergänzungsabruf — höchstens ein Detailabruf auf eine Nummer mit Vollzeile vor dem Lauf, der
    /// nicht der Abruf eines Suchtreffers ist (der folgt unmittelbar auf seine Suche).
    private func supplementViolations(_ o: Outcome) -> [(String, String)] {
        let supplements = o.log.indices.filter { index in
            let entry = o.log[index]
            return !entry.path.hasPrefix("/3/search")
                && (index == 0 || !o.log[index - 1].path.hasPrefix("/3/search"))
                && Int(entry.path.split(separator: "/").last ?? "").map(o.seededFull.contains) == true
        }.map { o.log[$0] }
        return supplements.count > 1 ? [("I8", "\(supplements.count) Ergänzungsabrufe: \(supplements)")] : []
    }

    /// I9: Nach einer Kennungs-404, die nicht selbst der Ergänzungsabruf war (Vollzeile 603 ohne gültige Angaben), wird
    /// die Namens-Vollzeile 700 ohne gültige reiche Angaben ergänzt — als unmittelbar nächste Anfrage.
    private func supplementAfterRejectionViolations(_ o: Outcome) -> [(String, String)] {
        guard o.c.hasAccess, o.c.withID, o.c.cache603 != .full, o.c.nameCache == .full700, o.c.rich != .valid,
              let rejected = o.log.firstIndex(where: { $0.path == "/3/movie/603" && $0.status == 404 }) else { return [] }
        let next = rejected + 1 < o.log.count ? o.log[rejected + 1] : nil
        guard next?.path != "/3/movie/700" || next?.withAppend != true else { return [] }
        return [("I9", "nach der Kennungs-404 kein Ergänzungsabruf der Namenszeile 700: \(o.log)")]
    }
}

// MARK: - Erwartungen auf den Hauptpfaden

extension TMDBEnrichmentCombinatorialTests {
    /// Der erwartete Ausgang auf den Hauptpfaden; `nil`, wo die Fälle sich überlagern und kein Einzelwert feststeht.
    private enum Expected: Equatable { case match(Int), nothing }

    private func expectation(for c: Case) -> Expected? {
        if c.isFullyCached { return .match(c.withID ? 603 : 700) }
        if !c.hasAccess {
            if c.withID { return c.cache603 == .none ? nil : .match(603) }
            switch c.nameCache {
            case .none: return nil
            case .partial700, .full700: return .match(700)
            case .partial603: return .match(603)
            }
        }
        // Mit Zugang: gültige Kennung → dieses Werk, egal was sonst gespeichert ist.
        if c.withID, c.r603 == .ok { return .match(603) }
        // Kennung 404 ohne Namenszeile: Die Suche entscheidet (ein totes 603 wird aus den Treffern gefiltert).
        if c.withID, c.r603 == .notFound, c.nameCache == .none { return searched(c) }
        if c.withID, c.r603 == .throttled, c.cache603 == .none, c.nameCache == .none { return .nothing }
        // Kalt ohne Kennung und ohne Zeilen: die Suche entscheidet.
        if !c.withID, c.nameCache == .none { return searched(c) }
        return nil
    }

    private func searched(_ c: Case) -> Expected {
        let hit: (id: Int, reply: Lookup.Reply)?
        switch c.search {
        case .noHit, .throttled: hit = nil
        case .hit603: hit = (603, c.r603)
        case .hit604: hit = (604, c.r604)
        case .hit700: hit = (700, c.r700)
        }
        // Nach einer 404 auf 603 ist 603 tot und wird nicht gewählt; ein Treffer braucht seinen Detailabruf (ok).
        guard let hit, hit.reply == .ok, !(c.withID && c.r603 == .notFound && hit.id == 603) else { return .nothing }
        return .match(hit.id)
    }

    /// I6 und I7: erwarteter Treffer, Rückweisungsmeldung und Anfragereihenfolge.
    private func expectationViolations(_ o: Outcome) -> [(String, String)] {
        var found: [(String, String)] = []
        let got = o.detail.map { Expected.match($0.match.details.tmdbID) } ?? .nothing
        if let want = expectation(for: o.c), want != got { found.append(("I6", "erwartet \(want), geliefert \(got)")) }

        let provider404 = o.c.withID && o.log.contains { $0.path == "/3/movie/603" && $0.status == 404 }
        let rejected = o.callbacks
        if provider404 != !rejected.isEmpty || rejected.count > 1 {
            found.append(("I7", "Rückweisungsmeldung \(rejected) bei Kennungs-404=\(provider404)"))
        }
        if rejected.contains(where: { $0.searchesBefore != 0 }) { found.append(("I7", "Meldung erst nach einer Suche")) }
        // Reihenfolge der Rückweisung (kalt): Kennung (404), dann Suche, dann Detail des Treffers.
        if o.c.hasAccess, o.c.withID, o.c.r603 == .notFound, o.c.cache603 == .none, o.c.nameCache == .none {
            let order = o.log.map(\.path)
            if order.first != "/3/movie/603" { found.append(("I7", "erste Anfrage nicht die Kennung: \(order)")) }
            if order.count > 1, order[1] != "/3/search/movie" { found.append(("I7", "zweite Anfrage keine Suche: \(order)")) }
            if order.count > 2, order[2].hasPrefix("/3/search") || order[2] == "/3/movie/603" {
                found.append(("I7", "dritte Anfrage kein Detail des Treffers: \(order)"))
            }
        }
        // Keine Nummer wird per Detailpfad zweimal angefragt.
        let details = o.log.map(\.path).filter { !$0.hasPrefix("/3/search") }
        if Set(details).count != details.count { found.append(("I4", "Detailpfad mehrfach: \(details)")) }
        return found
    }
}

extension TMDBEnrichmentCombinatorialTests {
    /// „Namenszeile neuer“ wirkt nur, wenn die Vollzeile 603 über die Kennung aus dem Speicher kommt: Dann hängt der
    /// Lookup den Namen an sie (`attachNameIfReadByID`), und nach ihrer 404 entscheidet der Stempel, ob der Name auf die
    /// tote 603 oder auf die Zeile 700 zeigt. Erst so wird ein zweiter Ergänzungsabruf (I8) erreichbar.
    fileprivate static func hasNewerVariant(_ withID: Bool, _ cache603: Lookup.RowCache, _ nameCache: Lookup.NameCache) -> Bool {
        withID && cache603 == .full && (nameCache == .partial700 || nameCache == .full700)
    }
}

extension TMDBEnrichmentCombinatorialTests {
    /// Typisiert statt als Text: Zwei Basen sind genau dann gleich, wenn alle Felder gleich sind.
    struct Basis: Hashable {
        let withID: Bool
        let cache603: Lookup.RowCache
        let nameCache: Lookup.NameCache
        let nameNewer: Bool
        let rich: RichState
        let hasAccess: Bool
    }
}

extension TMDBEnrichmentCombinatorialTests {
    /// Die Felder, die die Seite zeigt — für den Vergleich „dieselbe Zeile", typisiert statt als Text.
    fileprivate struct Signature: Equatable {
        let posterURL: String?
        let backdropURL: String?
        let genre: String?
        let plotDeu: String?
        let plotEng: String?
        let matchedTitle: String?
        let year: Int?
        let hasFullDetails: Bool
    }
}
