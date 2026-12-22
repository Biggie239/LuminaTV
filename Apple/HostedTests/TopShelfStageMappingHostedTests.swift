import Foundation
import SwiftUI
import Testing
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import IPTVTopShelf
@testable import IPTVPlayer_iOS

/// B-747 PR 2 / B-868: Wahrheitstabelle der Abbildung Home-Karte → Bühnen-Eintrag (Fassung 2:
/// Bild-Verweise statt Adressen).
///
/// Lebt hier und nicht im Paket, weil die Abbildung `HomeCard` und `CachedChannel` aus der App
/// nutzt. Der Schreibvorgang selbst (`TopShelfStagePublisher`) läuft `#if os(tvOS)` und wird in
/// diesem iOS-Hosted-Ziel nicht kompiliert — dokumentierte Grenze, Muster
/// `TopShelfLinkRoutingHostedTests`. Was diese Tests zeigen, ist die Auswahl, nicht der
/// Dateizugriff.
@Suite struct TopShelfStageMappingHostedTests {
    private let quelle = UUID()
    private let bild = "https://anbieter.example/cover.jpg"
    private let datei = TopShelfImageFile(
        name: TopShelfImageFile.name(for: URL(string: "https://anbieter.example/cover.jpg")!)
    )!

    /// `logo` ist das Anbieter-Cover. Die Standardkarte trägt es gleich dem Kartenbild, damit die
    /// Auswahltests unabhängig vom Stand der Freischaltung dasselbe Bild sehen; wo beide auseinander
    /// gehen, steht es ausdrücklich im Test.
    private func kanal(
        _ streamID: String, kind: ChannelKind = .vod, quelle: UUID?, logo: String? = nil
    ) -> CachedChannel {
        CachedChannel(streamID: streamID, name: "Backrooms", logoURL: logo, kind: kind, sourceID: quelle)
    }

    private func karte(
        _ streamID: String,
        poster: String?,
        progress: Double? = nil,
        target: HomeCardTarget? = nil,
        quelleDerKarte: UUID? = nil
    ) -> HomeCard {
        let ziel = target ?? .channel(kanal(streamID, quelle: quelleDerKarte ?? quelle, logo: poster))
        return HomeCard(
            id: streamID,
            target: ziel,
            item: CatalogItem(
                title: "Backrooms",
                year: "",
                genre: "",
                kind: .film,
                gradientTop: .black,
                gradientBottom: .black,
                watchProgress: progress,
                posterURLString: poster
            )
        )
    }

    // MARK: - Was hereinkommt

