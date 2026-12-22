import Foundation
import Testing
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import IPTVTopShelf
@testable import IPTVPlayer_iOS

/// B-747: Der zweite Poster-Weg, **vollstaendig durchlaufen**.
///
/// Die Abbildungs-Tests belegen nur, was mit einer bereits gelieferten Adresse passiert. Hier
/// laeuft der Weg, an dem der Gerätefehler hing: Ein Kanal MIT Anbieter-Cover wird trotzdem beim
/// Nachschlag aufgeloest, landet im Speicher und kommt als Eintrag in der fertigen Datei an. Seit
/// B-902 PR 4a ist der Nachschlag TMDB (`TMDBHostedFake`). Der Speicher selbst ist seit B-868 ungenutzt
/// (der Publisher liest das Kartenbild). Seit B-902 PR 8 ist seine Vorgabe-Policy `.standard` (alles offen);
/// die Tests speisen ihre Policy ausdrücklich ein.
@Suite struct StagePosterStoreHostedTests {
    private static func backroomsFake() -> TMDBHostedFake {
        TMDBHostedFake(.init(42, "Backrooms", file: "backrooms.jpg", year: 2024))
    }

    @MainActor
    private func store(netz: TMDBHostedFake = StagePosterStoreHostedTests.backroomsFake()) throws -> StagePosterStore {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        return StagePosterStore(
            loader: netz.makeLoader(container: container),
            policy: { EnrichmentPolicy(enrichmentEnabled: true) }
        )
    }

    private func kanal(_ streamID: String, titel: String = "Backrooms", cover: String?) -> CachedChannel {
        CachedChannel(streamID: streamID, name: titel, logoURL: cover, kind: .vod, sourceID: UUID())
    }

    /// **Der Kern des Gerätefehlers.** Trotz Anbieter-Cover kommt ein TMDB-Poster heraus — und
    /// zwar eines, aus dem sich ein Bühnen-Bildverweis bilden lässt (seit B-868 ohne Host-Prüfung:
    /// die Datei trägt nur noch den Hash der Adresse).
    @Test @MainActor func aChannelWithAProviderCoverStillGetsATMDBPoster() async throws {
        let speicher = try store()
        let mitCover = kanal("42", cover: "https://anbieter.example/cover.png")

        #expect(speicher.posterURL(for: mitCover) == nil, "Vorbedingung: noch nichts geholt.")
        await speicher.loadIfNeeded(continueChannels: [mitCover], discoverChannels: [])

        let treffer = try #require(speicher.posterURL(for: mitCover))
        #expect(treffer.hasPrefix("https://\(TMDBClient.imageHost)/"), "kam zurueck: \(treffer)")
        let url = try #require(URL(string: treffer))
        let eintrag = TopShelfStageEntry(
            section: .discover, title: "X",
            imageFile: try #require(TopShelfImageFile(name: TopShelfImageFile.name(for: url))),
            progress: nil,
            link: try #require(TopShelfDeepLink(kind: .vod, sourceID: UUID(), streamID: "42"))
        )
        #expect(eintrag != nil, "Zum Poster muss sich ein Bühnen-Eintrag bilden lassen.")
    }

    /// **Der Verhungerungs-Fall.** Die Weiterschauen-Reihe traegt bis zu 40 Karten;
    /// frueher schnitt ein gemeinsamer Deckel von 18 den Entdecken-Abschnitt komplett ab.
    ///
    /// **Die Attrappe antwortet mit dem gesuchten Titel.** Seit B-809 zählt nur ein titelgleicher
    /// Treffer; eine feste Antwort passte zu keinem der 48 Kanäle hier, und der Test
    /// schlug seitdem fehl, ohne dass die Kontingente je erreicht wurden.
    @Test @MainActor func discoverStillGetsItsShareBesideAFullContinueRail() async throws {
        let speicher = try store(netz: TMDBHostedFake(answeringEveryTitleWith: "poster.jpg"))
        let weiterschauen = (1...40).map { kanal("c\($0)", titel: "Weiter \($0)", cover: "https://anbieter.example/c.png") }
        let entdecken = (1...8).map { kanal("d\($0)", titel: "Entdecke \($0)", cover: nil) }

        await speicher.loadIfNeeded(continueChannels: weiterschauen, discoverChannels: entdecken)

        // Jeder der acht Entdecken-Kandidaten hat seine Chance bekommen.
        for kandidat in entdecken {
            #expect(speicher.posterURL(for: kandidat) != nil, "ohne Poster: \(kandidat.name)")
        }
        // Und Weiterschauen bleibt bei dem, was die Datei aufnimmt — kein Abruf ins Leere.
        let versorgt = weiterschauen.filter { speicher.posterURL(for: $0) != nil }
        #expect(versorgt.count == TopShelfStageFile.maxContinueEntries)
    }

