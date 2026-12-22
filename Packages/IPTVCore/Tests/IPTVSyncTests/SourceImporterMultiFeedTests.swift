import Testing
import Foundation
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-600 PR 3 — mehrere EPG-Adressen im Playlist-Kopf, auf Importer-Ebene: das Aufspalten der
/// Kandidatenliste (scheme-boundary-aware, Deckel auf die ersten fünf gültigen) und die
/// Teilausfall-Semantik („mit den erreichbaren umschwenken"; scheitern alle, bleibt der alte Stand).
@Suite struct SourceImporterMultiFeedTests {
    private static let playlistURL = "https://provider.example/playlist.m3u"
    private static let guideURL1 = "https://guide.example/one.xml"
    private static let guideURL2 = "https://guide.example/two.xml"

    // Bewusst weit in der Zukunft: Diese Mehr-Feed-Tests prüfen nicht die B-788-Aufbewahrung.
    private static let sampleXMLTV1 = """
    <tv>
      <programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="das.de">
        <title>Aus Feed Eins</title>
      </programme>
    </tv>
    """
    private static let sampleXMLTV2 = """
    <tv>
      <programme start="20990701130000 +0200" stop="20990701140000 +0200" channel="zdf.de">
        <title>Aus Feed Zwei</title>
      </programme>
    </tv>
    """

