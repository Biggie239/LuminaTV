import Foundation
import SwiftData
import Testing
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVProviders
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-775: Die Versuchskette einer Karte bleibt eine Kette.
///
/// Eine Weiterschauen-Episode hat zwei Wege zu ihrem Bild: den Serientitel und, falls der nichts
/// bringt, den gecachten Kanal. Seit der Rail-Aufbau mehrere Karten **gleichzeitig** auflöst, wäre
/// es die einfachere Umsetzung gewesen, beide Wege nebeneinander loszuschicken — und für jede
/// Episode mit brauchbarem Serientitel eine zweite Suche zu erzeugen, die niemand braucht.
/// Der zentrale Schlüssel ist geteilt; solche Anfragen gehen auf das Konto aller Nutzer.
///
/// Diese Suite hält beide Hälften fest: Der erste Treffer beendet die Kette, und ein Fehlschlag
/// gibt sie an den nächsten Versuch weiter.
@Suite struct RailArtworkPosterChainHostedTests {
    private static let quelle = UUID()

    /// „Treffer …" findet TMDB (Serie bzw. Film), alles andere nicht — und die Attrappe hält
    /// fest, wonach wirklich gesucht wurde: Die Zahl allein würde nicht zeigen, ob die Kette beim
    /// richtigen Versuch stehen geblieben ist.
    private static func netz() -> TMDBHostedFake {
        TMDBHostedFake(
            .init(1, "Treffer Serie", file: "plakat.jpg", type: .tv),
            .init(2, "Treffer Kanal", file: "plakat.jpg")
        )
    }

    @MainActor
    private func store(netz: TMDBHostedFake) throws -> RailArtworkStore {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        return RailArtworkStore(
            loader: netz.makeLoader(container: container),
            policy: { EnrichmentPolicy(enrichmentEnabled: true) }
        )
    }

    private func kanal(_ name: String) -> CachedChannel {
        CachedChannel(streamID: name, name: name, logoURL: nil, kind: .vod, sourceID: Self.quelle)
    }

    /// **Der erste Treffer beendet die Kette** — der zweite Weg wird gar nicht erst betreten.
    @Test @MainActor func nachEinemTrefferWirdNichtWeitergesucht() async throws {
        let netz = Self.netz()
        let speicher = try store(netz: netz)
        let serie = try #require(speicher.posterIdentity(seriesTitle: "Treffer Serie"))
        let ersatz = try #require(speicher.posterIdentity(for: kanal("Treffer Kanal")))

        let schluessel = await speicher.resolvedPosterKey(anyOf: [serie, ersatz])

        #expect(schluessel != nil)
        let abfragen = netz.searchQueries
        #expect(abfragen == ["Treffer Serie"], "Der Kanal-Weg darf nach einem Treffer nicht laufen.")
    }

    /// **Ein Fehlschlag reicht weiter** — genau das war die alte `if let … else if let …`-Kette.
    @Test @MainActor func ohneTrefferUebernimmtDerNaechsteVersuch() async throws {
        let netz = Self.netz()
        let speicher = try store(netz: netz)
        let serie = try #require(speicher.posterIdentity(seriesTitle: "Leer Serie"))
        let ersatz = try #require(speicher.posterIdentity(for: kanal("Treffer Kanal")))

        let schluessel = await speicher.resolvedPosterKey(anyOf: [serie, ersatz])

        #expect(schluessel != nil)
        let abfragen = netz.searchQueries
        #expect(abfragen == ["Leer Serie", "Treffer Kanal"])
    }

    /// Ein zweiter Lauf meldet nichts mehr: Der Treffer steckte schon im ersten Schnappschuss.
    /// Ohne diese Regel frischte der Rail-Aufbau Karten auf, an denen sich nichts geändert hat.
    @Test @MainActor func einBekannterTrefferGiltNichtAlsNeu() async throws {
        let netz = Self.netz()
        let speicher = try store(netz: netz)
        let versuch = try #require(speicher.posterIdentity(seriesTitle: "Treffer Serie"))

        #expect(await speicher.resolvedPosterKey(versuch) != nil)
        #expect(await speicher.resolvedPosterKey(versuch) == nil, "Kein NEUER Treffer.")
        let abfragen = netz.searchQueries
        #expect(abfragen == ["Treffer Serie"], "Der zweite Lauf darf nicht erneut ins Netz.")
    }

