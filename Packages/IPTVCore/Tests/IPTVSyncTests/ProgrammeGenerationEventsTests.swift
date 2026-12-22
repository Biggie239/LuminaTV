import Testing
import Foundation
import SwiftData
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// **Der Ereignisstrom „der Programmführer einer Quelle hat sich geändert“** (B-904, Nachtrag A1).
///
/// Gesendet wird an der einen gemeinsamen Schreibstelle nach dem erfolgreichen Marker-`save()`,
/// nach Quellen-Löschung und nach dem lokalen Reset — und **nie** bei Abbruch oder Fehler.
///
/// **Wie ohne Zeitabhängigkeit gemessen wird:** Der Strom ist prozessweit, andere Tests feuern
/// parallel hinein. Deshalb filtert jeder Test auf seine eigene `sourceID`, und das Ende der
/// Sammlung markiert ein selbst gesendetes Ende-Zeichen (`collect`) statt einer Wartezeit — alles,
/// was die Aktion gesendet hat, liegt zu diesem Zeitpunkt schon im Puffer.
@Suite struct ProgrammeGenerationEventsTests {
    private typealias Fixture = EPGIconFixture

    private struct Probe {
        let stream = ProgrammeGenerationEvents.events()

        func collect() async -> [ProgrammeGenerationEvent] {
            let ende = UUID()
            ProgrammeGenerationEvents.post(sourceID: ende)
            var gesehen: [ProgrammeGenerationEvent] = []
            for await event in stream {
                if event.sourceID == ende { break }
                gesehen.append(event)
            }
            return gesehen
        }

        func events(for source: UUID) async -> [ProgrammeGenerationEvent] {
            await collect().filter { $0.sourceID == source }
        }
    }

    private func guide(_ icon: String) -> String {
        Fixture.feed(channels: [EPGIconChannel(id: "a", names: ["A"], icon: icon)], programmesOn: ["a"])
    }

    // MARK: - Erfolg: genau ein Ereignis

    @Test func aFullImportSendsOneEventAfterTheSwap() async throws {
        let fx = try Fixture()
        let probe = Probe()
        try await fx.importFeeds([guide("https://l.example/a.png")])
        // Zum Zeitpunkt des Ereignisses ist der neue Stand schon sichtbar (Marker gespeichert).
        #expect(try await fx.visibleIcon(forID: "a") == "https://l.example/a.png")
        #expect(await probe.events(for: fx.sourceID) == [ProgrammeGenerationEvent(sourceID: fx.sourceID)])
    }

    /// Die stille Erneuerung (`refreshProgrammes`) läuft außerhalb jedes Import-Ablaufs und muss
    /// dasselbe Ereignis senden — sonst bliebe ein gemerktes Logo „A“, obwohl der Feed jetzt „B“ sagt.
    @Test func aSilentRefreshSendsOneEvent() async throws {
        let fx = try Fixture()
        let source = SourceSnapshot(id: fx.sourceID, kind: .xtream, displayName: "X", credentialRef: UUID(), createdAt: Date())
        let store = InMemoryCredentialStore()
        let secret = try XtreamCredentialPayload(
            host: "provider.example", port: 8080, username: "u", password: "p", https: false
        ).encoded()
        try store.save(credentialRef: try #require(source.credentialRef), secret: secret)
        let xml = guide("https://l.example/b.png")
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data(xml.utf8) }, store: store, cache: fx.cache
        )
        let probe = Probe()

        let outcome = try await importer.refreshProgrammes(source)

