import Foundation
import SwiftData
import Testing
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-972: Was ein Raster einmal zeigt, bleibt während des Besuchs stehen. Geprüft an der Ausgabe, die die Karte
/// zeichnet (`item`, `ratingText`), mit bewusst widersprüchlichen Daten von Anbieter und TMDB.
@MainActor
@Suite struct CardFaceHoldsHostedTests {
    private static let quelle = UUID()
    private static let cover = "https://anbieter.example/cover.png"
    private static let folgenbild = "https://anbieter.example/folge1.png"
    private static let tmdb = "https://image.tmdb.org/t/p/w500/tmdb.jpg"

    private let netz = TMDBHostedFake(
        .init(603, "The Matrix", file: "tmdb.jpg"), .init(1396, "Testserie", file: "tmdb.jpg", type: .tv)
    )
    private let behaelter: ModelContainer
    private let speicher: RailArtworkStore
    private let karten = CardFaceHolds()

    init() throws {
        behaelter = try ModelContainerFactory.makeInMemoryContainer()
        speicher = RailArtworkStore(loader: netz.makeLoader(container: behaelter)) { EnrichmentPolicy(enrichmentEnabled: true) }
    }

    private func speicher(uhr: Uhr) -> RailArtworkStore {
        RailArtworkStore(
            loader: netz.makeLoader(container: behaelter), policy: { EnrichmentPolicy(enrichmentEnabled: true) },
            now: { uhr.jetzt }, sleepUntil: { _ in try? await Task.sleep(for: .seconds(600)) }
        )
    }

    private func film(cover: String? = cover, rating: String? = "5.1", fassung: String = "a") -> CachedChannelSnapshot {
        CachedChannelSnapshot(copying: CachedChannel(
            streamID: "matrix-\(fassung)", name: "The Matrix", logoURL: cover, kind: .vod, sourceID: Self.quelle,
            providerTMDBID: 603, providerRating: rating
        ))
    }

    private func serie(_ titel: String = "Testserie") -> CachedSeriesSnapshot {
        CachedSeriesSnapshot(
            sourceID: Self.quelle, groupTitle: "G", seriesKey: titel, displayTitle: titel, logoURL: Self.folgenbild,
            episodeCount: 3, titleKey: "n:\(titel)|"
        )
    }

    private func plakat(_ film: CachedChannelSnapshot, in karten: CardFaceHolds? = nil) -> String? {
        (karten ?? self.karten).item(for: film, sourceName: "Quelle").posterURLString
    }

    private func plakat(_ serie: CachedSeriesSnapshot) -> String? {
        karten.item(for: serie, sourceName: "Quelle").posterURLString
    }

    private func wertung(_ film: CachedChannelSnapshot, in karten: CardFaceHolds? = nil) -> String? {
        (karten ?? self.karten)[film.id]?.rating
    }

    // MARK: - Filme

    @Test func aLateMatchChangesNeitherPosterNorRatingUntilTheNextVisit() async {
        let karte = film()
        await karten.hold([karte], store: speicher) { true }
        let vorher = wertung(karte)
        #expect(netz.requestCount == 0, "Das Festhalten geht nie ins Netz.")
        #expect(plakat(karte) == Self.cover)
        #expect(vorher != nil)

        await karten.load(karte, store: speicher)

        #expect(speicher.posterURL(for: karte) == Self.tmdb, "Der Treffer ist da, nur nicht sichtbar.")
        #expect(plakat(karte) == Self.cover)
        #expect(wertung(karte) == vorher)

        let naechsterBesuch = CardFaceHolds()
        await naechsterBesuch.hold([karte], store: speicher) { true }
        #expect(plakat(karte, in: naechsterBesuch) == Self.tmdb)
        #expect(wertung(karte, in: naechsterBesuch) != vorher)
    }