    // MARK: - Wertungs-Abzeichen (B-783, B-822 PR 5a-2)

    /// Die Wertung kommt aus der Katalogzeile: ohne Speicher, ohne Nachschlag, ohne Netz (I6).
    /// Das Komma des Anbieters wird zum Punkt, angezeigt wird eine Nachkommastelle.
    @Test @MainActor func eineAnbieterWertungKommtAusDerKatalogzeile() {
        let film = CachedChannel(streamID: "1", name: "Film", kind: .vod, providerRating: "7.5")
        let snapshot = CachedChannelSnapshot(
            streamID: "1", name: "Film", kind: .vod, sourceID: nil, providerRating: "8.0"
        )

        #expect(film.providerRatingText == "7.5")
        #expect(snapshot.providerRatingText == "8.0")
    }

    /// Filme und Serien tragen das Abzeichen (Serien seit B-835); Live liefert `nil`, auch wenn
    /// eine Zeile (etwa aus einem Altbestand) einen Wert hätte.
    @Test @MainActor func filmeUndSerienTragenEineWertungLiveNicht() {
        let serie = CachedChannel(streamID: "1", name: "Serie", kind: .series, providerRating: "8.0")
        let sender = CachedChannel(streamID: "2", name: "Sender", kind: .live, providerRating: "7.5")
        let serienFenster = CachedChannelSnapshot(
            streamID: "1", name: "Serie", kind: .series, sourceID: nil, providerRating: "7.0"
        )

        #expect(serie.providerRatingText == "8.0")
        #expect(serienFenster.providerRatingText == "7.0")
        #expect(sender.providerRatingText == nil)
    }

    /// Null, Text, leer und fehlend ergeben kein Abzeichen — nie „0.0".
    @Test @MainActor func eineNullOderTextIstKeineWertung() {
        for roh in [nil, "", "0", "0.0", "0.04", "gut", "11"] as [String?] {
            let zeile = CachedChannel(streamID: "1", name: "Film", kind: .vod, providerRating: roh)
            #expect(zeile.providerRatingText == nil, "\(roh ?? "nil")")
        }
    }

    /// Mehr Nachkommastellen werden auf eine gerundet statt verworfen (Nutzerwunsch 2026-10-15).
    @Test @MainActor func mehrNachkommastellenWerdenGerundet() {
        let zeile = CachedChannel(streamID: "1", name: "Film", kind: .vod, providerRating: "7.25")
        #expect(zeile.providerRatingText == "7.3")
    }

    /// Bleibt die ganze Kette ohne Treffer, meldet sie nichts — und hat jeden Weg einmal versucht.
    @Test @MainActor func eineKetteOhneTrefferMeldetNichts() async throws {
        let netz = Self.netz()
        let speicher = try store(netz: netz)
        let serie = try #require(speicher.posterIdentity(seriesTitle: "Leer Serie"))
        let ersatz = try #require(speicher.posterIdentity(for: kanal("Leer Kanal")))

        #expect(await speicher.resolvedPosterKey(anyOf: [serie, ersatz]) == nil)
        let abfragen = netz.searchQueries
        #expect(abfragen == ["Leer Serie", "Leer Kanal"])
    }
}

/// B-857: Bilder der Xtream-Episoden in der Weiterschauen-Reihe.
@MainActor
@Suite struct ContinueEpisodeArtworkHostedTests {
    private typealias Kandidat = ContinueEpisodeArtwork.SeriesCandidate

    private static let quelle = UUID()

    private func artikel(poster: String? = nil, backdrop: String? = nil) -> CatalogItem {
        CatalogItem(
            title: "Dark", year: "", genre: "", kind: .film, gradientTop: .black, gradientBottom: .black,
            posterURLString: poster, backdropURLString: backdrop
        )
    }

    private func folge(
        id: String = "folge-1", titel: String? = "Dark", poster: String? = nil, backdrop: String? = nil
    ) -> HomeCard {
        let fortschritt = WatchProgress(
            streamID: id, sourceID: Self.quelle, kind: .series, episodeSeriesTitle: titel
        )
        return HomeCard(id: id, target: .episode(fortschritt), item: artikel(poster: poster, backdrop: backdrop))
    }

    private func reihe(_ karten: [HomeCard], id: String = HomeRail.continueRailID) -> HomeRail {
        HomeRail(id: id, label: "Reihe", cards: karten, header: nil)
    }

