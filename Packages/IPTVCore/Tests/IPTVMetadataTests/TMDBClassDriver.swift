import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Schreibt mit, **welche Antwortfelder** eines Falls der Stub tatsächlich gelesen hat — und mit
/// welchem Wert (Plan „Paket-Tests kürzen“, K1). Ein Feld ist ein Name wie `search` oder `r603`,
/// der Wert der Rohwert des Falls (`hit604`, `notFound`). Abgeleitet wird bewusst nichts aus dem
/// Anfrageprotokoll: Pfad und Status trennen etwa `search = hit603` und `hit604` nicht, obwohl
/// das Ergebnis verschieden ist.
final class TMDBAnswerReads: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    func note(_ field: String, _ value: String) {
        lock.withLock { values[field] = value }
    }

    var read: [String: String] { lock.withLock { values } }
}

/// Klassen-Treiber der kombinatorischen TMDB-Tests (Plan „Paket-Tests kürzen“, Variante A).
///
/// Ein Fall besteht aus seiner **Basis** (alle Dimensionen außer den Antworten des Stubs — Cache-
/// Zeilen, Volldetails, Kennung, Zugang; K2) und seinen **Antworten** (Suche, je Nummer ok/404/
/// gedrosselt). Je Basis läuft ein Fall echt; der Stub notiert dabei die gelesenen Antwortfelder.
/// Jeder weitere Fall derselben Basis, der in genau diesen Feldern übereinstimmt, teilt die
/// Ausführung. Die Invarianten wertet der Aufrufer trotzdem für **jeden** Fall mit dessen eigenem
/// `Case` aus (`evaluate`).
///
/// **Warum die geteilte Ausführung eindeutig und richtig ist:** Der Durchlauf ist bei gleicher Basis
/// deterministisch; seine einzige Eingabe von außen sind die Antworten, die der Stub liefert. Liest
/// Fall `a` die Felder `R` mit den Werten `a|R`, und stimmt Fall `b` dort überein (`b|R == a|R`), dann
/// stellt `b` dieselbe erste Anfrage, bekommt dieselbe Antwort, und per Induktion über die Anfragen
/// dieselbe Folge — er liest also genau `R` mit denselben Werten und endet gleich (Ergebnis,
/// Rückrufe, Zeilenstand). Felder außerhalb von `R` wurden nie gelesen und können nichts ändern.
/// Passten zwei gespeicherte Klassen auf denselben Fall, wären nach demselben Argument ihre beiden
/// Ausführungen gleich; die zweite hätte dann schon auf die erste gepasst und wäre nie echt gelaufen.
/// Also passt höchstens eine Klasse, und die Zahl echter Läufe hängt nicht von der Reihenfolge ab.
///
/// Voraussetzung ist der Determinismus; die Volllauf-Suiten (`TMDBLookupExhaustiveTests`,
/// `TMDBEnrichmentExhaustiveTests`) führen deshalb jeden Fall echt aus und vergleichen ihn mit seiner Klasse. Absolute Zeiten (Schreibstempel, Seeds aus `Date()`) gehören
/// nicht zur Beobachtung (K3).
enum TMDBClassDriver {
    /// Abgedeckte Fälle und echte Ausführungen — als feste Erwartung im Test festgehalten.
    struct Coverage: Equatable, Sendable, CustomStringConvertible {
        var cases = 0
        var executions = 0

        var description: String { "\(cases) Fälle, \(executions) echte Läufe" }
    }

    private struct Known<Outcome> {
        let read: [String: String]
        let outcome: Outcome
    }

    /// Führt je Klasse einen Fall echt aus und reicht jedem Fall das Ergebnis seiner Klasse.
    static func run<Case, Basis: Hashable, Outcome>(
        _ cases: [Case],
        basis: (Case) -> Basis,
        answers: (Case) -> [String: String],
        execute: (Case, TMDBAnswerReads) async throws -> Outcome,
        evaluate: (Case, Outcome) -> Void
    ) async throws -> Coverage {
        var classes: [Basis: [Known<Outcome>]] = [:]
        var coverage = Coverage()
        for c in cases {
            let key = basis(c)
            let values = answers(c)
            let outcome: Outcome
            if let known = classes[key]?.first(where: { matches($0.read, values) }) {
                outcome = known.outcome
            } else {
                let reads = TMDBAnswerReads()
                outcome = try await execute(c, reads)
                checkDeclared(reads.read, values)
                classes[key, default: []].append(Known(read: reads.read, outcome: outcome))
                coverage.executions += 1
            }
            coverage.cases += 1
            evaluate(c, outcome)
        }
        return coverage
    }