    @Test func emptySpotsAreFilledByTheMatch() async {
        let karte = film(cover: nil, rating: nil)
        await karten.hold([karte], store: speicher) { true }
        #expect(plakat(karte) == nil)
        #expect(wertung(karte) == nil)

        await karten.load(karte, store: speicher)

        #expect(plakat(karte) == Self.tmdb)
        #expect(wertung(karte) != nil)
    }

    /// B-753: Ein totes Anbieterbild darf ersetzt werden, und der Ersatz springt danach nicht zurück.
    @Test func aDeadProviderPosterIsReplacedAndStaysReplaced() async {
        let karte = film()
        await karten.hold([karte], store: speicher) { true }
        karten.posterFailed(Self.cover, kind: .definitive, for: karte, store: speicher)
        #expect(plakat(karte) == nil)

        await karten.load(karte, store: speicher)
        #expect(plakat(karte) == Self.tmdb)
    }

    /// Nach Ablauf der Fehlerfrist gilt das TMDB-Bild im Speicher wieder; der gezeigte Ersatz bleibt trotzdem stehen.
    @Test func theProviderReplacementSurvivesTheEndOfTheFailureWindow() async {
        let uhr = Uhr()
        let speicher = speicher(uhr: uhr)
        let karte = film()
        await speicher.loadIfNeeded(for: karte)
        await karten.hold([karte], store: speicher) { true }
        #expect(plakat(karte) == Self.tmdb)

        karten.posterFailed(Self.tmdb, kind: .transient, for: karte, store: speicher)
        #expect(plakat(karte) == Self.cover)

        uhr.jetzt += .seconds(24 * 60 * 60)
        #expect(speicher.posterURL(for: karte) == Self.tmdb, "Der Speicher würde es wieder melden.")
        await karten.load(karte, store: speicher)
        #expect(plakat(karte) == Self.cover)
    }

    /// Sind alle Bilder tot, bleibt die Stelle leer, bis eines wieder gilt. Dann übernimmt die Karte es fest.
    @Test func anEmptySpotIsRefilledWhenAnImageBecomesAvailableAgain() async {
        let uhr = Uhr()
        let speicher = speicher(uhr: uhr)
        let karte = film(cover: nil)
        await speicher.loadIfNeeded(for: karte)
        await karten.hold([karte], store: speicher) { true }
        karten.posterFailed(Self.tmdb, kind: .transient, for: karte, store: speicher)
        #expect(plakat(karte) == nil)
        let vorher = karten.loadIdentity(for: karte, store: speicher)

        uhr.jetzt += .seconds(24 * 60 * 60)
        #expect(karten.loadIdentity(for: karte, store: speicher) != vorher, "Die Karte schlägt erneut nach.")
        await karten.load(karte, store: speicher)
        #expect(plakat(karte) == Self.tmdb)
    }

    /// Überlebt eine Karte den Neubeginn, gilt ihre Meldung für das Bild, das sie gerade zeigt: Sie lädt es nicht erneut.
    @Test func aFailureReportFromASurvivingCardStillBringsTheReplacement() async {
        let karte = film()
        await speicher.loadIfNeeded(for: karte)
        await karten.hold([karte], store: speicher) { true }
        karten.reset()
        await karten.hold([karte], store: speicher) { true }
        #expect(plakat(karte) == Self.tmdb)

        karten.posterFailed(Self.tmdb, kind: .definitive, for: karte, store: speicher)

        #expect(plakat(karte) == Self.cover)
    }

    /// Kommt die Meldung, bevor die Seite wieder vorgemerkt ist, beginnt die Karte gleich mit dem Ersatz.
    @Test func aFailureReportedBetweenTwoRunsIsKnownToTheNextPage() async {
        let karte = film()
        await speicher.loadIfNeeded(for: karte)
        await karten.hold([karte], store: speicher) { true }
        karten.reset()
        karten.posterFailed(Self.tmdb, kind: .definitive, for: karte, store: speicher)
        await karten.hold([karte], store: speicher) { true }

        #expect(plakat(karte) == Self.cover)
    }