    private func jobs(_ rails: [HomeRail], known: [String: ContinueEpisodeArtwork] = [:], xtream: Bool = true)
        -> [ContinueEpisodeArtworkPlan.Job] {
        ContinueEpisodeArtworkPlan.jobs(for: rails, known: known, isXtream: { _ in xtream })
    }

    @Test func episodeImageFillsBackdropAndCoverFillsPoster() {
        let bild = ContinueEpisodeArtwork.resolved(
            candidates: [Kandidat(seriesID: "7", coverURL: "https://x/cover.jpg")],
            stored: StoredEpisodeImage(seriesID: "7", imageURL: "https://x/folge.jpg")
        )
        let karte = ContinueEpisodeArtworkPlan.attaching(bild, to: folge())
        #expect(karte.item.posterURLString == "https://x/cover.jpg")
        #expect(karte.item.backdropURLString == "https://x/folge.jpg")
        #expect(karte.item.heroImageURLString == "https://x/folge.jpg")
    }

    /// Ohne Serien-Cover bleibt die Hochkant-Karte auf iPhone und iPad nicht leer.
    @Test func episodeImageFillsPosterWithoutCover() {
        let bild = ContinueEpisodeArtwork.resolved(
            candidates: [Kandidat(seriesID: "7", coverURL: nil)],
            stored: StoredEpisodeImage(seriesID: "7", imageURL: "https://x/folge.jpg")
        )
        #expect(ContinueEpisodeArtworkPlan.attaching(bild, to: folge()).item.posterURLString == "https://x/folge.jpg")
    }

    /// Ohne gespeicherte Folgenliste zeigt die Karte das Cover und fragt später erneut.
    @Test func coverAloneStaysOpenForALaterList() {
        let bild = ContinueEpisodeArtwork.resolved(
            candidates: [Kandidat(seriesID: "7", coverURL: "https://x/cover.jpg")], stored: nil
        )
        let karte = ContinueEpisodeArtworkPlan.attaching(bild, to: folge())
        #expect(karte.item.posterURLString == "https://x/cover.jpg")
        #expect(karte.item.backdropURLString == nil)
        #expect(!bild.isFinal)
    }

    /// Fassungen desselben Titels: Das Cover kommt von der Fassung, in deren Liste die Folge steht.
    @Test func coverComesFromTheSeriesThatHoldsTheEpisode() {
        let bild = ContinueEpisodeArtwork.resolved(
            candidates: [
                Kandidat(seriesID: "7", coverURL: "https://x/andere.jpg"),
                Kandidat(seriesID: "8", coverURL: "https://x/richtig.jpg"),
            ],
            stored: StoredEpisodeImage(seriesID: "8", imageURL: nil)
        )
        #expect(bild.cover == "https://x/richtig.jpg")
        #expect(bild.isFinal)
    }

    /// Vorhandene Bilder bleiben stehen, sonst verdrängte der Rückfall ein TheTVDB-Plakat.
    @Test func existingImagesAreKept() {
        let bild = ContinueEpisodeArtwork.resolved(
            candidates: [Kandidat(seriesID: "7", coverURL: "https://x/cover.jpg")], stored: nil
        )
        let karte = ContinueEpisodeArtworkPlan.attaching(bild, to: folge(poster: "https://x/tvdb.jpg"))
        #expect(karte.item.posterURLString == "https://x/tvdb.jpg")
    }

    @Test func jobsCoverOpenXtreamEpisodesOfTheContinueRailOnly() {
        let fertig = ContinueEpisodeArtwork.resolved(
            candidates: [], stored: StoredEpisodeImage(seriesID: "7", imageURL: nil)
        )
        let rails = [
            reihe([folge(id: "offen"), folge(id: "fertig"), folge(id: "ohne", titel: nil)]),
            reihe([folge(id: "fremd")], id: HomeRail.favoritesRailID),
        ]
        #expect(jobs(rails, known: ["fertig": fertig]).map(\.cardID) == ["offen"])
        #expect(jobs(rails, xtream: false).isEmpty)
    }

    /// Die Kandidaten werden nur einmal gesucht, die Liste bei jedem Durchgang erneut.
    @Test func openEntryKeepsItsCandidatesForTheNextPass() {
        let offen = ContinueEpisodeArtwork.resolved(candidates: [Kandidat(seriesID: "7", coverURL: nil)], stored: nil)
        let auftrag = jobs([reihe([folge(id: "offen")])], known: ["offen": offen]).first
        #expect(auftrag?.candidates == [Kandidat(seriesID: "7", coverURL: nil)])
    }

