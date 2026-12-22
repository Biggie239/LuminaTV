import Foundation
import IPTVModels
import IPTVSync
import Testing
@testable import IPTVMetadata

/// Fehler-Cooldown des `CardArtworkLoader`: Ein dauerhaft fehlschlagender
/// Netzpfad (Rate-Limit, Ausfall) darf beim Scrollen nicht bei jedem Karten-Erscheinen
/// erneut ins Netz rennen — ab der Fehler-Schwelle greift ein kurzer, globaler Cooldown; ein
/// EINZELNER Fehler bleibt sofort retrybar (R1-Kompatibilität, siehe `transientErrorsAreNotMemoized`).
/// Seit B-902 PR 4a gegen TMDB.
@Suite struct CardArtworkLoaderCooldownTests {
    private typealias Bed = TMDBLoaderBed

    /// B-809: Suchtreffer müssen titelgleich sein — die Antwort spiegelt die Query.
    private static func searchResponse(for url: URL) -> TMDBTransport.Response {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "query" })?.value ?? "Zwei"
        return TMDBTransport.Response(statusCode: 200, data: Data(Bed.search(Bed.searchHit(603, query)).utf8))
    }

    private func makeBed(
        threshold: Int = 2, maxConcurrent: Int = 3,
        respond: @escaping TMDBRoutedTransport.Responder
    ) throws -> Bed.Bed {
        let router = TMDBRoutedTransport()
        router.route("/3/search/movie", respond)
        return try Bed.make(
            router, maxConcurrent: maxConcurrent,
            failureCooldownThreshold: threshold, failureCooldownInterval: 60
        )
    }

    @Test func wiederholteFehlerLoesenCooldownAus() async throws {
        let bed = try makeBed { _ in throw URLError(.badServerResponse) }
        let start = Date()

        // Verschiedene Titel → das Fehltreffer-Memo greift nicht; isoliert den Cooldown.
        // Erster Fehler: noch kein Cooldown (R1 — Einzel-Blip bleibt retrybar).
        _ = await bed.loader.posterURL(title: "Film Eins", mediaType: .movie, now: start)
        #expect(bed.router.urls.count == 1)
        // Zweiter Fehler: Schwelle erreicht → Cooldown ab jetzt.
        _ = await bed.loader.posterURL(title: "Film Zwei", mediaType: .movie, now: start.addingTimeInterval(1))
        #expect(bed.router.urls.count == 2)
        // Weitere Karte im Fenster berührt das Netz NICHT mehr.
        _ = await bed.loader.posterURL(title: "Film Drei", mediaType: .movie, now: start.addingTimeInterval(2))
        #expect(bed.router.urls.count == 2)
        // Nach Ablauf des Fensters wieder ein Versuch.
        _ = await bed.loader.posterURL(title: "Film Vier", mediaType: .movie, now: start.addingTimeInterval(120))
        #expect(bed.router.urls.count == 3)
    }

    @Test func erfolgSetztFehlerzaehlerUndCooldownZurueck() async throws {
        let seen = LoaderBed.AccessCounter()
        let bed = try makeBed { url in
            seen.increment()
            // Muster Fehler → Erfolg → Fehler: der Erfolg dazwischen setzt den Streak zurück,
            // also darf der dritte (Einzel-)Fehler noch KEINEN Cooldown auslösen.
            if seen.count == 2 { return Self.searchResponse(for: url) }
            throw URLError(.badServerResponse)
        }
        let start = Date()

        _ = await bed.loader.posterURL(title: "Eins", mediaType: .movie, now: start)
        _ = await bed.loader.posterURL(title: "Zwei", mediaType: .movie, now: start.addingTimeInterval(1))
        _ = await bed.loader.posterURL(title: "Drei", mediaType: .movie, now: start.addingTimeInterval(2))
        #expect(bed.router.urls.count == 3)
        // Vierte Karte darf sofort wieder ins Netz — der zurückgesetzte Streak lässt keinen
        // Cooldown greifen.
        _ = await bed.loader.posterURL(title: "Vier", mediaType: .movie, now: start.addingTimeInterval(3))
        #expect(bed.router.urls.count == 4)
    }

    @Test func wartendeRespektierenNachtraeglichGesetztenCooldown() async throws {
        // Ein Wartender, der schon VOR dem Cooldown in `acquireSlot()`
        // hängt, resümiert nach der Slot-Freigabe — er muss den inzwischen gesetzten Cooldown
        // ERNEUT lesen, sonst drückt der gestaute Grid-Burst trotz Cooldown ins Netz.
        let (gateStream, gateContinuation) = AsyncStream<Void>.makeStream()
        let bed = try makeBed(threshold: 1, maxConcurrent: 1) { _ in
            var iterator = gateStream.makeAsyncIterator()
            _ = await iterator.next()   // der erste Lookup hält den Slot, bis das Gate öffnet
            throw URLError(.badServerResponse)
        }
        let start = Date()

        let first = Task { await bed.loader.posterURL(title: "A", mediaType: .movie, now: start) }
        while bed.router.urls.count < 1 { try await Task.sleep(for: .milliseconds(10)) }
        // B reiht sich an der Drossel ein, BEVOR A fehlschlägt (Cooldown noch nicht gesetzt).
        let second = Task { await bed.loader.posterURL(title: "B", mediaType: .movie, now: start) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await bed.loader.pendingWaiterCountForTesting == 1)

        // A schlägt fehl → Cooldown gesetzt → A gibt Slot frei → B bekommt ihn.
        gateContinuation.finish()
        _ = await first.value
        _ = await second.value
        // B hat den Cooldown nach der Slot-Freigabe gesehen und NICHT ins Netz gegriffen.
        #expect(bed.router.urls.count == 1)
    }

    @Test func abgebrocheneAnfragenZaehlenNichtAlsFehler() async throws {
        // Ein Task-Abbruch (URLError.cancelled) darf den Fehler-Streak nicht
        // hochzählen — sonst öffneten zwei normale Scroll-Abbrüche den Cooldown und blockierten
        // unbeteiligte Poster für 60 s, obwohl der Dienst und das Token gesund sind.
        let seen = LoaderBed.AccessCounter()
        let bed = try makeBed { url in
            seen.increment()
            if seen.count <= 2 { throw URLError(.cancelled) }   // die ersten beiden sind „Abbrüche"
            return Self.searchResponse(for: url)
        }
        let start = Date()

        _ = await bed.loader.posterURL(title: "A", mediaType: .movie, now: start)
        _ = await bed.loader.posterURL(title: "B", mediaType: .movie, now: start.addingTimeInterval(1))
        // Kein Cooldown durch Abbrüche → die dritte Karte geht wirklich ins Netz.
        let poster = await bed.loader.posterURL(title: "C", mediaType: .movie, now: start.addingTimeInterval(2))
        #expect(bed.router.urls.count == 3)
        #expect(poster == Bed.posterURL(603))
    }

    /// Ein 401 ist weder Netzfehler noch Befund über den Titel: Ein zurückgewiesener Schlüssel vergeht
    /// nicht durch Warten, und mit dem erneuerten Schlüssel soll sofort wieder geladen werden. Der Lader
    /// zählt ihn deshalb nicht in die Pause; gemeldet wird er an einer Stelle, von `TMDBAccess`.
    @Test func eineAblehnungDesTokensOeffnetKeinePauseUndWirdGemeldet() async throws {
        let bed = try makeBed { _ in TMDBTransport.Response(statusCode: 401, data: Data()) }
        let start = Date()

        for index in 0..<4 {
            _ = await bed.loader.posterURL(
                title: "Film \(index)", mediaType: .movie, now: start.addingTimeInterval(Double(index))
            )
        }

        #expect(bed.router.urls.count == 4, "Keine Pause: jede Karte darf es mit dem (erneuerten) Token versuchen.")
        #expect(bed.rejections.fingerprints == Array(repeating: "fp-test", count: 4))
    }

    /// Eine 401-Antwort löscht außerdem die Pause, die ein früherer Netzfehler geöffnet hat: Das
    /// frische Token bekommt seine Chance, ohne Minuten zu warten.
    @Test func eineAblehnungLoeschtEineBereitsOffenePause() async throws {
        let seen = LoaderBed.AccessCounter()
        let bed = try makeBed(threshold: 1) { _ in
            seen.increment()
            if seen.count == 1 { throw URLError(.badServerResponse) }   // öffnet die Pause
            return TMDBTransport.Response(statusCode: 401, data: Data())
        }
        let start = Date()

        _ = await bed.loader.posterURL(title: "A", mediaType: .movie, now: start)   // Fehler: Pause offen
        _ = await bed.loader.posterURL(title: "B", mediaType: .movie, now: start.addingTimeInterval(120))   // 401
        _ = await bed.loader.posterURL(title: "C", mediaType: .movie, now: start.addingTimeInterval(121))

        #expect(bed.router.urls.count == 3, "Nach dem 401 ist die Pause weg; C geht wieder ins Netz.")
    }

    /// 429 ist ein Dienstfehler wie jeder andere: Er zählt in die Pause.
    @Test func eineDrosselungDesDienstesZaehltAlsNetzfehler() async throws {
        let bed = try makeBed { _ in TMDBTransport.Response(statusCode: 429, data: Data()) }
        let start = Date()

        _ = await bed.loader.posterURL(title: "A", mediaType: .movie, now: start)
        _ = await bed.loader.posterURL(title: "B", mediaType: .movie, now: start.addingTimeInterval(1))
        _ = await bed.loader.posterURL(title: "C", mediaType: .movie, now: start.addingTimeInterval(2))

        #expect(bed.router.urls.count == 2, "Die Schwelle ist nach zwei Drosselungen erreicht.")
        #expect(bed.rejections.fingerprints.isEmpty)
    }

    /// Ein 404 des **Suchendpunkts** ist kein Befund über den Titel (B-923): Der Dienst ist
    /// gestört, kein Werk wurde als fehlend bestätigt. Er zählt wie ein Netzfehler — kein gemerkter
    /// Titelfehltreffer; der nächste Besuch sucht erneut, sobald TMDB wieder antwortet.
    @Test func einSuch404IstKeinTitelbefund() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", status: 404, json: #"{"status_code":34,"success":false}"#)
        let bed = try Bed.make(router)
        let start = Date()

        let first = await bed.loader.posterURL(title: "The Matrix", mediaType: .movie, now: start)
        #expect(first == nil)
        #expect(bed.router.count(prefix: "/3/search") == 1)
        #expect(await bed.loader.missMemoCount == 0, "Kein Titelfehltreffer gemerkt.")

        // Der Dienst ist wieder gesund: derselbe Titel wird erneut gesucht und gefunden.
        router.respond("/3/search/movie", json: TMDBLoaderBed.search(TMDBLoaderBed.searchHit(603, "The Matrix")))
        let again = await bed.loader.posterURL(title: "The Matrix", mediaType: .movie, now: start.addingTimeInterval(60))

        #expect(again == TMDBLoaderBed.posterURL(603))
        #expect(bed.router.count(prefix: "/3/search") == 2)
    }
}