    /// Volllauf: führt **jeden** Fall echt aus und vergleicht ihn mit dem echten Lauf seiner Klasse
    /// (gelesene Felder und Beobachtung). Liefert dieselbe Abdeckung wie `run` und die Abweichungen.
    static func verifyEveryCase<Case, Basis: Hashable, Observation: Equatable>(
        _ cases: [Case],
        basis: (Case) -> Basis,
        answers: (Case) -> [String: String],
        describe: (Case) -> String,
        execute: (Case, TMDBAnswerReads) async throws -> Observation
    ) async throws -> (coverage: Coverage, mismatches: [String]) {
        var classes: [Basis: [(representative: String, known: Known<Observation>)]] = [:]
        var coverage = Coverage()
        var mismatches: [String] = []
        for c in cases {
            let key = basis(c)
            let values = answers(c)
            let reads = TMDBAnswerReads()
            let observed = try await execute(c, reads)
            checkDeclared(reads.read, values)
            coverage.cases += 1
            if let entry = classes[key]?.first(where: { matches($0.known.read, values) }) {
                if entry.known.read != reads.read {
                    mismatches.append("[\(describe(c))] liest \(reads.read), Klasse [\(entry.representative)] las \(entry.known.read)")
                } else if entry.known.outcome != observed {
                    mismatches.append("[\(describe(c))] weicht von Klasse [\(entry.representative)] ab:\n  \(observed)\n  \(entry.known.outcome)")
                }
            } else {
                classes[key, default: []].append((describe(c), Known(read: reads.read, outcome: observed)))
                coverage.executions += 1
            }
        }
        return (coverage, mismatches)
    }

    /// Ein gelesenes Feld, das der Fall nicht als Antwort führt oder mit anderem Wert führt, wäre ein Loch
    /// im Klassenschlüssel: Der Schlüssel muss genau die Werte des Falls tragen.
    private static func checkDeclared(_ read: [String: String], _ values: [String: String]) {
        for (field, value) in read {
            guard let declared = values[field] else {
                Issue.record("Stub las das Feld „\(field)“, das nicht zu den Antworten des Falls gehört")
                continue
            }
            if declared != value {
                Issue.record("Stub las „\(field)“ als „\(value)“, der Fall führt „\(declared)“")
            }
        }
    }

    private static func matches(_ read: [String: String], _ values: [String: String]) -> Bool {
        read.allSatisfy { values[$0.key] == $0.value }
    }
}

/// Ausgang eines Laufs mit Fehler, typisiert verglichen: TMDB-Fehler als Wert, Abbruch als Fall.
/// Nur ein fremder Fehler bleibt Text (Typname und Beschreibung) — er ist ohnehin eine Verletzung.
enum TMDBThrown: Equatable, CustomStringConvertible {
    case tmdb(TMDBError)
    case cancellation
    case foreign(type: String, description: String)

    init(_ error: any Error) {
        if let tmdb = error as? TMDBError {
            self = .tmdb(tmdb)
        } else if error is CancellationError {
            self = .cancellation
        } else {
            self = .foreign(type: String(reflecting: type(of: error)), description: "\(error)")
        }
    }

    var isForeign: Bool {
        if case .foreign = self { return true }
        return false
    }

    var description: String {
        switch self {
        case .tmdb(let error): "\(error)"
        case .cancellation: "CancellationError"
        case .foreign(let type, let description): "\(type): \(description)"
        }
    }
}

/// Eine Zeile `CachedTMDBTitle` für den Volllauf-Abgleich: **alle** Spalten als eigene,
/// typisierte Felder — Optionale bleiben Optionale, Rohdaten bleiben `Data`. Verglichen wird nie über
/// zusammengefügten Text: Ein fehlender Plot und der Text „-“ oder die Plotpaare („a|b“, „c“) und („a“, „b|c“)
/// sind hier verschieden. Die absoluten Zeiten (Zeilen- und Rich-Stempel) stehen außerhalb von `columns` und
/// gehen nur relativ zum Stand vor dem Lauf in den Vergleich ein (K3, `TMDBRowState`). Kommt eine Spalte hinzu,
/// gehört sie in `Columns`.
struct TMDBRowSnapshot {
    /// Die reichen Angaben ohne ihren Stempel: fehlend, lesbar (Fassung und typisierte Angaben) oder unlesbar
    /// mit den Originaldaten.
    enum Rich: Equatable {
        case none
        case decoded(version: Int, detail: TMDBRichDetail)
        case unreadable(Data)
    }