    /// **Der ueberholte Lauf**. Ein Abbruch beendet keine bereits
    /// laufende Funktion, und der Lader kann eine abgebrochene Anfrage noch mit einem Ergebnis
    /// beenden. Ohne die Riegel legte der alte Lauf es ab und der Schreiber setzte einen
    /// ueberholten Stand ueber den frischen.
    ///
    /// Der Test steuert die Zeit selbst, statt auf ein Rennen zu hoffen: Die Attrappe haelt an,
    /// bis der Test sie freigibt — dazwischen wird abgebrochen.
    @Test @MainActor func aCancelledRunDropsItsResultInsteadOfStoringIt() async throws {
        let tor = Tor()
        let netz = Self.backroomsFake()
        netz.onRequest { _ in
            await tor.melden()
            await tor.warten()
        }
        let speicher = try store(netz: netz)
        let kanal = kanal("42", cover: "https://anbieter.example/cover.png")

        let lauf = Task { @MainActor in
            await speicher.loadIfNeeded(continueChannels: [kanal], discoverChannels: [])
        }
        // Erst wenn die Anfrage wirklich drin haengt, ist der Abbruch aussagekraeftig.
        await tor.aufAnkunftWarten()
        lauf.cancel()
        await tor.freigeben()
        await lauf.value

        #expect(
            speicher.posterURL(for: kanal) == nil,
            "Ein Ergebnis, das niemand mehr braucht, darf nicht abgelegt werden."
        )
    }

    /// Kleines Tor: Die Anfrage meldet ihre Ankunft und wartet, bis der Test sie freigibt.
    private actor Tor {
        private var angekommen: CheckedContinuation<Void, Never>?
        private var istAngekommen = false
        private var freigabe: CheckedContinuation<Void, Never>?
        private var istFrei = false

        func melden() {
            istAngekommen = true
            angekommen?.resume()
            angekommen = nil
        }

        func aufAnkunftWarten() async {
            guard !istAngekommen else { return }
            await withCheckedContinuation { angekommen = $0 }
        }

        func warten() async {
            guard !istFrei else { return }
            await withCheckedContinuation { freigabe = $0 }
        }

        func freigeben() {
            istFrei = true
            freigabe?.resume()
            freigabe = nil
        }
    }

    /// Zwei gleichnamige Titel mit verschiedenen Anbieter-Kennungen bekommen auf
    /// der Bühne (und damit im Top Shelf) je ihr eigenes Plakat — nicht das des Zwillings.
    @Test @MainActor func namesakesGetTheirOwnStagePosters() async throws {
        let speicher = try store(netz: TMDBHostedFake(
            .init(1, "Der Zwilling", file: "p1.jpg"),
            .init(2, "Der Zwilling", file: "p2.jpg")
        ))
        let erster = CachedChannel(
            streamID: "z1", name: "Der Zwilling", kind: .vod, sourceID: UUID(), providerTMDBID: 1
        )
        let zweiter = CachedChannel(
            streamID: "z2", name: "Der Zwilling", kind: .vod, sourceID: UUID(), providerTMDBID: 2
        )

        await speicher.loadIfNeeded(continueChannels: [erster, zweiter], discoverChannels: [])

        #expect(speicher.posterURL(for: erster)?.contains("p1.jpg") == true)
        #expect(speicher.posterURL(for: zweiter)?.contains("p2.jpg") == true)
    }

    /// Ist die Anreicherung aus, passiert hier nichts — die Buehne bleibt dann eben leer.
    @Test @MainActor func nothingHappensWhenEnrichmentIsOff() async throws {
        let netz = Self.backroomsFake()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let speicher = StagePosterStore(
            loader: netz.makeLoader(container: container),
            policy: { EnrichmentPolicy(enrichmentEnabled: false) }
        )
        let kanal = kanal("42", cover: nil)
        await speicher.loadIfNeeded(continueChannels: [kanal], discoverChannels: [])
        #expect(speicher.posterURL(for: kanal) == nil)
        #expect(netz.requestCount == 0)
    }

    /// **B-824, F4: Injektionsfall des ungenutzten `StagePosterStore`.** Bei geschlossener, eingespeister
    /// Policy (die Vorgabe ist seit B-902 PR 8 `.standard`, alles offen) liegt eine TMDB-Zeile gefüllt im Bestand — dieser Speicher holt und zeigt dann
    /// nichts (die Bühne selbst liest seit PR 4b das Kartenbild), und die Datei wird **ohne Einträge geschrieben** (nicht
    /// weggelassen), damit Einträge aus der Zeit davor nicht bis zum Ablauf stehen bleiben. Das Top Shelf
    /// fällt dann auf sein statisches Bild zurück.
    @Test @MainActor func withTheGateClosedTheStageFileIsWrittenWithoutEntries() async throws {
        let netz = Self.backroomsFake()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let bestand = TMDBTitleStore.make(modelContainer: container)
        try await bestand.store(
            TMDBTitleDetails(
                tmdbID: 42, mediaType: .movie, posterURL: "https://image.tmdb.org/t/p/w500/b.jpg",
                matchedTitle: "Backrooms", hasFullDetails: true,
                artworkLanguage: MetadataContentLanguage.current.rawValue
            ),
            searchKey: try #require(EnrichmentIdentity(title: "Backrooms", mediaType: .movie)).searchKey
        )
        let speicher = StagePosterStore(
            loader: netz.makeLoader(container: container, store: bestand),
            policy: { EnrichmentPolicy(enrichmentEnabled: false) }
        )
        let karte = kanal("42", cover: nil)
        let home = HomeCard(
            id: "c42", target: .channel(karte),
            item: CatalogItem(
                title: "Backrooms", year: "", genre: "", kind: .film,
                gradientTop: .black, gradientBottom: .black
            )
        )

        await speicher.loadIfNeeded(continueChannels: [karte], discoverChannels: [karte])
        let datei = TopShelfStageMapping.file(
            continueCards: [home], discoverCards: [home], generatedAt: .now,
            imageFile: { karte in
                speicher.posterURL(for: TopShelfStageMapping.channel(for: karte)!)
                    .flatMap(URL.init(string:))
                    .flatMap { TopShelfImageFile(name: TopShelfImageFile.name(for: $0)) }
            }
        )
        let url = FileManager.default.temporaryDirectory
            .appending(path: "stage-\(UUID().uuidString)/stage.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try await TopShelfStageWriter(fileURL: url).write(datei)

        #expect(speicher.posterURL(for: karte) == nil)
        #expect(netz.requestCount == 0)
        let gelesen = try #require(TopShelfStageReader.read(from: url), "die Datei wird geschrieben")
        #expect(gelesen.entries.isEmpty)
    }
}
