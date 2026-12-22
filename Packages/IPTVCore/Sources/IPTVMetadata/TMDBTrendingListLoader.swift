import Foundation
import IPTVModels

/// Eine Seite der Wochenliste (`GET /3/trending/movie|tv/week`) — Treffer in TMDB-Reihenfolge, die
/// zugleich die Rangfolge ist, plus die Seitenzahl der Antwort.
struct TMDBTrendingPage: Sendable, Equatable {
    let hits: [TMDBSearchHit]
    let totalPages: Int
}

struct TMDBTrendingPageDTO: Decodable {
    let results: [TMDBTitleDTO]
    let totalPages: Int?

    enum CodingKeys: String, CodingKey {
        case results
        case totalPages = "total_pages"
    }
}

/// Holt die Wochenlisten „Filme" und „Serien" von TMDB (B-902 PR 6, Plan 4 und 10.3). Kennt weder
/// Datei noch Katalog — das ist Sache von `TrendingListFileStore` und `TrendingCatalogResolver`.
///
/// **Quelle:** `GET /3/trending/movie/week` und `/3/trending/tv/week` über `TMDBAccess` (gemeinsamer
/// Deckel, 401-Meldung, 429-Pause) in der Inhaltssprache des Zugangs. Je Art werden die ersten
/// `maxPagesPerKind` Seiten à 20 Treffer gelesen — **höchstens zehn Anfragen je Lauf**, mindestens
/// zwei. Die Liste ist sprachabhängig (lokaler Titel); die Sprache steht in der Datei.
///
/// **Alles oder nichts:** Scheitert eine Anfrage (Netz, 401, 429, kaputte Antwort) oder bleibt eine
/// Art ohne brauchbaren Eintrag, gibt `fetch` `nil` zurück. Der Aufrufer behält dann die zuletzt
/// gespeicherte Datei; es wird nie eine halbe oder leere Liste geschrieben.
///
/// **Abrufbudget, gerätelokal** (`TrendingAttemptStamp`): Ein Neustart oder ein neuer Lader setzt es
/// nicht zurück. Der Stempel wird **vor der ersten Anfrage** geschrieben, damit auch ein Lauf, der
/// mittendrin scheitert oder abbricht, verbucht ist.
/// - **Erfolg:** höchstens ein Lauf je Kalendertag (≤ 10 Anfragen).
/// - **Fehlschlag:** frühestens nach `retryPause` (6 Stunden) wieder.
/// - **Erfolg heute, aber keine anzeigbare Liste** (B-828, auch nach einem Sprachwechsel): ein
///   Wiederherstellungslauf sofort, **höchstens einer je Kalendertag**. Gelingt er, sperrt er wie ein
///   Tageserfolg bis zum nächsten Tag; scheitert er, gibt es an diesem Tag keinen weiteren Lauf.
/// - **Tageskonto (Plan 10.3):** Je Kalendertag (Grenzen des Kalenders, auch bei 23/25-Stunden-Tagen)
///   zählt der Stempel Läufe, Erfolge und Wiederherstellungen — **unabhängig vom Zeitanker der Fehlerpause**.
///   Höchstens **zwei erfolgreiche** (Tageslauf plus Wiederherstellung) und **fünf begonnene Läufe** (≤ 50
///   Anfragen); beides wird **vor der ersten Anfrage** geprüft. Eine zurückgestellte Uhr öffnet kein frisches
///   Konto: Ein Konto von einem späteren Tag gilt weiter.
/// - **401:** wie jeder Fehlschlag. Die Ablehnung geht über `TMDBAccess` an den Abholweg.
/// - **Uhr vor dem Stempel:** kein Lauf; der Stempel wird auf `now` neu verankert (Fehlschlag, volle
///   Pause) — eine Uhr-Korrektur kostet höchstens eine weitere Pause, nie einen zusätzlichen Lauf.
/// - **Ohne Zugang** (`makeAccess() == nil`) passiert nichts und nichts wird verbucht.
public actor TMDBTrendingListLoader {
    /// Höchstens so viele Einträge je Art bleiben in der Datei (Katalog-Abgleich prüft jeden Eintrag
    /// gegen jede Zeile; 100 bleiben bei 50.000 Zeilen billig).
    public static let entriesPerKind = 100

    /// Höchstens so viele Seiten je Art: 5 × 20 = 100 Einträge, 2 Arten = 10 Anfragen.
    public static let maxPagesPerKind = 5

    /// **Neuer Schlüsselname** (Plan 6.2, 10.3): keiner aus `LegacyTMDBKeychain.legacyDefaultsKeys`
    /// (die löscht jeder Start) und nicht `tvdbPopularListAttempt` (der frühere Merker des TheTVDB-Ladens, heute in `LegacyTVDBCleanup`).
    /// Gerätelokal und beim quellenbezogenen Zurücksetzen erhalten
    /// (`SourceScopedDefaultsReset.preservedKeys`); der volle Reset löscht ihn mit der Datei.
    public static let attemptStampKey = "tmdbTrendingListAttempt"

    /// Wartezeit nach einem Fehlschlag.
    public static let retryPause: TimeInterval = 6 * 60 * 60

    private let makeAccess: @Sendable () -> TMDBAccess?
    private let retryPause: TimeInterval
    private let calendar: Calendar
    private let defaults: UserDefaults

    private var inFlight: Task<TrendingWeekSnapshot?, Never>?
    /// Lauf-Generation (B-827): `cancelInFlight()` zählt sie hoch. Ein Lauf, dessen Generation nicht
    /// mehr gilt, startet keine Anfrage mehr und schreibt keinen Stempel.
    private var generation = 0

    public init(
        makeAccess: @escaping @Sendable () -> TMDBAccess?,
        retryPause: TimeInterval = TMDBTrendingListLoader.retryPause,
        calendar: Calendar = .current
    ) {
        self.init(makeAccess: makeAccess, retryPause: retryPause, calendar: calendar, defaults: .standard)
    }

    /// `sending`: ein eigener Speicher (Test) geht ganz an den Lader über.
    public init(
        makeAccess: @escaping @Sendable () -> TMDBAccess?,
        retryPause: TimeInterval = TMDBTrendingListLoader.retryPause,
        calendar: Calendar = .current,
        defaults: sending UserDefaults
    ) {
        self.makeAccess = makeAccess
        self.retryPause = retryPause
        self.calendar = calendar
        self.defaults = defaults
    }

    /// Lädt beide Listen — `nil` bei fehlendem Zugang, verbrauchtem Budget oder gescheitertem Abruf.
    /// Nie ein Fehler nach außen. Zwei überlappende Aufrufe teilen sich denselben Abruf.
    /// `hasDisplayableList`: Liegt beim Aufrufer eine anzeigbare Liste vor? Ohne sie gilt ein
    /// „heute erfolgreich" nicht als Grund, bis morgen zu warten (B-828).
    public func fetch(now: Date = Date(), hasDisplayableList: Bool = true) async -> TrendingWeekSnapshot? {
        if let inFlight { return await inFlight.value }
        let runGeneration = generation
        let task = Task { await self.performFetch(
            now: now, hasDisplayableList: hasDisplayableList, generation: runGeneration
        ) }
        inFlight = task
        let result = await task.value
        // Nur der eigene Lauf gibt den Platz frei: Nach `cancelInFlight()` gehört er einem neueren.
        if generation == runGeneration { inFlight = nil }
        return result
    }

    /// Bricht den laufenden Abruf ab (App-Reset, B-827) und gibt den Platz frei. Der Fehlversuch-Stempel
    /// vor der ersten Anfrage bleibt bestehen.
    public func cancelInFlight() {
        generation &+= 1
        inFlight?.cancel()
        inFlight = nil
    }

    private func ensureCurrent(_ runGeneration: Int) throws {
        try Task.checkCancellation()
        guard runGeneration == generation else { throw CancellationError() }
    }

    private func performFetch(now: Date, hasDisplayableList: Bool, generation runGeneration: Int) async -> TrendingWeekSnapshot? {
        // Ein schon vor seinem ersten Schritt abgebrochener Lauf darf weder Zugang holen noch den
        // Stempel anfassen. Bis zum Vorab-Stempel gibt es keinen Suspendierungspunkt.
        guard (try? ensureCurrent(runGeneration)) != nil else { return nil }
        guard let access = makeAccess() else { return nil }
        let previous = TrendingAttemptStamp.read(from: defaults, key: Self.attemptStampKey)
        var recovery = false
        switch TrendingAttemptStamp.decision(
            after: previous, now: now, retryPause: retryPause, calendar: calendar,
            hasDisplayableList: hasDisplayableList
        ) {
        case .skip:
            return nil
        case .skipAndReanchor:
            previous?.reanchored(at: now, calendar: calendar).write(to: defaults, key: Self.attemptStampKey)
            return nil
        case .run:
            break
        case .runRecovery:
            recovery = true
        }
        // Vor der ersten Anfrage verbuchen (Lauf im Tageskonto, Zeitanker als Fehlschlag): Ein Absturz oder
        // Abbruch mitten im Lauf zählt als Fehlschlag.
        var stamp = TrendingAttemptStamp.booking(after: previous, now: now, recovery: recovery, calendar: calendar)
        stamp.write(to: defaults, key: Self.attemptStampKey)

        do {
            // Nacheinander, nicht gleichzeitig: Der gemeinsame Deckel hält ohnehin den Takt.
            let movies = try await entries(for: .movie, access: access, generation: runGeneration)
            let series = try await entries(for: .tv, access: access, generation: runGeneration)
            guard !movies.isEmpty, !series.isEmpty else { return nil }
            try ensureCurrent(runGeneration)
            // Ein gelungener Wiederherstellungslauf ist ein Erfolg (sperrt bis morgen); Erfolge und
            // Wiederherstellung stehen im Tageskonto, unabhängig vom Zeitanker.
            stamp.markSucceeded()
            stamp.write(to: defaults, key: Self.attemptStampKey)
            // Ganze Sekunden: Die Datei kodiert `fetchedAt` als ISO 8601 ohne Bruchteile. Mit
            // Bruchteil wäre die Liste im Speicher nie gleich der gelesenen.
            return TrendingWeekSnapshot(
                fetchedAt: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)),
                contentLanguage: access.language.rawValue,
                movies: movies, series: series
            )
        } catch {
            // Auch ein 401 oder 429: Der Stempel steht schon als Fehlschlag.
            return nil
        }
    }

    /// Liest die Seiten einer Art (höchstens `maxPagesPerKind`) und baut die Einträge. **Die Seitenzahl gilt
    /// aus der ersten Antwort** und wird von keiner späteren gesenkt; jede angeforderte, zuvor als
    /// verfügbar angekündigte Seite muss Treffer enthalten, sonst ist der Lauf unvollständig.
    private func entries(
        for mediaType: TitleMediaType, access: TMDBAccess, generation runGeneration: Int
    ) async throws -> [TrendingEntry] {
        var hits: [TMDBSearchHit] = []
        var announcedPages = Self.maxPagesPerKind
        for page in 1...Self.maxPagesPerKind {
            try ensureCurrent(runGeneration)
            let result = try await access.perform { try await $0.trending(mediaType: mediaType, page: page) }
            if page == 1 { announcedPages = max(1, result.totalPages) }
            // Eine leere angeforderte Seite — auch die letzte, auch wenn ihre Antwort die Seitenzahl nachträglich
            // senkt — ist ein widersprüchlicher Stand: Der Lauf ist unvollständig (kein Schreiben, Fehlschlag
            // verbucht), ein Ausschnitt ersetzte sonst die vollständige Liste.
            if result.hits.isEmpty { throw TMDBError.badResponse }
            hits += result.hits
            if page >= announcedPages { break }
        }
        return Self.entries(from: hits)
    }

    /// Baut die Einträge in der Reihenfolge von TMDB (= Rang), ohne doppelte Nummern. Einträge ohne
    /// Namen oder ohne Plakat fallen weg (eine Posterreihe braucht ein Plakat); die Wertung bleibt nur mit
    /// den Mindeststimmen (`TMDBCardRules.minimumVoteCount`). Ein Film ohne Jahr
    /// bleibt: Der Abgleich über die Anbieter-Nummer braucht kein Jahr, nur die Titelregel tut es.
    static func entries(from hits: [TMDBSearchHit]) -> [TrendingEntry] {
        var seen = Set<Int>()
        var result: [TrendingEntry] = []
        for hit in hits where seen.insert(hit.id).inserted {
            let name = hit.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty, let poster = hit.posterURL else { continue }
            result.append(TrendingEntry(
                id: hit.id, title: name, originalTitle: hit.originalTitle, posterPath: poster,
                backdropPath: hit.backdropURL, plot: hit.overview, year: hit.year,
                // Dieselbe Regel wie auf den Karten (F7): Eine Wertung gilt erst ab den Mindeststimmen.
                rating: (hit.voteCount ?? 0) >= TMDBCardRules.minimumVoteCount ? hit.rating : nil,
                originalLanguage: hit.originalLanguage
            ))
            if result.count == entriesPerKind { break }
        }
        return result
    }
}
