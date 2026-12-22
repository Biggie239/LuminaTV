import Testing
import Foundation
import IPTVModels
import IPTVProviders
@testable import IPTVSync

private let samplePlaylist = """
#EXTM3U
#EXTINF:-1 tvg-id="das.de" group-title="DE",Das Erste
http://host/stream/1.ts
#EXTINF:-1 tvg-id="zdf.de" group-title="DE",ZDF
http://host/stream/2.ts
"""

private let playlistAdresse = "https://provider.example/playlist.m3u"

/// Attrappe der Hintergrund-Naht. Ein Aktor, weil das Protokoll `Sendable` verlangt und die
/// Aufrufe mitgeschrieben werden — genau die Mitschrift ist hier die Zusage.
private actor FakePlaylistTransfer: PlaylistFileTransferring {
    enum Antwort: Sendable {
        case datei(String)
        /// Die Naht meldet Erfolg, aber die Datei ist nicht lesbar.
        case fehlendeDatei
        case fehler(PlaylistTransferError)
        /// **Abbruch wirft die Naht selbst** — Test-Nähte erben den Übersetzungsvertrag von
        /// `HTTPTransport.live` nicht, sie halten ihn ausdrücklich selbst ein.
        case abbruch
        /// Ein Fehler, der kein `URLError` ist — die Naht darf ihn nicht in eine Ursache umdeuten.
        case fremderFehler
        /// Die Übertragung war vollständig, die Datei ließ sich aber nicht ablegen.
        case speicherVoll
    }

    struct Fremd: Error {}

    private let antwort: Antwort
    private(set) var abrufe: [(quelle: UUID, abdruck: String)] = []
    private(set) var verworfen: [UUID] = []

    init(_ antwort: Antwort) {
        self.antwort = antwort
    }

    func fetchPlaylistFile(sourceID: UUID, url: URL, playlistDigest: String) async throws -> URL {
        abrufe.append((sourceID, playlistDigest))
        switch antwort {
        case .datei(let inhalt):
            let ziel = URL(filePath: NSTemporaryDirectory()).appending(path: "fake-\(UUID().uuidString)")
            try Data(inhalt.utf8).write(to: ziel)
            return ziel
        case .fehlendeDatei:
            return URL(filePath: NSTemporaryDirectory()).appending(path: "fehlt-\(UUID().uuidString)")
        case .fehler(let fehler):
            throw fehler
        case .abbruch:
            throw CancellationError()
        case .fremderFehler:
            throw Fremd()
        case .speicherVoll:
            throw PlaylistTransferError(reason: .storageUnavailable)
        }
    }

    func discardPlaylistFile(sourceID: UUID) async {
        verworfen.append(sourceID)
    }

    func cancelAll() async {}
}