    struct Columns: Equatable {
        let tmdbID: Int
        let mediaTypeRawValue: String
        let imdbID: String?
        let searchKey: String?
        let alternateSearchKey: String?
        let posterURL: String?
        let backdropURL: String?
        let plotDeu: String?
        let plotEng: String?
        let genre: String?
        let year: Int?
        let rating: String?
        let voteCount: Int?
        let matchedTitle: String?
        let matchedOriginalTitle: String?
        let hasFullDetails: Bool
        let artworkVersion: Int
        let artworkLanguage: String
        let rich: Rich
    }

    let columns: Columns
    /// Absolute Zeiten — nie direkt verglichen.
    let fetchedAt: Date
    let richFetchedAt: Date?

    init(_ row: CachedTMDBTitle) {
        var rich = Rich.none
        var richStamp: Date?
        if let data = row.richPayload {
            if let payload = try? JSONDecoder().decode(TMDBTitleStore.RichPayload.self, from: data) {
                rich = .decoded(version: payload.version, detail: payload.detail)
                richStamp = payload.fetchedAt
            } else {
                rich = .unreadable(data)
            }
        }
        columns = Columns(
            tmdbID: row.tmdbID, mediaTypeRawValue: row.mediaTypeRawValue, imdbID: row.imdbID,
            searchKey: row.searchKey, alternateSearchKey: row.alternateSearchKey, posterURL: row.posterURL,
            backdropURL: row.backdropURL, plotDeu: row.plotDeu, plotEng: row.plotEng, genre: row.genre,
            year: row.year, rating: row.rating, voteCount: row.voteCount, matchedTitle: row.matchedTitle,
            matchedOriginalTitle: row.matchedOriginalTitle, hasFullDetails: row.hasFullDetails,
            artworkVersion: row.artworkVersion, artworkLanguage: row.artworkLanguage, rich: rich
        )
        fetchedAt = row.fetchedAt
        richFetchedAt = richStamp
    }

    /// Alle Zeilen eines Speichers, nach Nummer und Medienart geordnet.
    static func all(in container: ModelContainer) throws -> [TMDBRowSnapshot] {
        try ModelContext(container).fetch(FetchDescriptor<CachedTMDBTitle>()).map(TMDBRowSnapshot.init)
            .sorted { ($0.columns.tmdbID, $0.columns.mediaTypeRawValue) < ($1.columns.tmdbID, $1.columns.mediaTypeRawValue) }
    }
}

/// Zeilenstand nach einem Lauf, wie der Volllauf ihn vergleicht: alle Spalten typisiert, die beiden Stempel nur
/// relativ zum Stand vor dem Lauf (K3).
struct TMDBRowState: Equatable {
    enum Stamp: Equatable { case unchanged, new }

    let columns: TMDBRowSnapshot.Columns
    let row: Stamp
    /// `nil` ohne lesbare reiche Angaben.
    let rich: Stamp?

    init(_ snapshot: TMDBRowSnapshot, before: TMDBRowSnapshot?) {
        columns = snapshot.columns
        row = snapshot.fetchedAt == before?.fetchedAt ? .unchanged : .new
        rich = snapshot.richFetchedAt.map { $0 == before?.richFetchedAt ? .unchanged : .new }
    }

    /// Zeilen nach dem Lauf gegen den Stand davor (Zuordnung über Nummer und Medienart).
    static func states(after: [TMDBRowSnapshot], before: [TMDBRowSnapshot]) -> [TMDBRowState] {
        struct Key: Hashable {
            let tmdbID: Int
            let mediaType: String
        }
        let earlier = Dictionary(
            before.map { (Key(tmdbID: $0.columns.tmdbID, mediaType: $0.columns.mediaTypeRawValue), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return after.map { TMDBRowState($0, before: earlier[Key(tmdbID: $0.columns.tmdbID, mediaType: $0.columns.mediaTypeRawValue)]) }
    }
}
