import Testing
import Foundation
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-600: Die EPG-Stufe gegen die Formen, in denen echte Feeds ankommen — gepackt, als Müll, oder
/// gar nicht, weil der Nutzer abgebrochen hat. Gemeinsame Zusage aller Tests hier: **Ein Fehlschlag
/// der EPG-Stufe darf einen vorhandenen Programmführer nie zerstören.**
@Suite struct SourceImporterEPGFeedTests {
    private static let playlistURL = "https://provider.example/playlist.m3u"
    private static let guideURL = "https://guide.example/xmltv.php"

    private static let playlistWithGuide = """
    #EXTM3U url-tvg="\(guideURL)"
    #EXTINF:-1 tvg-id="das.de",Das Erste
    http://host/stream/1.ts
    """

    // Bewusst weit in der Zukunft: Diese Fehlerpfadtests prüfen nicht die B-788-Aufbewahrung.
    private static let sampleXMLTV = """
    <tv>
      <programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="das.de">
        <title>Tagesschau</title>
      </programme>
      <programme start="20990701130000 +0200" stop="20990701140000 +0200" channel="das.de">
        <title>Wetter</title>
      </programme>
    </tv>
    """

    private func makeSnapshot() -> SourceSnapshot {
        SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "M3U-Quelle",
            credentialRef: UUID(), createdAt: Date()
        )
    }

    /// Legt einen bestehenden, vollständigen Programmführer an — der Bestand, den ein fehlgeschlagener
    /// Import nicht anfassen darf.
    private func seedExistingGuide(cache: ChannelCacheRepository, sourceID: UUID) async throws {
        try await cache.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(
                channelTvgID: "das.de", title: "Bestehende Sendung",
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 2_000)
            )
        ])
    }

    private func gzipped(_ payload: Data) throws -> Data {
        let deflated = try (payload as NSData).compressed(using: .zlib) as Data
        var archive = Data([0x1f, 0x8b, 0x08, 0x00])
        archive.append(contentsOf: [0, 0, 0, 0, 0, 0x03]) // MTIME, XFL, OS
        archive.append(deflated)
        // Echte Prüfsumme und Größe — der Entpacker prüft den Abschluss-Block.
        var checksum = EPGFeedUnpacker.CRC32()
        checksum.update(payload)
        var crc = checksum.value.littleEndian
        withUnsafeBytes(of: &crc) { archive.append(contentsOf: $0) }
        var size = UInt32(truncatingIfNeeded: payload.count).littleEndian
        withUnsafeBytes(of: &size) { archive.append(contentsOf: $0) }
        return archive
    }

    /// Routet Playlist und Programmführer getrennt; `guide` liefert die Antwort für die
    /// EPG-Adresse aus dem Playlist-Kopf.
    private func makeTransport(guide: @escaping @Sendable () throws -> Data) -> HTTPTransport {
        HTTPTransport { url in
            if url.absoluteString == Self.guideURL { return try guide() }
            return Data(Self.playlistWithGuide.utf8)
        }
    }

    private func makeImporter(
        cache: ChannelCacheRepository, source: SourceSnapshot, transport: HTTPTransport
    ) throws -> SourceImporter {
        let store = InMemoryCredentialStore()
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data(Self.playlistURL.utf8)
        )
        return SourceImporter(transport: transport, store: store, cache: cache)
    }

    // MARK: - Gepackte Feeds

    /// Der Kernfall von B-600: Das Panel liefert `xmltv.php` gepackt und ohne
    /// `Content-Encoding`-Kopf, `URLSession` entpackt deshalb nicht. Vorher scheiterte der Parser
    /// am ersten Byte und der Programmführer blieb leer.
    @Test func gzippedGuideIsImportedCompletely() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        let packed = try gzipped(Data(Self.sampleXMLTV.utf8))
        let importer = try makeImporter(
            cache: cache, source: source, transport: makeTransport { packed }
        )

        let summary = try await importer.import(source)

        #expect(summary.programmeCount == 2)
        #expect(summary.epgSkipped == false)
        #expect(summary.partialFailures.isEmpty)
        let programmes = try await cache.programmes(sourceID: source.id)
        #expect(programmes.count == 2)
        #expect(programmes.contains { $0.title == "Tagesschau" })
    }

    /// Gegenprobe: Der ungepackte Weg darf sich durch das Entpacken nicht verändert haben.
    @Test func plainGuideStillImportsUnchanged() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        let importer = try makeImporter(
            cache: cache, source: source,
            transport: makeTransport { Data(Self.sampleXMLTV.utf8) }
        )

        let summary = try await importer.import(source)

        #expect(summary.programmeCount == 2)
        #expect(summary.epgSkipped == false)
        #expect(summary.partialFailures.isEmpty)
    }

    /// Ende zu Ende: Ein UTF-16-Export muss weiterhin ankommen. Die erste
    /// Fassung der Plausibilitätsprüfung hätte ihn abgelehnt und der Quelle damit dauerhaft den
    /// Programmführer genommen — ein Fehlalarm dieser Prüfung ist immer eine Regression.
    @Test func utf16GuideIsImportedCompletely() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        // UTF-16 Little Endian mit Markierung; `let` für die @Sendable-Closure unten.
        let payload = Data([0xff, 0xfe]) + (try #require(Self.sampleXMLTV.data(using: .utf16LittleEndian)))
        let importer = try makeImporter(
            cache: cache, source: source, transport: makeTransport { payload }
        )

        let summary = try await importer.import(source)

        #expect(summary.programmeCount == 2)
        #expect(summary.partialFailures.isEmpty)
    }

    /// Abgebrochener Download eines gepackten Feeds: Kopf vollständig, Archiv unvollständig. Vorher
    /// scheiterte das erst im Parser — also NACH dem Löschen des alten Bestands.
    @Test func truncatedArchiveKeepsTheExistingGuide() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try await seedExistingGuide(cache: cache, sourceID: source.id)

        var mutableArchive = try gzipped(Data(Self.sampleXMLTV.utf8))
        mutableArchive.removeLast(12)
        let archive = mutableArchive // `let` für die @Sendable-Closure unten
        let importer = try makeImporter(
            cache: cache, source: source, transport: makeTransport { archive }
        )

        let summary = try await importer.import(source)

        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures.contains(.epg))
        // Der Kanal-Import bleibt davon unberührt.
        #expect(summary.channelCount == 1)
        let programmes = try await cache.programmes(sourceID: source.id)
        #expect(programmes.count == 1)
        #expect(programmes.first?.title == "Bestehende Sendung")
    }

    /// **Die eigentliche Zusage von PR 2 — auf der richtigen Ebene geprüft.** Ein Parse-Fehler
    /// MITTEN im Lauf darf den bestehenden Programmführer nicht anfassen.
    ///
    /// Warum dieser Test hier und nicht am Repository steht: Die Staging-Tests am
    /// `ChannelCacheRepository` waren grün, während der Importer den Bestand trotzdem wegräumte —
    /// sein Fehlerpfad rief den Array-Weg auf, der alles löscht. Das Versprechen des PRs hielt damit
    /// nirgends dort, wo es zählt. Auf der falschen Ebene zu testen ist der eigentliche Fehler
    /// gewesen.
    @Test func parseFailureThroughTheImporterKeepsTheExistingGuide() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try await seedExistingGuide(cache: cache, sourceID: source.id)

        // Wohlgeformter Anfang, dann Abbruch — der Parser scheitert erst, nachdem bereits
        // Staging-Zeilen geschrieben wurden.
        let broken = """
        <tv>
          <programme start="20990701120000 +0200" channel="das.de"><title>Frisch</title></programme>
          <programme start="20990701130000 +0200" channel="das.de"><title>Kaputt
        """
        let importer = try makeImporter(
            cache: cache, source: source, transport: makeTransport { Data(broken.utf8) }
        )

        let summary = try await importer.import(source)

        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures.contains(.epg))
        let programmes = try await cache.programmes(sourceID: source.id)
        #expect(programmes.count == 1, "übrig: \(programmes.map(\.title))")
        #expect(programmes.first?.title == "Bestehende Sendung")
    }

    // MARK: - Müll statt Export

    /// Die Regression, um die es in B-600 eigentlich geht: Der Schreibvorgang löscht die alten
    /// Sendungen zu Beginn. Ein Feed in einem nicht unterstützten Archivformat — bei
    /// XMLTV-Anbietern real verbreitet — hat dadurch einen vollständigen Programmführer vernichtet.
    /// Jetzt wird er vor dem Löschen abgefangen.
    ///
    /// **Was dieser Test bewusst NICHT abdeckt:** Eine Klartext- oder HTML-Fehlerseite läuft weiter
    /// durch und zerstört den Bestand. Das ist die dokumentierte Grenze der Prüfung (sie lehnt nur
    /// bei positivem Gegenbeweis ab, damit sie keine legitimen Feeds abweist) und wird erst durch
    /// das Staging in PR 2 geschlossen. Hier steht bewusst KEINE Zusicherung darauf — sonst würde
    /// das heutige Fehlverhalten als Versprechen festgeschrieben.
    @Test func unsupportedArchiveFormatKeepsTheExistingGuide() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try await seedExistingGuide(cache: cache, sourceID: source.id)

        // ZIP statt gzip — der Anbieter packt seinen Export anders, als wir auspacken können.
        let zipArchive = Data([0x50, 0x4b, 0x03, 0x04]) + Data(repeating: 0, count: 32)
        let importer = try makeImporter(
            cache: cache, source: source, transport: makeTransport { zipArchive }
        )

        let summary = try await importer.import(source)

        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures.contains(.epg))
        #expect(summary.channelCount == 1) // Kanal-Import bleibt unberührt
        let programmes = try await cache.programmes(sourceID: source.id)
        #expect(programmes.count == 1)
        #expect(programmes.first?.title == "Bestehende Sendung")
    }

    // MARK: - Abbruch

    /// Ersatznachweis für das geschlossene B-613 (Ersatz, weil der dort vermutete Weg nachweislich
    /// unerreichbar ist): Der Abbruch während des **Downloads** ist die einzige heute lebende
    /// Abbruch-Semantik der EPG-Stufe. Er muss durchpropagieren — ein Abbruch darf nicht wie ein
    /// gewöhnlicher EPG-Fehlschlag aussehen — und den vorhandenen Programmführer intakt lassen.
    ///
    /// Bewusst KEIN Test darauf, dass ein Abbruch mitten im Schreiben trotzdem alles durchschreibt:
    /// Das würde das Abbruch-Verhalten aus B-612 als Zusage festschreiben.
    @Test func cancellationDuringDownloadPropagatesAndKeepsTheExistingGuide() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try await seedExistingGuide(cache: cache, sourceID: source.id)

        let importer = try makeImporter(
            cache: cache, source: source, transport: makeTransport { throw CancellationError() }
        )

        await #expect(throws: CancellationError.self) { try await importer.import(source) }

        let programmes = try await cache.programmes(sourceID: source.id)
        #expect(programmes.count == 1)
        #expect(programmes.first?.title == "Bestehende Sendung")
    }

    /// Importer-Ebene: Ein Abbruch während des **Entpackens** muss ebenfalls
    /// durchpropagieren und darf nicht als EPG-Teilfehler erscheinen. Der Cache ist zu diesem
    /// Zeitpunkt unberührt, der bestehende Programmführer bleibt also vollständig.
    @Test func cancellationDuringUnpackingPropagatesAndKeepsTheExistingGuide() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try await seedExistingGuide(cache: cache, sourceID: source.id)

        let packed = try gzipped(Data(repeating: 0, count: 4 * 1024 * 1024))
        let importer = try makeImporter(
            cache: cache, source: source, transport: makeTransport { packed }
        )

        // Dieselbe zugesicherte Mechanik wie im Entpacker-Test: bereits abgebrochene Gruppe.
        await withTaskGroup(of: Void.self) { group in
            group.cancelAll()
            group.addTask {
                await #expect(throws: CancellationError.self) { try await importer.import(source) }
            }
            await group.waitForAll()
        }

        let programmes = try await cache.programmes(sourceID: source.id)
        #expect(programmes.count == 1)
        #expect(programmes.first?.title == "Bestehende Sendung")
    }

    // MARK: - Playlist ohne Programmführer-Adresse

    /// By-Design-Zweig: Nennt die Playlist keine Adresse, ist `epgSkipped` gesetzt, aber es liegt
    /// KEIN Teilfehler vor — genau daran hängt der weichere Hinweistext in der Oberfläche.
    @Test func playlistWithoutGuideAddressSkipsWithoutPartialFailure() async throws {
        let summary = try await importPlaylist(
            "#EXTM3U\n#EXTINF:-1 tvg-id=\"das.de\",Das Erste\nhttp://host/stream/1.ts"
        )

        #expect(summary.epgSkipped == true)
        #expect(summary.partialFailures.isEmpty)
        #expect(summary.programmeCount == 0)
        #expect(summary.epgSkipReason == .noAddressInPlaylist)
    }

    /// Nennt die Playlist eine **unbrauchbare** Adresse, ist das ein anderer
    /// Sachverhalt — der Anbieter könnte sie korrigieren, es ist also gerade nicht dauerhaft. Beide
    /// Fälle liefen bisher unter demselben `epgSkipped` zusammen; der ehrlichere Hinweistext darf
    /// sie nicht verwechseln.
    @Test func playlistWithUnusableGuideAddressReportsTheOtherReason() async throws {
        for address in ["guide.xml", "http://", "ftp://guide.example/x.xml"] {
            let summary = try await importPlaylist(
                "#EXTM3U url-tvg=\"\(address)\"\n#EXTINF:-1 tvg-id=\"das.de\",Das Erste\nhttp://host/stream/1.ts"
            )
            #expect(summary.epgSkipped == true, "\(address)")
            #expect(summary.partialFailures.isEmpty, "\(address)")
            #expect(summary.epgSkipReason == .unusableAddress, "\(address)")
        }
    }

    /// Ein Abbruch, während der Import am Quellen-Schreibtor **wartet**, muss als Abbruch beim
    /// Aufrufer ankommen — nicht als Teil-Erfolg und nicht als Lesefehler.
    ///
    /// **Ursprünglich** traf das den EPG-Skip-Pfad: Seit das Räumen unter der
    /// Quellen-Sperre lief, konnte er beim Warten abgebrochen werden. Als gewöhnlicher
    /// EPG-Teilfehler behandelt wäre der Import als Teil-Erfolg zurückgekommen, der Controller
    /// hätte den „zuletzt aktualisiert"-Zeitstempel geschrieben und Erfolg gemeldet.
    ///
    /// **Seit B-617 greift der Test eine Stufe früher**, weil jetzt schon die KANAL-Stufe am Tor
    /// wartet — und er hat dort prompt einen echten Fehler gefunden: Der M3U-Pfad verpackte jeden
    /// Fehler des Kanal-Schreibens in `ImportError.parse`, meldete dem Nutzer also „Playlist konnte
    /// nicht gelesen werden" für einen Lauf, den er selbst abgebrochen hatte. Der Abbruch-Vertrag
    /// des Tors selbst (Warten, Eintritt, Wettlauf gegen die Weitergabe) ist in
    /// `SourceWriteGateTests` einzeln belegt.
    ///
    /// Deterministisch ohne Uhr: Der Halter belegt die Quelle, der Import läuft bis in die
    /// Warteschlange (beobachtet über den Zustand des Tors, gedeckelt), **dann** wird abgebrochen.
    /// Ein vorab abgebrochener Task hätte schon am `checkCancellation` vor der Stufe geworfen und
    /// den Zweig gar nicht erreicht — der Test wäre grün gewesen, ohne etwas zu belegen.
    @Test func cancellingWhileTheImportWaitsAtTheGatePropagatesInsteadOfReportingAnotherFailure() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        let importer = try makeImporter(
            cache: cache, source: source,
            transport: HTTPTransport { _ in
                Data("#EXTM3U\n#EXTINF:-1 tvg-id=\"das.de\",Das Erste\nhttp://host/stream/1.ts".utf8)
            }
        )

        let holderMayFinish = TestSignal()
        let holderHasEntered = TestSignal()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: source.id) {
                await holderHasEntered.open()
                await holderMayFinish.wait()
            }
        }
        await holderHasEntered.wait()

        let importTask = Task { try await importer.import(source) }
        await waitUntil("der Skip-Pfad steht in der Schlange") {
            await SourceWriteGate.shared.state(sourceID: source.id).waiting == 1
        }

        importTask.cancel()
        await #expect(throws: CancellationError.self) { _ = try await importTask.value }

        await holderMayFinish.open()
        try await holder.value
    }

    private func importPlaylist(_ playlist: String) async throws -> ImportSummary {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        let store = InMemoryCredentialStore()
        try store.save(
            credentialRef: try #require(source.credentialRef), secret: Data(Self.playlistURL.utf8)
        )
        let transport = HTTPTransport { _ in Data(playlist.utf8) }
        let importer = SourceImporter(transport: transport, store: store, cache: cache)
        return try await importer.import(source)
    }
}