    @Test func aFailureReportForAnImageNoLongerShownChangesNothing() async {
        let karte = film()
        await karten.hold([karte], store: speicher) { true }
        karten.posterFailed(Self.tmdb, kind: .definitive, for: karte, store: speicher)
        #expect(plakat(karte) == Self.cover)

        karten.reset()
        karten.posterFailed(Self.cover, kind: .definitive, for: karte, store: speicher)
        #expect(karten[karte.id] == nil, "Eine Meldung aus dem alten Lauf legt keine Karte an.")
    }

    @Test func twoVersionsOfOneTitleKeepTheirOwnPosters() async {
        let erste = film()
        let zweite = film(cover: "https://anbieter.example/zweites.png", fassung: "b")
        await karten.hold([erste, zweite], store: speicher) { true }
        await karten.load(erste, store: speicher)
        await karten.load(zweite, store: speicher)

        #expect(plakat(erste) == Self.cover)
        #expect(plakat(zweite) == "https://anbieter.example/zweites.png")
    }

    // MARK: - Verzeichnisserien

    @Test func aDirectorySeriesNeverShowsTheEpisodeStillBeforeItsPoster() async {
        let karte = serie()
        await karten.hold([karte], store: speicher) { true }
        #expect(plakat(karte) == nil, "Kein Folgenbild, das gleich ersetzt würde.")

        await karten.load(karte, store: speicher)

        #expect(plakat(karte) == Self.tmdb)
    }

    @Test func aDirectorySeriesWithoutAMatchShowsTheEpisodeStillAfterTheLookup() async {
        let karte = serie("Unbekannte Reihe")
        await karten.hold([karte], store: speicher) { true }
        await karten.load(karte, store: speicher)

        #expect(plakat(karte) == Self.folgenbild)
    }

    /// Das gezeigte Folgenbild bleibt, auch wenn ein anderer Bildschirm denselben Titel später findet.
    @Test func theShownEpisodeStillSurvivesAMatchFoundElsewhere() async throws {
        let karte = serie("Spaete Serie")
        await karten.hold([karte], store: speicher) { true }
        await karten.load(karte, store: speicher)
        #expect(plakat(karte) == Self.folgenbild)

        netz.add(.init(77, "Spaete Serie", file: "tmdb.jpg", type: .tv))
        let spaeter = Date().addingTimeInterval(400 * 24 * 60 * 60)
        let kennung = try #require(EnrichmentIdentity(title: "Spaete Serie", mediaType: .tv))
        _ = await speicher.loader.cardMatch(kennung, now: spaeter)
        await speicher.hydrateFromCache([kennung])
        #expect(speicher.posterURL(seriesTitle: "Spaete Serie") == Self.tmdb)

        #expect(plakat(karte) == Self.folgenbild)
    }

    // MARK: - Ablauf

    /// Der Nachschlag eines ersetzten Laufs kommt zurück, ohne abgebrochen zu sein, und trifft auf dieselbe Karte.
    @Test func aLookupFromAReplacedRunWritesNothing() async {
        let karte = film(cover: nil, rating: nil)
        await karten.hold([karte], store: speicher) { true }
        let tor = Tor()
        netz.onRequest { _ in await tor.warte() }
        let alterLauf = Task { await karten.load(karte, store: speicher) }
        await tor.erreicht()

        karten.reset()
        await karten.hold([karte], store: speicher) { true }
        await tor.oeffne()
        await alterLauf.value

        #expect(speicher.posterURL(for: karte) == Self.tmdb, "Der Treffer gehört dem Titel und bleibt im Speicher.")
        #expect(karten[karte.id] == CardFace(), "Die Karte des neuen Laufs füllt ihr eigener Nachschlag.")
        await karten.load(karte, store: speicher)
        #expect(plakat(karte) == Self.tmdb)
    }

    @Test func anOutdatedPageIsNotHeld() async {
        let karte = film()
        await karten.hold([karte], store: speicher) { false }
        #expect(karten[karte.id] == nil)
    }