/// Die Naht im Importeur (B-744): Ohne sie bleibt alles wie bisher, mit ihr kommt die Playlist als
/// Datei statt über die Vordergrund-Verbindung.
@Suite("SourceImporter mit Playlist-Naht")
struct SourceImporterPlaylistTransferTests {
    private func makeSnapshot() -> SourceSnapshot {
        SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "Test-Quelle",
            credentialRef: UUID(), createdAt: Date()
        )
    }

    private struct Aufbau {
        let source: SourceSnapshot
        let cache: ChannelCacheRepository
        let store: InMemoryCredentialStore
    }

    private func makeAufbau() throws -> Aufbau {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(
            credentialRef: try #require(source.credentialRef), secret: Data(playlistAdresse.utf8)
        )
        return Aufbau(source: source, cache: cache, store: store)
    }

    /// Ein Transport, der jeden Abruf verweigert. Gelingt der Import trotzdem, hat **die Naht**
    /// geliefert — stärker als jede Zählung.
    private var verweigernderTransport: HTTPTransport {
        HTTPTransport { _ in throw URLError(.cannotFindHost) }
    }

    // MARK: - Die Naht übernimmt

    @Test("Mit Naht kommt die Playlist als Datei — der alte Weg wird gar nicht befragt")
    func nahtLiefertStattTransport() async throws {
        let aufbau = try makeAufbau()
        let naht = FakePlaylistTransfer(.datei(samplePlaylist))
        let importer = SourceImporter(
            transport: verweigernderTransport, store: aufbau.store,
            cache: aufbau.cache, playlistTransfer: naht
        )

        let summary = try await importer.import(aufbau.source)

        #expect(summary.channelCount == 2)
        let kanäle = try await aufbau.cache.channels(sourceID: aufbau.source.id)
        #expect(kanäle.count == 2)
    }

    /// **Der Abdruck bindet die Datei an genau diese Playlist.** Reichte der Importeur einen
    /// anderen Wert durch als den, mit dem der Katalog seine Identität führt, könnte die Ablage
    /// eine Datei zur falschen Adresse für gültig halten.
    @Test("Der durchgereichte Abdruck ist der des Katalogs")
    func abdruckIstDerDesKatalogs() async throws {
        let aufbau = try makeAufbau()
        let naht = FakePlaylistTransfer(.datei(samplePlaylist))
        let importer = SourceImporter(
            transport: verweigernderTransport, store: aufbau.store,
            cache: aufbau.cache, playlistTransfer: naht
        )

        _ = try await importer.import(aufbau.source)

        let abrufe = await naht.abrufe
        #expect(abrufe.count == 1)
        #expect(abrufe.first?.quelle == aufbau.source.id)
        #expect(abrufe.first?.abdruck == ImportMapping.stableDigest(playlistAdresse))
    }

    // MARK: - Ohne Naht bleibt alles wie bisher

    /// **Die Zusage, an der tvOS und der gesamte Testbestand hängen.** Ohne gesetzte Naht ist der
    /// Weg buchstäblich der alte — sonst wäre dieser Umbau kein Umbau, sondern ein Umzug.
    @Test("Ohne Naht liefert weiterhin der Transport")
    func ohneNahtBleibtDerTransport() async throws {
        let aufbau = try makeAufbau()
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data(samplePlaylist.utf8) },
            store: aufbau.store, cache: aufbau.cache
        )

        let summary = try await importer.import(aufbau.source)

        #expect(summary.channelCount == 2)
    }

    // MARK: - Fehlerübersetzung

    @Test("Ein Übertragungsfehler wird zum Netzfehler mit seinem Code")
    func fehlerWirdUebersetzt() async throws {
        let aufbau = try makeAufbau()
        let naht = FakePlaylistTransfer(.fehler(PlaylistTransferError(code: .timedOut)))
        let importer = SourceImporter(
            transport: verweigernderTransport, store: aufbau.store,
            cache: aufbau.cache, playlistTransfer: naht
        )

        do {
            _ = try await importer.import(aufbau.source)
            Issue.record("Der Import hätte scheitern müssen.")
        } catch ImportError.network(let code) {
            #expect(code == .timedOut)
        }
    }

    /// **Abbruch bleibt Abbruch** (Vertrag aus B-612 PR 3). Käme er als Netzwerkfehler heraus,
    /// bekäme der Nutzer für sein eigenes Zutun eine Fehlermeldung, und eine Warteschlange
    /// bilanzierte ihn als Fehlschlag.
    @Test("Ein Abbruch der Naht wird nicht zum Netzfehler")
    func abbruchBleibtAbbruch() async throws {
        let aufbau = try makeAufbau()
        let naht = FakePlaylistTransfer(.abbruch)
        let importer = SourceImporter(
            transport: verweigernderTransport, store: aufbau.store,
            cache: aufbau.cache, playlistTransfer: naht
        )

        do {
            _ = try await importer.import(aufbau.source)
            Issue.record("Der Import hätte abbrechen müssen.")
        } catch is CancellationError {
            // erwartet
        } catch {
            Issue.record("Der Abbruch kam als \(type(of: error)) heraus.")
        }
    }

    /// Kein `URLError` heißt: keine Behauptung über die Ursache. Der Code bleibt leer, statt
    /// geraten zu werden.
    @Test("Ein fremder Fehler wird zum Netzfehler ohne Code")
    func fremderFehlerOhneCode() async throws {
        let aufbau = try makeAufbau()
        let naht = FakePlaylistTransfer(.fremderFehler)
        let importer = SourceImporter(
            transport: verweigernderTransport, store: aufbau.store,
            cache: aufbau.cache, playlistTransfer: naht
        )

        do {
            _ = try await importer.import(aufbau.source)
            Issue.record("Der Import hätte scheitern müssen.")
        } catch ImportError.network(let code) {
            #expect(code == nil)
        }
    }

    /// **Die Ursache liegt am Gerät, nicht beim Anbieter** (Nutzerentscheid 2026-08-27). Als
    /// Netzfehler gemeldet suchte der Nutzer an der falschen Stelle — dieselbe Sorte Irreführung,
    /// die B-744 eine Ebene höher abgeschafft hat.
    @Test("Ein voller Speicher wird nicht als Netzfehler ausgegeben")
    func speicherVollBleibtSpeicherVoll() async throws {
        let aufbau = try makeAufbau()
        let naht = FakePlaylistTransfer(.speicherVoll)
        let importer = SourceImporter(
            transport: verweigernderTransport, store: aufbau.store,
            cache: aufbau.cache, playlistTransfer: naht
        )

        do {
            _ = try await importer.import(aufbau.source)
            Issue.record("Der Import hätte scheitern müssen.")
        } catch ImportError.storageUnavailable {
            // erwartet
        } catch ImportError.network {
            Issue.record("Ein voller Speicher wurde als Netzfehler gemeldet.")
        }
    }

    // MARK: - Wann die Datei verschwindet

    @Test("Nach erfolgreichem Import ist die Datei verbraucht")
    func erfolgVerwirftDieDatei() async throws {
        let aufbau = try makeAufbau()
        let naht = FakePlaylistTransfer(.datei(samplePlaylist))
        let importer = SourceImporter(
            transport: verweigernderTransport, store: aufbau.store,
            cache: aufbau.cache, playlistTransfer: naht
        )

        _ = try await importer.import(aufbau.source)

        #expect(await naht.verworfen == [aufbau.source.id])
    }

    /// Eine Playlist, die sich nicht lesen lässt, ist beweisbar unbrauchbar. Bliebe sie liegen,
    /// liefe jeder erneute Anlauf sofort wieder in denselben Fehler, ohne je frisch zu laden.
    @Test("Eine unlesbare Playlist wird verworfen")
    func kaputtePlaylistWirdVerworfen() async throws {
        let aufbau = try makeAufbau()
        let naht = FakePlaylistTransfer(.datei(""))
        let importer = SourceImporter(
            transport: verweigernderTransport, store: aufbau.store,
            cache: aufbau.cache, playlistTransfer: naht
        )

        do {
            _ = try await importer.import(aufbau.source)
            Issue.record("Der Import hätte scheitern müssen.")
        } catch ImportError.parse {
            #expect(await naht.verworfen == [aufbau.source.id])
        }
    }

    @Test("Meldet die Naht eine Datei, die es nicht gibt, wird sie verworfen")
    func fehlendeDateiWirdVerworfen() async throws {
        let aufbau = try makeAufbau()
        let naht = FakePlaylistTransfer(.fehlendeDatei)
        let importer = SourceImporter(
            transport: verweigernderTransport, store: aufbau.store,
            cache: aufbau.cache, playlistTransfer: naht
        )

        do {
            _ = try await importer.import(aufbau.source)
            Issue.record("Der Import hätte scheitern müssen.")
        } catch ImportError.parse {
            #expect(await naht.verworfen == [aufbau.source.id])
        }
    }

    /// **Nach einem Übertragungsfehler bleibt die Datei liegen** — es gibt ja gar keine. Wichtiger:
    /// Der Importeur darf hier nicht blind räumen, sonst verlöre ein erneuter Anlauf eine
    /// womöglich vorhandene ältere Datei, die noch gültig wäre.
    @Test("Ein Übertragungsfehler räumt die Ablage nicht")
    func fehlerRaeumtNicht() async throws {
        let aufbau = try makeAufbau()
        let naht = FakePlaylistTransfer(.fehler(PlaylistTransferError(code: .timedOut)))
        let importer = SourceImporter(
            transport: verweigernderTransport, store: aufbau.store,
            cache: aufbau.cache, playlistTransfer: naht
        )

        _ = try? await importer.import(aufbau.source)

        #expect(await naht.verworfen.isEmpty)
    }
}