    private func makeSnapshot() -> SourceSnapshot {
        SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "M3U-Quelle",
            credentialRef: UUID(), createdAt: Date()
        )
    }

    /// Playlist mit ZWEI Guide-Adressen im Kopf; Transport routet je Adresse.
    private func makeImporter(
        cache: ChannelCacheRepository, source: SourceSnapshot,
        guide1: @escaping @Sendable () throws -> Data,
        guide2: @escaping @Sendable () throws -> Data
    ) throws -> SourceImporter {
        let playlist = """
        #EXTM3U url-tvg="\(Self.guideURL1),\(Self.guideURL2)"
        #EXTINF:-1 tvg-id="das.de",Das Erste
        http://host/stream/1.ts
        """
        let transport = HTTPTransport { url in
            switch url.absoluteString {
            case Self.guideURL1: return try guide1()
            case Self.guideURL2: return try guide2()
            default: return Data(playlist.utf8)
            }
        }
        let store = InMemoryCredentialStore()
        try store.save(
            credentialRef: try #require(source.credentialRef), secret: Data(Self.playlistURL.utf8)
        )
        return SourceImporter(transport: transport, store: store, cache: cache)
    }

    // MARK: - Kandidatenliste

    private func makeBareImporter() throws -> SourceImporter {
        SourceImporter(
            transport: HTTPTransport { _ in Data() }, store: InMemoryCredentialStore(),
            cache: ChannelCacheRepository.make(
                modelContainer: try ModelContainerFactory.makeInMemoryContainer()
            )
        )
    }

    @Test func aCommaListSplitsIntoItsAddresses() throws {
        let feeds = try makeBareImporter().epgFeedCandidates(
            from: "http://a.example/x.xml, https://b.example/y.xml", sourceID: UUID()
        )
        #expect(feeds.map(\.absoluteString) == ["http://a.example/x.xml", "https://b.example/y.xml"])
    }

    /// Das Komma ist ein legales Pfadzeichen (empirisch belegt im Plan): Eine EINZELNE Adresse mit
    /// Komma im Pfad darf nicht zerlegt werden — getrennt wird nur, wo eine neue Adresse beginnt.
    @Test func aCommaInsideASinglePathStaysOneAddress() throws {
        let feeds = try makeBareImporter().epgFeedCandidates(
            from: "http://a.example/guide,part2.xml", sourceID: UUID()
        )
        #expect(feeds.map(\.absoluteString) == ["http://a.example/guide,part2.xml"])
    }

    @Test func invalidCandidatesAreDroppedValidOnesKept() throws {
        let feeds = try makeBareImporter().epgFeedCandidates(
            from: "ftp://bad.example/x.xml,http://good.example/y.xml", sourceID: UUID()
        )
        #expect(feeds.map(\.absoluteString) == ["http://good.example/y.xml"])
    }

    /// Eine unbrauchbare Adresse ZWISCHEN zwei gültigen darf die
    /// vorangehende nicht verschlucken. Getrennt wird deshalb an JEDER Schema-Grenze — sonst klebte
    /// `ftp://…` als legales Pfad-Komma-Anhängsel an der ersten Adresse, die Validierung hielte das
    /// Gebilde für gültig, und ein erreichbarer Feed ginge an eine Unsinns-Adresse verloren.
    @Test func anUnsupportedCandidateBetweenTwoValidOnesLosesNeither() throws {
        let feeds = try makeBareImporter().epgFeedCandidates(
            from: "https://one.example/a.xml,ftp://bad.example/x.xml,https://two.example/b.xml",
            sourceID: UUID()
        )
        #expect(feeds.map(\.absoluteString) == ["https://one.example/a.xml", "https://two.example/b.xml"])
    }

    @Test func emptyAndNilHeadersYieldNoCandidates() throws {
        let importer = try makeBareImporter()
        #expect(importer.epgFeedCandidates(from: nil, sourceID: UUID()).isEmpty)
        #expect(importer.epgFeedCandidates(from: "   ", sourceID: UUID()).isEmpty)
    }

    /// Der Deckel zählt GÜLTIGE Adressen — er begrenzt echte Arbeit (Downloads), ungültige
    /// Kandidaten kosten nichts.
    @Test func theCapKeepsTheFirstFiveValidAddresses() throws {
        let six = (1...6).map { "http://feed\($0).example/g.xml" }.joined(separator: ",")
        let feeds = try makeBareImporter().epgFeedCandidates(from: six, sourceID: UUID())
        #expect(feeds.count == 5)
        #expect(feeds.last?.absoluteString == "http://feed5.example/g.xml")
    }

    // MARK: - Deckel-Log (T3)

    /// B-600 verlangt „kein stiller Deckel": Wird gedeckelt, muss die Protokollzeile entstehen
    /// (T3) und darf ausschließlich Zahlen tragen, nie eine Adresse (ADR 0002).
    @Test func logLineExistsWhenTheCapDropsCandidates() throws {
        let line = try #require(SourceImporter.epgFeedLogLine(
            sourceID: UUID(), candidateCount: 6, usedCount: 5, droppedCount: 1
        ))
        #expect(line.contains("candidates=6"))
        #expect(line.contains("valid=6"))
        #expect(line.contains("used=5"))
        #expect(line.contains("capped=true"))
        #expect(line.contains("http") == false)
        #expect(line.contains("://") == false)
    }

    /// Mehr als ein Kandidat, aber keiner verworfen → immer noch eine Protokollzeile (sichtbar,
    /// dass mehrere Adressen erkannt wurden), nur `capped=false`.
    @Test func logLineExistsForMultipleCandidatesEvenWithoutCapping() throws {
        let line = try #require(SourceImporter.epgFeedLogLine(
            sourceID: UUID(), candidateCount: 2, usedCount: 2, droppedCount: 0
        ))
        #expect(line.contains("capped=false"))
    }

    /// Ein einzelner Kandidat ohne Deckelung ist der unveränderte Alltagsfall — keine Zeile.
    @Test func noLogLineForASingleUncappedCandidate() {
        #expect(SourceImporter.epgFeedLogLine(
            sourceID: UUID(), candidateCount: 1, usedCount: 1, droppedCount: 0
        ) == nil)
    }

    // MARK: - Kopf-Deckel über den NEUEN Auflösungspfad (T1)

    /// T1 (Nachtrag zur Arbeitsliste PR 3): Die obigen Tests decken nur `epgFeedCandidates` direkt
    /// ab — seit `M3UEPGAddressResolution.resolve` über den Zweig entscheidet UND die Feed-Liste
    /// liefert (Punkt 2), muss derselbe Deckel auch über den vollen Importpfad greifen. Sechs
    /// gültige Kopf-Adressen → fünf geholte Feeds, Herkunft `header`.
    @Test func headerWithSixValidFeedsCapsAtFiveOverTheFullImportPath() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        let guideURLs = (1...6).map { "https://guide.example/feed\($0).xml" }
        let playlist = """
        #EXTM3U url-tvg="\(guideURLs.joined(separator: ","))"
        #EXTINF:-1 tvg-id="das.de",Das Erste
        http://host/stream/1.ts
        """
        let transport = HTTPTransport { url in
            if let index = guideURLs.firstIndex(of: url.absoluteString) {
                let stamp = String(format: "%02d", index)
                return Data("""
                <tv>
                  <programme start="2099070112\(stamp)00 +0200" stop="2099070113\(stamp)00 +0200" \
                channel="feed\(index + 1).de">
                    <title>Aus Feed \(index + 1)</title>
                  </programme>
                </tv>
                """.utf8)
            }
            return Data(playlist.utf8)
        }
        let store = InMemoryCredentialStore()
        try store.save(
            credentialRef: try #require(source.credentialRef), secret: Data(Self.playlistURL.utf8)
        )
        let importer = SourceImporter(transport: transport, store: store, cache: cache)

        let summary = try await importer.import(source)

        #expect(summary.programmeCount == 5)
        #expect(summary.partialFailures.isEmpty)
        let titles = try await cache.programmes(sourceID: source.id).map(\.title)
        #expect(titles.count == 5)
        #expect(titles.contains("Aus Feed 6") == false)
    }

    // MARK: - Teilausfall-Semantik

    /// Produktentscheid: Fällt ein Feed VOR dem Schreiben aus (Download), wird mit den erreichbaren
    /// umgeschwenkt — sichtbar als `.epg`-Teilfehler, aber nicht als „übersprungen", denn es wurden
    /// Daten importiert.
    @Test func aFailedDownloadOfOneFeedSwapsWithTheReachableOnes() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        struct Down: Error {}
        let importer = try makeImporter(
            cache: cache, source: source,
            guide1: { Data(Self.sampleXMLTV1.utf8) },
            guide2: { throw Down() }
        )

        let summary = try await importer.import(source)

        #expect(summary.programmeCount == 1)
        #expect(summary.partialFailures == [.epg])
        #expect(summary.epgSkipped == false)
        let titles = try await cache.programmes(sourceID: source.id).map(\.title)
        #expect(titles == ["Aus Feed Eins"])
    }

    /// Beide Feeds erreichbar → beide in einer Generation, kein Teilfehler.
    @Test func twoReachableFeedsImportCompletely() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        let importer = try makeImporter(
            cache: cache, source: source,
            guide1: { Data(Self.sampleXMLTV1.utf8) },
            guide2: { Data(Self.sampleXMLTV2.utf8) }
        )

        let summary = try await importer.import(source)

        #expect(summary.programmeCount == 2)
        #expect(summary.partialFailures.isEmpty)
        #expect(summary.epgSkipped == false)
    }

    /// Scheitern ALLE Feeds, ist das der bisherige Einzel-Fehlschlag: kein Umschwenk, der alte
    /// Programmführer bleibt vollständig stehen.
    @Test func whenAllFeedsFailTheOldGuideStays() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try await cache.replaceProgrammes(sourceID: source.id, [
            CachedProgrammeDTO(
                channelTvgID: "das.de", title: "Bestehende Sendung",
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 9_999_999_999)
            )
        ])
        struct Down: Error {}
        let importer = try makeImporter(
            cache: cache, source: source,
            guide1: { throw Down() }, guide2: { throw Down() }
        )

        let summary = try await importer.import(source)

        #expect(summary.programmeCount == 0)
        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures == [.epg])
        let titles = try await cache.programmes(sourceID: source.id).map(\.title)
        #expect(titles == ["Bestehende Sendung"])
    }

    /// Abbruch während des Downloads von Feed 2: `CancellationError` propagiert — kein Teilerfolg,
    /// kein Umschwenk, alter Bestand intakt. Feed 1 war da schon geladen; seine Temp-Dateien räumt
    /// die Stufe selbst.
    @Test func cancellationDuringASecondFeedDownloadPropagates() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try await cache.replaceProgrammes(sourceID: source.id, [
            CachedProgrammeDTO(
                channelTvgID: "das.de", title: "Bestehende Sendung",
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 9_999_999_999)
            )
        ])
        let importer = try makeImporter(
            cache: cache, source: source,
            guide1: { Data(Self.sampleXMLTV1.utf8) },
            guide2: { throw CancellationError() }
        )

        await #expect(throws: CancellationError.self) { _ = try await importer.import(source) }

        let titles = try await cache.programmes(sourceID: source.id).map(\.title)
        #expect(titles == ["Bestehende Sendung"])
    }

    /// „Liste vorhanden, aber alle Adressen unbrauchbar" muss weiter als `.unusableAddress` laufen —
    /// die Unterscheidung hängt am ROHEN Kopfwert, nicht an der Kandidatenliste.
    @Test func anAllInvalidListStillReportsUnusableAddress() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        let playlist = """
        #EXTM3U url-tvg="guide.xml,ftp://also.bad/x.xml"
        #EXTINF:-1 tvg-id="das.de",Das Erste
        http://host/stream/1.ts
        """
        let store = InMemoryCredentialStore()
        try store.save(
            credentialRef: try #require(source.credentialRef), secret: Data(Self.playlistURL.utf8)
        )
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data(playlist.utf8) }, store: store, cache: cache
        )

        let summary = try await importer.import(source)

        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures.isEmpty)
        #expect(summary.epgSkipReason == .unusableAddress)
    }
}