    @Test func aCancelledLookupSettlesNothing() async {
        let karte = serie()
        await karten.hold([karte], store: speicher) { true }
        let lauf = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await karten.load(karte, store: speicher)
        }
        await lauf.value

        #expect(karten[karte.id] == CardFace())
    }

    // MARK: - Favoriten, Suche und Übersicht: Karte mit eigener Kennung

    @Test func aPrebuiltCardShowsOnlyTheHeldPoster() async {
        let film = film()
        let eintrag = FavoritesContent.FavoriteGridEntry.channel(film)
        let fertig = CatalogItemMapping.catalogItem(for: film, sourceName: "Quelle", posterURL: nil)
        #expect(karten.item(fertig, id: eintrag.id).posterURLString == nil, "Vor dem Vormerken ohne Bild.")

        await karten.hold([eintrag], store: speicher) { true }
        await karten.load(eintrag, store: speicher)

        #expect(karten.item(fertig, id: eintrag.id).posterURLString == Self.cover)
        #expect(speicher.posterURL(for: film) == Self.tmdb)
    }

    @Test func aCardThatLeftTheListStartsFreshWhenItReturns() async {
        let (bleibt, geht) = (film(), film(fassung: "b"))
        await karten.hold([bleibt, geht], store: speicher) { true }
        await speicher.loadIfNeeded(for: geht)

        karten.forget(allExcept: [bleibt.id])
        await karten.hold([bleibt, geht], store: speicher) { true }

        #expect(plakat(bleibt) == Self.cover)
        #expect(plakat(geht) == Self.tmdb)
    }

    /// Suche: Dieselbe Karte steht auch in der neuen Trefferliste, der Haltespeicher läuft weiter. Die Antwort eines
    /// überholten Laufs, der nicht abgebrochen wurde, schreibt trotzdem nicht.
    @Test func aLookupForAReplacedListWritesNothing() async {
        let karte = film(cover: nil, rating: nil)
        await karten.hold([karte], store: speicher) { true }
        let tor = Tor()
        netz.onRequest { _ in await tor.warte() }
        var liste = 1
        let alterLauf = Task { await karten.load(karte, store: speicher) { liste == 1 } }
        await tor.erreicht()

        liste = 2
        await tor.oeffne()
        await alterLauf.value
        #expect(karten[karte.id] == CardFace())

        await karten.load(karte, store: speicher) { liste == 2 }
        #expect(plakat(karte) == Self.tmdb)
    }

    /// Ein weiterer Bildausfall startet den Nachschlag erneut, ein gefüllter Wert nicht.
    @Test func onlyAnImageFailureRestartsTheLookupOfAShownCard() async {
        let karte = film()
        await karten.hold([karte], store: speicher) { true }
        let gezeigt = karten.loadIdentity(for: karte, store: speicher)
        await karten.load(karte, store: speicher)
        #expect(karten.loadIdentity(for: karte, store: speicher) == gezeigt)

        karten.posterFailed(Self.cover, kind: .definitive, for: karte, store: speicher)
        #expect(karten.loadIdentity(for: karte, store: speicher) != gezeigt)
        #expect(plakat(karte) == Self.tmdb)
    }
}

@MainActor private final class Uhr { var jetzt = ContinuousClock().now }

/// Hält eine Netzantwort zurück, bis der Test sie freigibt.
private actor Tor {
    private var offen = false
    private var wartende: [CheckedContinuation<Void, Never>] = []
    private var beobachter: [CheckedContinuation<Void, Never>] = []
    private var angekommen = false

    func warte() async {
        angekommen = true
        beobachter.forEach { $0.resume() }
        beobachter = []
        if !offen { await withCheckedContinuation { wartende.append($0) } }
    }

    func erreicht() async {
        if !angekommen { await withCheckedContinuation { beobachter.append($0) } }
    }

    func oeffne() {
        offen = true
        wartende.forEach { $0.resume() }
        wartende = []
    }
}
