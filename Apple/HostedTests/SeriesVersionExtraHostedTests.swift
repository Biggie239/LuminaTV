import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import IPTVMetadata
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Die gehostete Xtream-Serienseite, Teil 3** (B-908 P4c-1, Plan §26.15/§26.16): HS13 (Hülle für anderen Einstieg), HS21/A7
/// (Downloads: vorbereiteter Dialog und verspätete Bestätigung verfallen mit dem Wechsel), A8 (mehrdeutiger Titel) und A6
/// (Zugänge hinter dem Tor, getrennt nach Anbieter, TMDB-Transport, VoiceOver-Baum, MDBList).
@Suite(.serialized) @MainActor struct SeriesVersionExtraHostedTests: SeriesVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .xtream, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func script() -> SeriesLoadScript {
        let script = SeriesLoadScript()
        script.set(seriesInfo(base: 100, seasons: [1: 2, 2: 3]), for: "a")
        script.set(seriesInfo(base: 200, seasons: [1: 2, 2: 3]), for: "b")
        script.set(seriesInfo(base: 300, seasons: [1: 2]), for: "x")
        return script
    }

    private func open(
        _ script: SeriesLoadScript, ids: [String] = ["a", "b", "x"], spy: SeriesDownloadSpy? = nil,
        model: ParentalControlModel? = nil, override: ParentalGateResolveOverride? = nil,
        tmdb: (@Sendable () -> TMDBAccess?)? = nil, mdblist: MDBListService? = nil,
        seed: @escaping (ModelContainer, DetailMetadataStore) throws -> Void = { _, _ in }
    ) async throws -> SeriesHosted {
        let reader = DetailVersionDeckReader()
        provideSeries(reader, ids: ids)
        let hosted = try hostSeries(
            reader: reader, script: script, model: model, override: override, downloads: spy?.controller, mdblist: mdblist,
            tmdb: tmdb, seed: seed
        )
        hosted.probe.recordsOnly = true
        await settleLong { page(hosted)?.phase == .loaded && shownSeries(hosted) == "a" }
        return hosted
    }

    private func switchToB(_ hosted: SeriesHosted) async throws {
        try pick(hosted, "b")()
        await settleLong { page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .loaded }
    }

    // MARK: - HS13

    @Test func hs13HuelleFuerAnderenEinstiegUebernimmtWederFassungNochUebernahme() async throws {
        try await withDebugGate(true) {
            let script = script()
            let hosted = try await open(script)
            try await switchToB(hosted)
            #expect(page(hosted)?.seriesStreamID == "b")
            // Dieselbe Hülle zeigt jetzt einen anderen Einstieg: Sie beginnt mit diesem Einstieg, nicht mit B.
            hosted.navigator.snapshot = seriesRow("x")
            await settleLong { page(hosted)?.seriesStreamID == "x" && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.seriesStreamID == "x")
            #expect(page(hosted)?.visibleEpisodes == ["311", "312"], "X's eigene Folgen, kein Stand von B")
            await hosted.close()
        }
    }

    // MARK: - HS21 / A7

    private func failedDownload(_ container: ModelContainer, stream: Int) throws {
        let row = OfflineDownload(
            streamID: String(stream), sourceID: sourceSnapshot.id, kind: .series, displayTitle: "Folge",
            episodeSeriesTitle: "Serie a", groupTitle: "DE | Serien", parentSeriesStreamID: "a"
        )
        let attempt = DownloadAttempt(downloadID: row.id, status: .failed)
        container.mainContext.insert(row)
        container.mainContext.insert(attempt)
        attempt.download = row
        row.currentAttemptID = attempt.attemptID
        try container.mainContext.save()
    }

    @Test func hs21EinzelstartVorbereiteterDialogUndVerspaeteteBestaetigungVerfallen() async throws {
        try await withDebugGate(true) {
            let spy = SeriesDownloadSpy()
            let hosted = try await open(script(), spy: spy)
            let old = try #require(hosted.probe.downloads)
            old.startEpisode("121")
            await settleLong { old.prompt.isPresented }
            #expect(old.prompt.isPresented, "der Dialog ist auf A vorbereitet")
            try await switchToB(hosted)
            let now = try #require(hosted.probe.downloads)
            #expect(!now.prompt.isPresented && !now.season.isPresented, "kein Dialog auf B")
            old.prompt.confirm(allowsCellular: false)           // verspätete Bestätigung des Dialogs von A
            await settle()
            #expect(spy.enqueues.isEmpty, "nichts wird eingereiht")
            #expect(!now.prompt.isPresented)
            await hosted.close()
        }
    }

    @Test func hs21EinzelstartAntwortKommtErstNachDemWechselOeffnetKeinenDialog() async throws {
        try await withDebugGate(true) {
            let spy = SeriesDownloadSpy()
            let hosted = try await open(script(), spy: spy)
            let old = try #require(hosted.probe.downloads)
            spy.holdNetwork(true)
            old.startEpisode("121")
            await settle()
            try await switchToB(hosted)
            spy.releaseNetwork()
            await settle()
            #expect(!old.prompt.isPresented, "die späte Antwort öffnet auf A keinen Dialog mehr")
            #expect(!(hosted.probe.downloads?.prompt.isPresented ?? false) && spy.enqueues.isEmpty)
            await hosted.close()
        }
    }

    @Test func hs21RetryVorbereiteterDialogVerfaelltMitDemWechsel() async throws {
        try await withDebugGate(true) {
            let spy = SeriesDownloadSpy()
            let hosted = try await open(script(), spy: spy, seed: { container, _ in try failedDownload(container, stream: 121) })
            let old = try #require(hosted.probe.downloads)
            old.retryEpisode("121")
            await settleLong { old.prompt.isPresented }
            #expect(old.prompt.isPresented)
            try await switchToB(hosted)
            old.prompt.confirm(allowsCellular: false)
            await settle()
            #expect(spy.retries.isEmpty, "die verspätete Bestätigung stößt keinen Retry an")
            #expect(!(hosted.probe.downloads?.prompt.isPresented ?? false))
            await hosted.close()
        }
    }

    @Test func hs21StaffelDownloadVorbereiteteBestaetigungUndSpaeteAntwortVerfallen() async throws {
        try await withDebugGate(true) {
            let spy = SeriesDownloadSpy()
            let hosted = try await open(script(), spy: spy)
            let old = try #require(hosted.probe.downloads)
            old.seasonStart()
            await settleLong { old.season.isPresented }
            try await switchToB(hosted)
            old.season.confirm()                                // verspätete Bestätigung
            await settle()
            #expect(spy.enqueues.isEmpty, "A's Bestätigung reiht nach dem Wechsel nichts ein")
            // Späte Antwort: Netzlage hängt, Wechsel, Freigabe.
            spy.holdNetwork(true)
            let current = try #require(hosted.probe.downloads)
            current.seasonStart()
            await settle()
            try await pick(hosted, "a")()
            await settleLong { page(hosted)?.seriesStreamID == "a" && page(hosted)?.phase == .loaded }
            spy.releaseNetwork()
            await settle()
            #expect(!current.season.isPresented, "die späte Antwort öffnet auf der ersetzten Seite nichts")
            #expect(spy.enqueues.isEmpty)
            await hosted.close()
        }
    }

    @Test func hs21StaffelLoeschenBestaetigungspflichtigVerfaelltMitDemWechsel() async throws {
        try await withDebugGate(true) {
            let spy = SeriesDownloadSpy()
            let hosted = try await open(script(), spy: spy, seed: { container, _ in try failedDownload(container, stream: 121) })
            let old = try #require(hosted.probe.downloads)
            old.seasonRemove()
            await settleLong { old.season.isPresented }
            #expect(old.season.isPresented, "Löschen braucht die Bestätigung")
            try await switchToB(hosted)
            old.season.confirm()
            await settle()
            #expect(spy.removals.isEmpty, "die verspätete Bestätigung löscht nichts")
            await hosted.close()
        }
    }

    @Test func hs21EinAngenommenerAuftragFuerALaeuftNachDemWechselWeiter() async throws {
        try await withDebugGate(true) {
            let spy = SeriesDownloadSpy()
            let hosted = try await open(script(), spy: spy)
            let old = try #require(hosted.probe.downloads)
            old.startEpisode("121")
            await settleLong { old.prompt.isPresented }
            old.prompt.confirm(allowsCellular: false)           // angenommen, noch vor dem Wechsel
            await settleLong { !spy.enqueues.isEmpty }
            try await switchToB(hosted)
            await settle()
            #expect(spy.enqueues.count == 1 && spy.enqueues.first?.streamID == "121", "der Auftrag behält A's Folge")
            await hosted.close()
        }
    }

    // MARK: - A8

    @Test func a8MehrdeutigerXtreamTitelStartetDieFolgeDirektOhneDetailseite() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let generation = UUID()
        let source = sourceSnapshot.id
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(generation, for: .series)
        container.mainContext.insert(meta)
        for id in ["1", "2"] {
            container.mainContext.insert(CachedChannel(
                streamID: id, name: "Doppelte Serie", groupTitle: "G", kind: .series, sourceID: source, generation: generation
            ))
        }
        try container.mainContext.save()
        let found = try ChannelFetch.readConsistently(sourceID: source, kind: .series, in: container.mainContext) { active in
            try container.mainContext.fetch(ChannelFetch.seriesByExactTitle(
                scope: ChannelFetch.Scope(sourceID: source, kind: .series, activeGeneration: active),
                title: "Doppelte Serie", limit: 2
            ))
        }
        // Die Regel der Weiterschauen-Weiche: genau ein Treffer öffnet das Detail, mehrere starten die Folge direkt.
        #expect(found.count == 2, "zwei Treffer gelten als mehrdeutig: `playEpisode(row)` statt `seriesTarget`")
    }

    // MARK: - HM9: Merken beim Start (B-908 P4e-1, Plan §28.8)

    @Test func hm9XtreamStartMerktDieFassungDerSeiteEinmalUndNurUnterIhremBesuch() async throws {
        try await withDebugGate(true) {
            let caught = PlaybackMemoHostedTests.Catch()
            let hosted = try await open(script())
            hosted.probe.remember = caught.seam
            let start = try #require(hosted.probe.playEpisode)
            start("111", .automatic)
            let began = try #require(hosted.probe.began)
            began(nil)
            began(nil)
            #expect(caught.calls.count == 1 && caught.calls.first?.anchor == .stream("a"), "einmal, Anker der gezeigten Serie")
            // Ein zweiter Start, dann Wechsel auf B: Der alte Rückruf gehört einem ersetzten Besuch.
            start("111", .automatic)
            let stale = try #require(hosted.probe.began)
            try await switchToB(hosted)
            stale(nil)
            #expect(caught.calls.count == 2 && caught.calls.last?.anchor == .stream("b"), "nur die Wahl, nicht der alte Start")
            await hosted.close()
        }
    }
}

final class SeriesMDBListKeychain: CredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UUID: Data] = [:]
    func save(credentialRef: UUID, secret: Data) throws { lock.withLock { storage[credentialRef] = secret } }
    func load(credentialRef: UUID) throws -> Data {
        try lock.withLock {
            guard let data = storage[credentialRef] else { throw KeychainCredentialStoreError.notFound }
            return data
        }
    }
    func delete(credentialRef: UUID) { lock.withLock { _ = storage.removeValue(forKey: credentialRef) } }
    func put(_ key: String?) { lock.withLock { storage[MDBListKeyConfiguration.keyRef] = key.map { Data($0.utf8) } } }
}

#endif