        #expect(outcome == .refreshed(programmeCount: 1))
        #expect(try await fx.visibleIcon(forID: "a") == "https://l.example/b.png")
        #expect(await probe.events(for: fx.sourceID) == [ProgrammeGenerationEvent(sourceID: fx.sourceID)])
    }

    /// Das Leeren über den Array-Weg (Playlist nennt keine Adresse mehr) schwenkt um — Ereignis.
    @Test func clearingTheGuideSendsAnEvent() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([guide("https://l.example/a.png")])
        let probe = Probe()
        try await fx.cache.replaceProgrammes(sourceID: fx.sourceID, [])
        #expect(await probe.events(for: fx.sourceID).count == 1)
    }

    @Test func removingTheSourceSendsAnEvent() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([guide("https://l.example/a.png")])
        let probe = Probe()
        try await fx.cache.removeAll(sourceID: fx.sourceID)
        #expect(await probe.events(for: fx.sourceID).count == 1)
    }

    /// Reset (lokales Löschen): Das Ereignis gilt allen Quellen (`sourceID == nil`).
    @Test func theLocalResetSendsAnEventForAllSources() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let probe = Probe()
        try await env.runReset()
        #expect(await probe.collect().contains(ProgrammeGenerationEvent(sourceID: nil)))
    }

    @Test func everySubscriberReceivesTheEventAndACancelledOneDoesNotHurt() async throws {
        let fx = try Fixture()
        let first = Probe(), second = Probe()
        let abgemeldet = Task { for await _ in ProgrammeGenerationEvents.events() {} }
        abgemeldet.cancel()
        try await fx.importFeeds([guide("https://l.example/a.png")])
        #expect(await first.events(for: fx.sourceID).count == 1)
        #expect(await second.events(for: fx.sourceID).count == 1)
    }

    // MARK: - Der sichtbare Stand beim Empfang (Testlücke)

    /// Liest **im Moment des Empfangs** aus einem getrennten Kontext (`visibleIcon` baut je Aufruf
    /// einen neuen `ProgrammeStore`) — nicht erst nach Rückkehr des Schreibaufrufs. Ein zu früh,
    /// vor dem Marker-`save()` gesendetes Ereignis ließe hier noch den alten Stand sehen.
    ///
    /// Endet kein Ereignis der Quelle, beendet das Ende-Zeichen die Schleife (statt zu hängen) und
    /// liefert den Marker `"kein Ereignis"`.
    private func readOnReceipt(_ fx: Fixture, ende: UUID) -> Task<String?, Error> {
        let stream = ProgrammeGenerationEvents.events()
        let sourceID = fx.sourceID
        return Task {
            for await event in stream {
                if event.sourceID == ende { return "kein Ereignis" }
                if event.sourceID == sourceID { return try await fx.visibleIcon(forID: "a") }
            }
            return "kein Ereignis"
        }
    }

    @Test func theNewStateIsVisibleFromAnotherContextTheMomentTheSwapEventArrives() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([guide("https://l.example/alt.png")])
        let ende = UUID()
        let empfang = readOnReceipt(fx, ende: ende)
        try await fx.importFeeds([guide("https://l.example/neu.png")])
        ProgrammeGenerationEvents.post(sourceID: ende)
        #expect(try await empfang.value == "https://l.example/neu.png")
    }

    @Test func theNewStateIsVisibleTheMomentTheSilentRefreshEventArrives() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([guide("https://l.example/alt.png")])
        let source = SourceSnapshot(id: fx.sourceID, kind: .xtream, displayName: "X", credentialRef: UUID(), createdAt: Date())
        let store = InMemoryCredentialStore()
        let secret = try XtreamCredentialPayload(
            host: "provider.example", port: 8080, username: "u", password: "p", https: false
        ).encoded()
        try store.save(credentialRef: try #require(source.credentialRef), secret: secret)
        let xml = guide("https://l.example/neu.png")
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data(xml.utf8) }, store: store, cache: fx.cache
        )
        let ende = UUID()
        let empfang = readOnReceipt(fx, ende: ende)
        _ = try await importer.refreshProgrammes(source)
        ProgrammeGenerationEvents.post(sourceID: ende)
        #expect(try await empfang.value == "https://l.example/neu.png")
    }

    @Test func theLogoIsGoneFromAnotherContextTheMomentTheClearingEventArrives() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([guide("https://l.example/alt.png")])
        let ende = UUID()
        let empfang = readOnReceipt(fx, ende: ende)
        try await fx.cache.replaceProgrammes(sourceID: fx.sourceID, [])
        ProgrammeGenerationEvents.post(sourceID: ende)
        #expect(try await empfang.value == nil)
    }

    @Test func theLogoIsGoneFromAnotherContextTheMomentTheRemovalEventArrives() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([guide("https://l.example/alt.png")])
        let ende = UUID()
        let empfang = readOnReceipt(fx, ende: ende)
        try await fx.cache.removeAll(sourceID: fx.sourceID)
        ProgrammeGenerationEvents.post(sourceID: ende)
        #expect(try await empfang.value == nil)
    }

    // MARK: - Fehler und Abbruch: kein Ereignis

    @Test func aParseFailureSendsNoEvent() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([guide("https://l.example/alt.png")])
        let probe = Probe()
        await #expect(throws: (any Error).self) {
            try await fx.importFeeds([guide("https://l.example/neu.png") + "<programme"])
        }
        #expect(await probe.events(for: fx.sourceID).isEmpty)
    }

    @Test func aCancellationSendsNoEvent() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([guide("https://l.example/alt.png")])
        let url = try fx.writeFeed(Fixture.feed(
            channels: [EPGIconChannel(id: "a", names: ["A"], icon: "https://l.example/neu.png")],
            programmesOn: ["a", "a", "a", "a"]
        ))
        defer { try? FileManager.default.removeItem(at: url) }
        final class TaskBox: @unchecked Sendable { var task: Task<Void, Error>? }
        let box = TaskBox()
        let cache = fx.cache, sourceID = fx.sourceID
        let probe = Probe()
        box.task = Task {
            _ = try await cache.replaceProgrammes(
                sourceID: sourceID, streamingFromFeeds: [url], batchSize: 1,
                onBatch: { _ in box.task?.cancel() }
            )
        }
        await #expect(throws: CancellationError.self) { try await box.task?.value }
        #expect(await probe.events(for: fx.sourceID).isEmpty)
    }

    /// Der Fehler nach dem Schreiben der Logos (Zeilen schon festgeschrieben, Marker nie gesetzt).
    @Test func aFailureAfterTheWriteSendsNoEvent() async throws {
        let fx = try Fixture()
        try await fx.importFeeds([guide("https://l.example/alt.png")])
        let probe = Probe()
        await #expect(throws: EPGIconTestError.self) {
            try await fx.cache.swapForTest(sourceID: fx.sourceID) { context, generation in
                context.insert(CachedEPGChannelIcon(
                    channelTvgID: "x", iconURL: "https://l.example/x.png",
                    sourceID: fx.sourceID, generation: generation
                ))
                try context.save()
                throw EPGIconTestError.injected
            }
        }
        #expect(await probe.events(for: fx.sourceID).isEmpty)
    }

    @Test func anUnreachableFeedInTheSilentRefreshSendsNoEvent() async throws {
        let fx = try Fixture()
        let source = SourceSnapshot(id: fx.sourceID, kind: .xtream, displayName: "X", credentialRef: UUID(), createdAt: Date())
        let store = InMemoryCredentialStore()
        let secret = try XtreamCredentialPayload(
            host: "provider.example", port: 8080, username: "u", password: "p", https: false
        ).encoded()
        try store.save(credentialRef: try #require(source.credentialRef), secret: secret)
        let importer = SourceImporter(
            transport: HTTPTransport { _ in throw URLError(.notConnectedToInternet) },
            store: store, cache: fx.cache
        )
        let probe = Probe()
        let outcome = try await importer.refreshProgrammes(source)
        #expect(outcome == .failed)
        #expect(await probe.events(for: fx.sourceID).isEmpty)
    }
}