    /// Fehlt der Katalog noch oder scheitert das Lesen, sucht der nächste Durchgang neu.
    @Test func emptySearchIsRepeatedAndResolvesLater() {
        let leer = ContinueEpisodeArtwork.resolved(candidates: [], stored: nil)
        #expect(!leer.isFinal)
        let auftrag = jobs([reihe([folge(id: "offen")])], known: ["offen": leer]).first
        #expect(auftrag != nil)
        #expect(auftrag?.candidates == nil)

        let spaeter = ContinueEpisodeArtwork.resolved(
            candidates: [Kandidat(seriesID: "7", coverURL: "https://x/cover.jpg")],
            stored: StoredEpisodeImage(seriesID: "7", imageURL: "https://x/folge.jpg")
        )
        let karte = ContinueEpisodeArtworkPlan.attaching(spaeter, to: folge(id: "offen"))
        #expect(karte.item.posterURLString == "https://x/cover.jpg")
        #expect(karte.item.backdropURLString == "https://x/folge.jpg")
    }

    @Test func deliveryFindsTheCardByIDAndIgnoresGoneCards() {
        var rails = [reihe([folge(id: "a"), folge(id: "b")])]
        let bild = ContinueEpisodeArtwork.resolved(
            candidates: [Kandidat(seriesID: "7", coverURL: "https://x/cover.jpg")], stored: nil
        )
        ContinueEpisodeArtworkPlan.deliver(bild, cardID: "b", to: &rails)
        ContinueEpisodeArtworkPlan.deliver(bild, cardID: "weg", to: &rails)
        #expect(rails[0].cards[0].item.posterURLString == nil)
        #expect(rails[0].cards[1].item.posterURLString == "https://x/cover.jpg")
    }
}

/// Die Szenenbilder der breiten Weiterschauen-Karten (Apple TV).
///
/// Geprüft wird `ContinueBackdropPlan` — welche Karten einen Nachschlag bekommen, wohin ein
/// Ergebnis zugestellt wird und dass ein Neuaufbau der Reihe das geladene Bild behält. Der
/// Aufruf aus `rebuildRails` (`loadContinueBackdrops`) wählt nur den Umfang je Plattform
/// (iPhone/iPad: Filme, Apple TV: Filme und Episoden, B-927); die Auswahl selbst ist `jobs(scope:)`.
@MainActor
@Suite struct ContinueBackdropPlanHostedTests {
    /// Hält Antworten zurück, bis der Test sie freigibt — für den Abbruch vor der Antwort.
    private actor Schranke {
        private var wartende: [CheckedContinuation<Void, Never>] = []
        private var offen: Bool
        private(set) var angekommen = 0
        init(offen: Bool) { self.offen = offen }
        func warte() async {
            angekommen += 1
            guard !offen else { return }
            await withCheckedContinuation { wartende.append($0) }
        }
        func oeffne() {
            offen = true
            wartende.forEach { $0.resume() }
            wartende = []
        }
    }

    private final class Sammler {
        var zugestellt: [ContinueBackdropPlan.Job] = []
    }

    private struct Aufbau {
        let speicher: RailArtworkStore
        let netz: TMDBHostedFake
        let schranke: Schranke
    }

    private static let quelle = UUID()

    /// Film 1 und die Serie haben ein Szenenbild, Film 2 nur ein Plakat. Die Filme ruft die Katalogzeile
    /// direkt über ihre Anbieter-Kennung ab (die Kennung ist die TMDB-Nummer), die Serie die Titelsuche.
    private nonisolated static func titel() -> TMDBHostedFake {
        TMDBHostedFake(
            .init(1, "Film 1", file: "b1.jpg"),
            .init(2, "Film 2", file: "p2.jpg", hasBackdrop: false),
            .init(9, "Dark", file: "bd.jpg", type: .tv, year: 2017)
        )
    }

    private func aufbau(offen: Bool = true) throws -> Aufbau {
        let behaelter = try ModelContainerFactory.makeInMemoryContainer()
        let netz = Self.titel()
        let schranke = Schranke(offen: offen)
        netz.onRequest { _ in await schranke.warte() }
        let speicher = RailArtworkStore(
            loader: netz.makeLoader(container: behaelter),
            policy: { EnrichmentPolicy(enrichmentEnabled: true) }
        )
        return Aufbau(speicher: speicher, netz: netz, schranke: schranke)
    }

