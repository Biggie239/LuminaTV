import Testing
import Foundation
import SwiftData
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// **„Abbrechen" wirkt jetzt wirklich (B-612 PR 3).**
///
/// Bis hierher gab die Oberfläche beim Abbruch nur sich selbst frei; der Schreiblauf lief im
/// Hintergrund vollständig zu Ende. Das war lange die **bessere** Zusage: Der alte Bestand war zu
/// diesem Zeitpunkt schon gelöscht, ein echter Abbruch hätte einen vollständigen Katalog durch
/// einen Teilbestand ersetzt.
///
/// Seit der Umschwenk den neuen Bestand daneben aufbaut, kehrt sich das um — und erst diese Tests
/// belegen, dass der Abbruch den Schreiblauf auch tatsächlich erreicht.
///
/// **Deterministisch ohne Uhr:** Der Abbruch wird aus dem Fortschritts-Callback ausgelöst, der
/// ausschließlich innerhalb des Schreiblaufs feuert. Mit `batchSize: 1` fällt er auf die erste
/// geschriebene Zeile — also mitten in den kritischen Abschnitt.
@Suite struct ImportCancellationTests {
    private struct Fixture {
        let repo: ChannelCacheRepository
        let container: ModelContainer
        let sourceID: UUID
    }

    private func makeStore() throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "alt", name: "Alter Sender", groupTitle: "Sport", kind: .live,
            sourceID: sourceID
        ))
        context.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .live, groupTitle: "Sport", channelCount: 1
        ))
        try context.save()
        return Fixture(
            repo: ChannelCacheRepository.make(modelContainer: container),
            container: container, sourceID: sourceID
        )
    }

    private func dto(_ index: Int) -> CachedChannelDTO {
        CachedChannelDTO(
            streamID: "n\(index)", name: "Neuer Sender \(index)", groupTitle: "Sport", kind: .live
        )
    }

    /// **Der Kern.** Ein Abbruch mitten im Schreiben lässt den alten Katalog vollständig sichtbar
    /// und räumt den halbfertigen Bestand weg — sichtbar UND physisch.
    @Test func einAbbruchImSchreiblaufLaesstDenAltenKatalogVollstaendig() async throws {
        let fixture = try makeStore()
        let (repo, container, sourceID) = (fixture.repo, fixture.container, fixture.sourceID)
        let dtos = (0..<50).map(dto)

        final class TaskBox: @unchecked Sendable { var task: Task<Void, Error>? }
        let box = TaskBox()
        box.task = Task {
            try await repo.replaceChannels(sourceID: sourceID, kind: .live, dtos, batchSize: 1) { _ in
                box.task?.cancel()
            }
        }
        await #expect(throws: CancellationError.self) { try await box.task?.value }

        #expect(
            try await repo.liveChannels(sourceID: sourceID, groupTitle: "Sport", limit: 50)
                .map(\.name) == ["Alter Sender"]
        )
        #expect(
            try ModelContext(container).fetchCount(FetchDescriptor<CachedChannel>()) == 1,
            "die halbfertigen Zeilen sind weggeräumt, nicht nur unsichtbar"
        )
        // Und es wurde nicht umgeschwenkt — der Marker steht unverändert.
        let meta = try ModelContext(container).fetch(FetchDescriptor<CachedSourceMeta>())
        #expect(meta.allSatisfy { $0.activeChannelGeneration(for: .live) == nil })
    }

    /// **Der Abbruch im letzten, unvollen Batch**.
    ///
    /// Der Test darüber läuft mit Batch-Größe 1 und trifft deshalb **immer** eine Batch-Grenze —
    /// er konnte diese Lücke gar nicht sehen. Fällt der Abbruch dagegen in den Rest-Batch,
    /// erreichte ihn keine weitere Schleifenrunde: Das abschließende Speichern, der Aufbau von
    /// Kategorien und Verzeichnis und der Umschwenk liefen alle durch, und der Katalog wäre trotz
    /// Abbruch ersetzt worden.
    ///
    /// 25 Zeilen bei Batch-Größe 10: Der Fortschritts-Rückruf feuert bei 10 und 20, der Abbruch
    /// fällt also mitten in den Rest von fünf.
    @Test func einAbbruchImLetztenUnvollenBatchWirktEbenfalls() async throws {
        let fixture = try makeStore()
        let (repo, container, sourceID) = (fixture.repo, fixture.container, fixture.sourceID)
        let dtos = (0..<25).map(dto)

        final class TaskBox: @unchecked Sendable { var task: Task<Void, Error>? }
        let box = TaskBox()
        box.task = Task {
            try await repo.replaceChannels(sourceID: sourceID, kind: .live, dtos, batchSize: 10) { count in
                // Erst beim ZWEITEN Rückruf abbrechen: Danach folgen nur noch fünf Zeilen, also
                // keine weitere Batch-Grenze.
                if count == 20 { box.task?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await box.task?.value }

        #expect(
            try await repo.liveChannels(sourceID: sourceID, groupTitle: "Sport", limit: 50)
                .map(\.name) == ["Alter Sender"]
        )
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedChannel>()) == 1)
    }

    /// Die Gegenprobe. Ohne Abbruch schreibt derselbe Lauf vollständig durch — sonst bewiese der
    /// Test oben nur, dass irgendetwas schiefgeht.
    @Test func ohneAbbruchSchreibtDerselbeLaufVollstaendigDurch() async throws {
        let fixture = try makeStore()
        let (repo, container, sourceID) = (fixture.repo, fixture.container, fixture.sourceID)
        try await repo.replaceChannels(sourceID: sourceID, kind: .live, (0..<50).map(dto), batchSize: 1)

        let sichtbar = try await repo.liveChannels(
            sourceID: sourceID, groupTitle: "Sport", limit: 100
        )
        #expect(sichtbar.count == 50)
        #expect(
            try ModelContext(container).fetchCount(FetchDescriptor<CachedChannel>()) == 50,
            "der alte Bestand ist im Nachlauf freigegeben"
        )
    }

    /// **Die EPG-Stufe — und zugleich der Nachweis, dass B-613 scharf geworden ist.**
    ///
    /// Der `catch is CancellationError`-Zweig im EPG-Schreibweg war bislang unerreichbar und
    /// wurde deshalb per Codeanalyse als Nicht-Fehler geschlossen. Mit dem Abbruchpunkt im Parser
    /// ist er es nicht mehr: Ein Abbruch mitten im Feed kommt jetzt tatsächlich dort an.
    ///
    /// **Was der Test wirklich prüft**, ist aber nicht der Zweig, sondern die Zusage: Der
    /// bisherige Programmführer bleibt vollständig sichtbar, und der Abbruch meldet sich als
    /// Abbruch — nicht als kaputter Feed.
    @Test func einAbbruchImProgrammfuehrerLaesstDenAltenStandVollstaendig() async throws {
        let fixture = try makeStore()
        let (repo, container, sourceID) = (fixture.repo, fixture.container, fixture.sourceID)

        // Ein vollständiger Programmführer als Ausgangsstand.
        try await repo.replaceProgrammes(sourceID: sourceID, (0..<5).map { index in
            CachedProgrammeDTO(
                channelTvgID: "das.de", title: "Alte Sendung \(index)",
                start: Date(timeIntervalSince1970: TimeInterval(index) * 3_600),
                stop: Date(timeIntervalSince1970: TimeInterval(index + 1) * 3_600)
            )
        })

        // Ein Feed mit genug Sendungen, dass der Abbruch mitten hinein fällt.
        let programme = (0..<40).map { index in
            """
              <programme channel="das.de" start="2026080\(index % 9 + 1)100000 +0000" \
            stop="2026080\(index % 9 + 1)110000 +0000"><title>Neu \(index)</title></programme>
            """
        }.joined(separator: "\n")
        let feedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("abbruch-\(UUID().uuidString).xml")
        try Data("<?xml version=\"1.0\"?>\n<tv>\n\(programme)\n</tv>".utf8).write(to: feedURL)
        defer { try? FileManager.default.removeItem(at: feedURL) }

        final class TaskBox: @unchecked Sendable { var task: Task<Void, Error>? }
        let box = TaskBox()
        box.task = Task {
            _ = try await repo.replaceProgrammes(
                sourceID: sourceID, streamingFrom: feedURL, batchSize: 1
            ) { _ in box.task?.cancel() }
        }
        await #expect(throws: CancellationError.self) { try await box.task?.value }

        let sichtbar = try await repo.programmes(sourceID: sourceID)
        #expect(sichtbar.count == 5, "der bisherige Programmführer bleibt vollständig")
        #expect(sichtbar.allSatisfy { $0.title.hasPrefix("Alte Sendung") })
        #expect(
            try ModelContext(container).fetchCount(FetchDescriptor<CachedProgramme>()) == 5,
            "die halbfertigen Sendungen sind weggeräumt"
        )
    }

    /// **Der ungescopte Weg (M3U) braucht dieselbe Zusage.** Er schwenkt alle drei Arten
    /// gemeinsam um — ein Abbruch darf also keine davon anfassen.
    @Test func einAbbruchImUngescoptenWegLaesstAlleArtenUnberuehrt() async throws {
        let fixture = try makeStore()
        let (repo, container, sourceID) = (fixture.repo, fixture.container, fixture.sourceID)
        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "altfilm", name: "Alter Film", groupTitle: "Kino", kind: .vod,
            sourceID: sourceID
        ))
        try context.save()

        final class TaskBox: @unchecked Sendable { var task: Task<Void, Error>? }
        let box = TaskBox()
        box.task = Task {
            try await repo.replaceChannels(sourceID: sourceID, (0..<50).map(self.dto), batchSize: 1) { _ in
                box.task?.cancel()
            }
        }
        await #expect(throws: CancellationError.self) { try await box.task?.value }

        #expect(try await repo.channelCount(sourceID: sourceID, kind: .live) == 1)
        #expect(
            try await repo.channelCount(sourceID: sourceID, kind: .vod) == 1,
            "die Filme darf ein abgebrochener Sammel-Import nicht verlieren"
        )
    }

    /// **Ein Abbruch während eines Netzabrufs darf nicht als Netzwerkfehler ankommen.**
    ///
    /// Das System meldet einen abgebrochenen Netzabruf als `URLError(.cancelled)`, nicht als
    /// `CancellationError`. Ohne Unterscheidung bekäme der Nutzer für seinen **eigenen** Abbruch
    /// eine Fehlermeldung, und eine Warteschlange bilanzierte ihn als Fehlschlag.
    ///
    /// Geprüft wird dabei der Aufgaben-Zustand und nicht bloß der Fehlercode: Auch ein Server kann
    /// eine Verbindung abbrechen, ohne dass der Nutzer etwas getan hat — das ist ein echter
    /// Netzwerkfehler und soll einer bleiben. Die zweite Prüfung hält genau das fest.
    @Test func einAbbruchWaehrendDesNetzabrufsMeldetSichAlsAbbruch() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "Test-Quelle",
            credentialRef: UUID(), createdAt: Date()
        )
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )

        final class TaskBox: @unchecked Sendable { var task: Task<Void, Error>? }
        let box = TaskBox()
        let importer = SourceImporter(
            transport: HTTPTransport { _ in
                // Genau der Ablauf eines echten Abbruchs: Die Aufgabe wird abgebrochen, und der
                // Netzabruf endet daraufhin mit `.cancelled`.
                box.task?.cancel()
                throw URLError(.cancelled)
            },
            store: store, cache: cache
        )
        box.task = Task { _ = try await importer.import(source) }
        await #expect(throws: CancellationError.self) { try await box.task?.value }
    }

    /// Die Gegenprobe, und sie trägt die eigentliche Aussage: Ohne Abbruch bleibt `.cancelled`
    /// ein Netzwerkfehler. Sonst wäre der Fix eine Pauschalregel „`.cancelled` heißt Abbruch" —
    /// und ein serverseitiger Verbindungsabbruch verschwände stumm.
    @Test func einServerseitigerAbbruchBleibtEinNetzwerkfehler() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "Test-Quelle",
            credentialRef: UUID(), createdAt: Date()
        )
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )
        let importer = SourceImporter(
            transport: HTTPTransport { _ in throw URLError(.cancelled) },
            store: store, cache: cache
        )
        await #expect(throws: ImportError.self) { _ = try await importer.import(source) }
    }
}