    @Test func aChannelCardWithAnImageFileBecomesAnEntry() throws {
        let eintrag = try #require(
            TopShelfStageMapping.entry(
                from: karte("42", poster: bild, progress: 0.4), section: .continueWatching, imageFile: datei
            )
        )
        #expect(eintrag.title == "Backrooms")
        #expect(eintrag.progress == 0.4)
        #expect(eintrag.imageFile == datei)
        #expect(eintrag.link == TopShelfDeepLink(kind: .vod, sourceID: quelle, streamID: "42"))
    }

    /// Entdecken traegt keinen Fortschritt, auch wenn die Karte einen mitbringt.
    @Test func aDiscoverEntryNeverCarriesProgress() throws {
        let eintrag = try #require(
            TopShelfStageMapping.entry(
                from: karte("42", poster: bild, progress: 0.4), section: .discover, imageFile: datei
            )
        )
        #expect(eintrag.progress == nil)
    }

    // MARK: - Was draussen bleibt

    /// **Das Bild der Karte ist die Quelle** (B-868): Bei einem Anbieter mit eigenen Covern ist das
    /// dessen Cover — früher blieb die Bühne dann leer, weil nur TheTVDB-Adressen zugelassen waren.
    /// Die Adresse landet nicht in der Datei, nur der Verweis auf die lokal abgelegte Kopie.
    @Test func theCardsOwnPosterIsTheImageSource() {
        let mitAnbieterCover = karte("42", poster: "https://anbieter.example/cover.png", progress: 0.4)
        #expect(
            TopShelfStageMapping.imageSource(for: mitAnbieterCover, policy: .standard)?.absoluteString
                == "https://anbieter.example/cover.png"
        )
        let mitTheTVDB = karte("43", poster: "https://artworks.thetvdb.com/banners/p.jpg")
        #expect(TopShelfStageMapping.imageSource(for: mitTheTVDB, policy: .standard) != nil)
    }

    /// **Injektionsfall: bei eingespeister geschlossener Freischaltung nur das Anbieter-Cover** (B-902
    /// PR 4a; seit PR 4b ist die Vorgabe offen, siehe `theDefaultPolicyRequestsTheCardsTMDBPoster`).
    /// Kartenbild und Anbieter-Cover sind hier bewusst verschieden, geprüft wird die tatsächlich
    /// angeforderte Adresse.
    @Test func anInjectedClosedGateRequestsTheProviderCoverNotTheCardsTMDBPoster() {
        let anbieter = "https://anbieter.example/cover.png"
        let tmdb = "https://image.tmdb.org/t/p/w500/plakat.jpg"
        let zu = EnrichmentPolicy(enrichmentEnabled: false)
        let weiter = karte(
            "42", poster: tmdb, progress: 0.4,
            target: .channel(kanal("42", quelle: quelle, logo: anbieter))
        )
        let entdecken = karte("43", poster: tmdb, target: .channel(kanal("43", quelle: quelle, logo: anbieter)))
        let anfragen = TopShelfStageMapping.imageRequests(
            continueCards: [weiter], discoverCards: [entdecken], policy: zu
        )
        #expect(anfragen.map(\.source.absoluteString) == [anbieter, anbieter])

        // Offen: das Kartenbild.
        let offen = TopShelfStageMapping.imageRequests(
            continueCards: [weiter], discoverCards: [entdecken], policy: .standard
        )
        #expect(offen.map(\.source.absoluteString) == [tmdb, tmdb])

        // Ohne Anbieter-Cover bleibt die Karte bei geschlossener Freischaltung draußen — kein
        // Rückgriff auf das TMDB-Plakat.
        let ohneCover = karte("44", poster: tmdb, target: .channel(kanal("44", quelle: quelle)))
        #expect(TopShelfStageMapping.imageSource(for: ohneCover, policy: zu) == nil)
        #expect(TopShelfStageMapping.entry(
            from: ohneCover, section: .discover, imageFile: datei, policy: zu
        ) == nil)
    }

    /// **B-902 PR 4b:** Ohne ausdrückliche Policy gilt `EnrichmentPolicy.standard` — die Bühne fragt das
    /// Kartenbild an (TMDB vor Anbieter, nach Güte), nicht das Anbieter-Cover. Die Datei trägt davon
    /// nur den Verweis auf die lokale Kopie, nie die Adresse (I1/I2′).
    @Test func theDefaultPolicyRequestsTheCardsTMDBPoster() throws {
        let anbieter = "https://anbieter.example/cover.png"
        let tmdb = "https://image.tmdb.org/t/p/w500/plakat.jpg"
        let weiter = karte("42", poster: tmdb, progress: 0.4, target: .channel(kanal("42", quelle: quelle, logo: anbieter)))
        let entdecken = karte("43", poster: tmdb, target: .channel(kanal("43", quelle: quelle, logo: anbieter)))

        let anfragen = TopShelfStageMapping.imageRequests(continueCards: [weiter], discoverCards: [entdecken])
        #expect(anfragen.map(\.source.absoluteString) == [tmdb, tmdb])

        let eintrag = try #require(TopShelfStageMapping.entry(from: weiter, section: .continueWatching, imageFile: datei))
        #expect(eintrag.imageFile == datei)
    }

    /// Ohne Bilddatei (Laden gescheitert, nicht dekodierbar) fällt der Eintrag weg.
    @Test func aCardWithoutAnImageFileIsLeftOut() {
        #expect(TopShelfStageMapping.entry(
            from: karte("42", poster: bild, progress: 0.4), section: .continueWatching, imageFile: nil
        ) == nil)
    }

    /// Ohne parsebare Bildadresse gibt es nichts zu laden und keinen Eintrag — auch dann nicht,
    /// wenn irgendeine Bilddatei hereingereicht würde.
    @Test func aCardWithoutAUsablePosterIsLeftOut() {
        for poster in [nil, ""] as [String?] {
            let ohneBild = karte("42", poster: poster, progress: 0.4)
            #expect(TopShelfStageMapping.imageSource(for: ohneBild) == nil, "Quelle: \(poster ?? "nil")")
            #expect(TopShelfStageMapping.entry(
                from: ohneBild, section: .continueWatching, imageFile: datei
            ) == nil, "durchgelassen: \(poster ?? "nil")")
        }
    }

    /// **Live-Karten stehen nie auf der Bühne** (Plan R2): Sie tragen Senderlogos statt Plakate.
    /// Der Riegel saß bis B-868 in `StagePosterStore`, den der Publisher nicht mehr aufruft.
    @Test func aLiveCardIsLeftOut() {
        let live = karte(
            "7", poster: bild, progress: 0.4,
            target: .channel(kanal("7", kind: .live, quelle: quelle))
        )
        #expect(TopShelfStageMapping.imageSource(for: live) == nil)
        #expect(TopShelfStageMapping.entry(from: live, section: .continueWatching, imageFile: datei) == nil)
        #expect(TopShelfStageMapping.entry(from: live, section: .discover, imageFile: datei) == nil)
    }

    /// **Prüft `RailArtworkStore`, nicht die Bühne** (B-868): Die Karte trägt das Bild, das
    /// `RailArtworkStore` ihr zuweist — und genau dieses Bild (`posterURLString`) ist die Quelle des
    /// Bühnenbilds. Der frühere zweite Poster-Weg (`StagePosterStore`) wird vom Publisher nicht mehr
    /// aufgerufen; er steht ungenutzt im Code.
    ///
    /// **Seit B-902 (F4) gilt der Riegel am Anbieter-Cover nicht mehr:** Jede Karte bekommt einen
    /// Nachschlag-Schlüssel und lädt ihren TMDB-Treffer; welches Bild sie zeigt, entscheidet die Güte
    /// der Zuordnung (`CardArtworkHostedTests`, `PosterFallbackChainHostedTests`).
    @Test @MainActor func everyCardGetsALookupKeyEvenWithAProviderCover() throws {
        let store = try RailArtworkStore(
            // Der Test schlaegt nie wirklich nach — er prueft nur die Schluesselregel.
            loader: TMDBHostedFake().makeLoader(container: ModelContainerFactory.makeInMemoryContainer()),
            // Ausdruecklich eingeschaltet, damit der Test nicht still durchlaeuft, nur weil
            // die Anreicherung ohnehin aus waere.
            policy: { EnrichmentPolicy(enrichmentEnabled: true) }
        )
        let mitCover = CachedChannel(
            streamID: "42", name: "Backrooms", logoURL: "https://anbieter.example/cover.png",
            kind: .vod, sourceID: quelle
        )
        #expect(store.displayKey(for: mitCover) != nil, "Auch mit Anbieter-Cover (F4).")

        let ohneCover = CachedChannel(streamID: "43", name: "Backrooms", kind: .vod, sourceID: quelle)
        #expect(store.displayKey(for: ohneCover) != nil, "Ohne Cover ebenso.")

        let live = CachedChannel(streamID: "44", name: "Sender", kind: .live, sourceID: quelle)
        #expect(store.displayKey(for: live) == nil, "Live-Kanäle bekommen keinen.")
    }

    /// Ein Ziel, das die Aufloesung nicht im Kanal-Cache findet, ergaebe eine Kachel, die beim
    /// Klick nichts tut. M3U-Episoden sind ausserdem bewusst nicht Teil von V1.
    @Test func targetsWithoutAChannelAreLeftOut() {
        let fortschritt = WatchProgress(streamID: "42", sourceID: quelle, kind: .series)
        #expect(TopShelfStageMapping.entry(
            from: karte("42", poster: bild, progress: 0.4, target: .episode(fortschritt)),
            section: .continueWatching, imageFile: datei
        ) == nil)

        let verzeichnis = CachedSeriesSnapshot(
            sourceID: quelle, groupTitle: nil, seriesKey: "k",
            displayTitle: "Backrooms", logoURL: nil, episodeCount: 3
        )
        #expect(TopShelfStageMapping.entry(
            from: karte("42", poster: bild, progress: 0.4, target: .series(verzeichnis)),
            section: .continueWatching, imageFile: datei
        ) == nil)
    }

    /// Ein Kanal ohne Quelle laesst sich nicht aufloesen — die Aufloesung sucht in genau EINER
    /// sichtbaren Quelle (Regel 6).
    @Test func aChannelWithoutASourceIsLeftOut() {
        let ohneQuelle = HomeCard(
            id: "42",
            target: .channel(CachedChannel(streamID: "42", name: "X", kind: .vod, sourceID: nil)),
            item: CatalogItem(
                title: "X", year: "", genre: "", kind: .film,
                gradientTop: .black, gradientBottom: .black,
                watchProgress: 0.4, posterURLString: bild
            )
        )
        #expect(TopShelfStageMapping.entry(from: ohneQuelle, section: .continueWatching, imageFile: datei) == nil)
    }

    /// Fertig geschaut und nie begonnen gehoeren nicht auf die Buehne — der Eintragstyp lehnt
    /// sie ab, die Abbildung muss das nicht noch einmal wissen.
    @Test func finishedAndUnstartedCardsAreLeftOut() {
        for wert in [0.0, 1.0] {
            #expect(TopShelfStageMapping.entry(
                from: karte("42", poster: bild, progress: wert), section: .continueWatching, imageFile: datei
            ) == nil, "durchgelassen: \(wert)")
        }
    }

    // MARK: - Die fertige Datei

    @Test func continueComesFirstAndCapsApply() {
        let weiterschauen = (1...15).map { karte("c\($0)", poster: bild, progress: 0.4) }
        let entdecken = (1...15).map { karte("d\($0)", poster: bild) }
        let datei = TopShelfStageMapping.file(
            continueCards: weiterschauen, discoverCards: entdecken, generatedAt: .now,
            imageFile: { _ in self.datei }
        )
        #expect(datei.entries(in: .continueWatching).count == TopShelfStageFile.maxContinueEntries)
        #expect(datei.entries(in: .discover).count == TopShelfStageFile.maxDiscoverEntries)
        #expect(datei.entries.first?.link.streamID == "c1")
    }

    /// Keine Quelle, nichts angefangen: eine leere Buehne, keine halbe.
    @Test func withoutAnyUsableCardTheStageIsEmpty() {
        let datei = TopShelfStageMapping.file(
            continueCards: [karte("42", poster: nil, progress: 0.4)],
            discoverCards: [],
            generatedAt: .now,
            imageFile: { _ in nil }
        )
        #expect(datei.isEmpty)
    }

    // MARK: - Welche Bilder besorgt werden

    /// Weiterschauen gewinnt bei Dubletten, jede Karte höchstens einmal, Reihenfolge bleibt.
    @Test func duplicatesAreLoadedOnceAndContinueWins() {
        let anfragen = TopShelfStageMapping.imageRequests(
            continueCards: [karte("1", poster: bild, progress: 0.4), karte("2", poster: bild, progress: 0.4)],
            discoverCards: [karte("2", poster: bild), karte("3", poster: bild)]
        )
        #expect(anfragen.map(\.link.streamID) == ["1", "2", "3"])
    }

    /// Die Kontingente der Datei gelten VOR dem Laden, getrennt je Abschnitt: Eine lange
    /// Weiterschauen-Reihe lässt Entdecken nicht verhungern, und es wird nie mehr geholt, als
    /// die Datei aufnimmt (10 + 8).
    @Test func requestsAreCappedPerSection() {
        let weiterschauen = (1...40).map { karte("c\($0)", poster: bild, progress: 0.4) }
        let entdecken = (1...40).map { karte("d\($0)", poster: bild) }
        let anfragen = TopShelfStageMapping.imageRequests(
            continueCards: weiterschauen, discoverCards: entdecken
        )
        #expect(anfragen.count == TopShelfStageFile.maxContinueEntries + TopShelfStageFile.maxDiscoverEntries)
        #expect(anfragen.first?.link.streamID == "c1")
        #expect(anfragen.last?.link.streamID == "d8")
    }

    /// Nicht bühnentaugliche Karten (Live, ohne Bild, ohne Ziel) verbrauchen kein Kontingent.
    @Test func unsuitableCardsDoNotUseUpTheQuota() {
        let live = karte("l", poster: bild, target: .channel(kanal("l", kind: .live, quelle: quelle)))
        let anfragen = TopShelfStageMapping.imageRequests(
            continueCards: [live, karte("x", poster: nil, progress: 0.4), karte("1", poster: bild, progress: 0.4)],
            discoverCards: []
        )
        #expect(anfragen.map(\.link.streamID) == ["1"])
        #expect(anfragen.first?.source.absoluteString == bild)
    }
}