    private func artikel(_ titel: String, poster: String? = nil, backdrop: String? = nil) -> CatalogItem {
        CatalogItem(
            title: titel, year: "", genre: "", kind: .film, gradientTop: .black, gradientBottom: .black,
            posterURLString: poster, backdropURLString: backdrop
        )
    }

    private func filmkarte(
        _ id: Int, cover: String? = nil, kind: ChannelKind = .vod, backdrop: String? = nil
    ) -> HomeCard {
        let kanal = CachedChannel(
            streamID: "film-\(id)", name: "Film \(id)", logoURL: cover, kind: kind,
            sourceID: Self.quelle, providerTMDBID: id
        )
        return HomeCard(
            id: "film-\(id)", target: .channel(kanal),
            item: artikel("Film \(id)", poster: cover, backdrop: backdrop)
        )
    }

    private func folgenkarte() -> HomeCard {
        let fortschritt = WatchProgress(
            streamID: "folge-1", sourceID: Self.quelle, kind: .series, episodeSeriesTitle: "Dark"
        )
        return HomeCard(
            id: "folge-1", target: .episode(fortschritt), item: artikel("Dark — Folge 1"),
            posterSeriesTitle: "Dark"
        )
    }

    private func reihe(_ karten: [HomeCard], id: String = HomeRail.continueRailID) -> HomeRail {
        HomeRail(id: id, label: "Reihe", cards: karten, header: nil)
    }

    /// Ein Anbieter-Cover verhindert den Nachschlag nicht (ein Anbieter liefert kein Szenenbild);
    /// Live-Kanäle, Karten mit Szenenbild und andere Reihen bekommen keinen.
    @Test func jobsCoverExactlyTheCardsThatCanGetABackdrop() throws {
        let bed = try aufbau()
        let mitCover = filmkarte(1, cover: "https://anbieter.example/cover.jpg")
        let rails = [
            reihe([mitCover, filmkarte(3, kind: .live), filmkarte(4, backdrop: "https://x/b.jpg"), folgenkarte()]),
            reihe([filmkarte(5)], id: HomeRail.favoritesRailID),
        ]

        let auftraege = ContinueBackdropPlan.jobs(for: rails, store: bed.speicher)

        #expect(auftraege.map(\.cardID) == ["film-1", "folge-1"])
    }

    /// B-927: iPhone und iPad laden nur Filme — Episoden-Karten (Serien-Regel B-902 PR 5b) bleiben
    /// unberührt; Apple TV lädt beide. Ein Film ohne Szenenbild bekommt auf iOS einen Auftrag.
    @Test func moviesOnlyScopeSkipsEpisodeCards() throws {
        let bed = try aufbau()
        let rails = [reihe([filmkarte(1), folgenkarte(), filmkarte(2)])]

        let nurFilme = ContinueBackdropPlan.jobs(for: rails, store: bed.speicher, scope: .moviesOnly)
        let alle = ContinueBackdropPlan.jobs(for: rails, store: bed.speicher, scope: .moviesAndEpisodes)

        #expect(nurFilme.map(\.cardID) == ["film-1", "film-2"])
        #expect(alle.map(\.cardID) == ["film-1", "folge-1", "film-2"])
    }

    /// B-927: Der Deckel begrenzt die Aufträge je Aufbau (in der Reihenfolge der Reihe) und gleicht
    /// der Länge der Reihe.
    @Test func jobsAreCappedPerBuild() throws {
        let bed = try aufbau()
        let rails = [reihe((1...5).map { filmkarte($0) })]

        let gedeckelt = ContinueBackdropPlan.jobs(for: rails, store: bed.speicher, scope: .moviesOnly, limit: 2)

        #expect(gedeckelt.map(\.cardID) == ["film-1", "film-2"])
        #expect(ContinueBackdropPlan.maxJobs == HomeContent.continueWatchingLimit)
    }

    /// Ein Treffer wird gemeldet; ohne Szenenbild bei TMDB kommt nichts — die Karte behält ihr
    /// Plakat. Je Karte genau ein Abruf über die Anbieter-Kennung; ein Vollabruf entfällt, denn der
    /// Kurzabruf trägt das Szenenbild schon (B-902 PR 4a).
    @Test func loadReportsBackdropsAndLeavesPosterOnlyTitlesAlone() async throws {
        let bed = try aufbau()
        let rails = [reihe([filmkarte(1), filmkarte(2)])]
        let sammler = Sammler()

        await ContinueBackdropPlan.load(
            ContinueBackdropPlan.jobs(for: rails, store: bed.speicher), store: bed.speicher
        ) { sammler.zugestellt.append($0) }

        #expect(sammler.zugestellt.map(\.cardID) == ["film-1"])
        #expect(sammler.zugestellt.first?.url?.contains("b1.jpg") == true)
        // Die Abrufe laufen gleichzeitig; ihre Reihenfolge ist nicht festgelegt.
        #expect(bed.netz.paths.sorted() == ["/3/movie/1", "/3/movie/2"], "Je Karte genau ein Abruf über die Kennung.")
    }

    /// Zugestellt wird über die Kennung: Eine umsortierte Reihe trifft die richtige Karte, eine
    /// inzwischen entfernte Karte bekommt nichts, andere Reihen bleiben unberührt.
    @Test func deliveryFollowsTheCardIDNotThePosition() throws {
        let bed = try aufbau()
        let identitaet = try #require(ContinueBackdropPlan.identity(for: filmkarte(1), store: bed.speicher))
        let ergebnis = ContinueBackdropPlan.Job(cardID: "film-1", identity: identitaet, url: "https://x/b1.jpg")

        var umsortiert = [reihe([filmkarte(1)], id: HomeRail.favoritesRailID), reihe([filmkarte(2), filmkarte(1)])]
        ContinueBackdropPlan.deliver(ergebnis, to: &umsortiert)
        #expect(umsortiert[1].cards.map(\.item.backdropURLString) == [nil, "https://x/b1.jpg"])
        #expect(umsortiert[0].cards[0].item.backdropURLString == nil)

        var entfernt = [reihe([filmkarte(2)])]
        ContinueBackdropPlan.deliver(ergebnis, to: &entfernt)
        #expect(entfernt[0].cards[0].item.backdropURLString == nil)
    }

    /// Abbruch vor der Antwort: Es wird nichts zugestellt.
    @Test func aCancelledRunDeliversNothing() async throws {
        let bed = try aufbau(offen: false)
        let auftraege = ContinueBackdropPlan.jobs(for: [reihe([filmkarte(1)])], store: bed.speicher)
        let sammler = Sammler()
        let lauf = Task { @MainActor in
            await ContinueBackdropPlan.load(auftraege, store: bed.speicher) { sammler.zugestellt.append($0) }
        }
        while await bed.schranke.angekommen == 0 { await Task.yield() }

        lauf.cancel()
        await bed.schranke.oeffne()
        await lauf.value

        #expect(sammler.zugestellt.isEmpty)
    }

    /// B-927: Eine zurückgehaltene Antwort stellt nichts zu, solange sie aussteht — der Aufbau
    /// meldet auf iPhone und iPad VOR diesem Lauf fertig (`rebuildRails`), die Szenenbilder kommen danach.
    /// Nach Freigabe kommt das Bild; die Aufträge enthalten auf iOS nur den Film, nie die Folge.
    @Test func aHeldResponseDeliversNothingUntilReleasedAndOnlyForMovies() async throws {
        let bed = try aufbau(offen: false)
        let rails = [reihe([filmkarte(1), folgenkarte()])]
        let auftraege = ContinueBackdropPlan.jobs(for: rails, store: bed.speicher, scope: .moviesOnly)
        let sammler = Sammler()
        let lauf = Task { @MainActor in
            await ContinueBackdropPlan.load(auftraege, store: bed.speicher) { sammler.zugestellt.append($0) }
        }
        while await bed.schranke.angekommen == 0 { await Task.yield() }
        #expect(sammler.zugestellt.isEmpty, "Solange die Antwort aussteht, ist nichts zugestellt.")

        await bed.schranke.oeffne()
        await lauf.value

        #expect(sammler.zugestellt.map(\.cardID) == ["film-1"])
    }

    /// Ein Neuaufbau der Reihe behält das geladene Serienbild einer Episode — ohne weiteren
    /// Nachschlag und ohne neuen Auftrag.
    @Test func aRebuiltEpisodeCardKeepsItsBackdropWithoutAnotherLookup() async throws {
        let bed = try aufbau()
        let sammler = Sammler()
        await ContinueBackdropPlan.load(
            ContinueBackdropPlan.jobs(for: [reihe([folgenkarte()])], store: bed.speicher), store: bed.speicher
        ) { sammler.zugestellt.append($0) }
        #expect(sammler.zugestellt.first?.url?.contains("bd.jpg") == true)
        let abrufeVorher = bed.netz.requestCount

        let neu = ContinueBackdropPlan.attachingCached(folgenkarte(), store: bed.speicher)

        #expect(neu.item.backdropURLString?.contains("bd.jpg") == true)
        #expect(ContinueBackdropPlan.jobs(for: [reihe([neu])], store: bed.speicher).isEmpty)
        #expect(bed.netz.requestCount == abrufeVorher)
    }

    // MARK: - Startseiten-Aufträge nach echtem Posterbedarf (B-822 PR 5a-2)

    private func favoritenFilm(
        _ id: Int, cover: String?, rating: String? = "7.5"
    ) -> CachedChannel {
        CachedChannel(
            streamID: "film-\(id)", name: "Film \(id)", logoURL: cover, kind: .vod,
            sourceID: Self.quelle, providerTMDBID: id, providerRating: rating
        )
    }

    private func verzeichnisSerie(_ titel: String, cover: String?) -> CachedSeriesSnapshot {
        CachedSeriesSnapshot(
            sourceID: Self.quelle, groupTitle: "Serien", seriesKey: titel, displayTitle: titel,
            logoURL: cover, episodeCount: 3
        )
    }

    /// Früher „einBrauchbarerAnbieterPosterLoestKeineMetadatenAnfrageAus": Der Riegel am Anbieter-Cover
    /// ist weg (B-902, F4). Jede Film- und Serienkachel holt ihren TMDB-Treffer — auch mit brauchbarem
    /// Anbieterposter —, denn Wertung und Plakat hängen an einer Zeile. Die Anbieter-Wertung steht
    /// weiter in der Katalogzeile.
    @Test func jedeKachelLaedtAuchMitBrauchbaremAnbieterPoster() async throws {
        let bed = try aufbau()
        let inhalt = HomeContent(activeSourceID: Self.quelle, sceneID: UUID())
        let filme = [favoritenFilm(1, cover: "https://anbieter.test/1.jpg")]
        let serien = [verzeichnisSerie("Dark", cover: "https://anbieter.test/dark.jpg")]

        await inhalt.loadArtwork(
            continueEntries: [],
            favorites: [.channel(filme[0]), .series(serien[0])],
            discoverTargets: HomeContent.DiscoverArtworkTargets(
                channels: [favoritenFilm(2, cover: "https://anbieter.test/2.jpg")],
                series: [verzeichnisSerie("Andere", cover: "https://anbieter.test/a.jpg")]
            ),
            store: bed.speicher, onLookupEnded: { _ in }
        )

        #expect(bed.netz.count(prefix: "/3/movie/") == 2, "Je Film ein Abruf über die Kennung.")
        #expect(bed.netz.count(prefix: "/3/search/tv") == 2, "Je Serie eine Titelsuche.")
        #expect(filme[0].providerRatingText == "7.5")
    }

    /// Fehlt das Poster oder gilt es als unbrauchbar, lädt weiterhin der Ersatz.
    @Test func einFehlendesOderUnbrauchbaresPosterLaedtWeiterDenErsatz() async throws {
        let bed = try aufbau()
        let inhalt = HomeContent(activeSourceID: Self.quelle, sceneID: UUID())
        let kaputt = "https://anbieter.test/kaputt.jpg"
        bed.speicher.markPosterUnavailable(kaputt, kind: .definitive)

        await inhalt.loadArtwork(
            continueEntries: [],
            favorites: [
                .channel(favoritenFilm(1, cover: nil)),
                .channel(favoritenFilm(2, cover: kaputt)),
                .series(verzeichnisSerie("Dark", cover: kaputt)),
            ],
            discoverTargets: HomeContent.DiscoverArtworkTargets(channels: [], series: []),
            store: bed.speicher, onLookupEnded: { _ in }
        )

        let pfade = bed.netz.paths
        #expect(pfade.contains("/3/movie/1"))
        #expect(pfade.contains("/3/movie/2"))
        #expect(pfade.contains("/3/search/tv"), "Die Serie ohne Kennung geht über die Titelsuche.")
    }
}
