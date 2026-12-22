import Testing
import Foundation
import SwiftData
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-908 P4c-1 (Plan §26.15 A3): Der 30-Tage-Speicher der Folgenlisten ist eine eigene Schreibstelle. **Der jüngere
/// Ladeauftrag gewinnt** — nicht die später eintreffende Antwort: A₁ → B → A₂ mit vertauschter Antwort darf A₂ nicht
/// überschreiben; das Offline-Lesen danach liefert A₂.
@Suite struct SeriesEpisodeListRequestOrderTests {
    private static func fixture(_ title: String) -> Data {
        Data("""
        {"info": {"name": "Northern Lights"}, "episodes": {"1": [
          {"id": "70001", "episode_num": 1, "title": "\(title)", "container_extension": "mp4", "season": 1}]}}
        """.utf8)
    }

    /// Transport: Die erste Antwort je Serien-Kennung kann angehalten werden; sonst antwortet er sofort. Es zählen die
    /// Abrufe in der Reihenfolge ihres Starts.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [Data] = []
        private var failures: [Error?] = []
        private var holdFirst = false
        private var held: CheckedContinuation<Void, Never>?
        private var started = 0

        func script(_ answers: [Data], holdFirst: Bool = false) {
            lock.withLock { self.answers = answers; self.holdFirst = holdFirst; started = 0 }
        }
        func fail(with error: Error) { lock.withLock { failures = [error]; answers = [] } }
        var startedCount: Int { lock.withLock { started } }
        func release() { let c = lock.withLock { () -> CheckedContinuation<Void, Never>? in defer { held = nil }; return held }; c?.resume() }

        func next() async throws -> Data {
            // swiftlint:disable:next large_tuple
            let (index, hold, failure) = lock.withLock { () -> (Int, Bool, Error?) in
                defer { started += 1 }
                return (started, holdFirst && started == 0, failures.first ?? nil)
            }
            if hold { await withCheckedContinuation { c in lock.withLock { held = c } } }
            if let failure { throw failure }
            return lock.withLock { answers[min(index, answers.count - 1)] }
        }
    }

    private struct Rig {
        let container: ModelContainer
        let source: SourceSnapshot
        let gate: Gate
        let loader: CachedSeriesEpisodeLoader
        let cache: SeriesEpisodeListCache
    }

    private func makeRig() throws -> Rig {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let ref = UUID()
        let source = SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Test", credentialRef: ref, createdAt: Date())
        try seedSource(source, in: container)
        let store = InMemoryCredentialStore()
        try store.save(
            credentialRef: ref,
            secret: XtreamCredentialPayload(host: "provider.example", port: 8080, username: "u", password: "p", https: false).encoded()
        )
        let gate = Gate()
        let cache = SeriesEpisodeListCache.make(modelContainer: container)
        return Rig(
            container: container, source: source, gate: gate,
            loader: CachedSeriesEpisodeLoader(
                base: SeriesEpisodeLoader(transport: HTTPTransport { _ in try await gate.next() }, store: store), cache: cache
            ),
            cache: cache
        )
    }

    private func title(_ rig: Rig, _ series: String) async throws -> String? {
        try await rig.cache.cached(sourceID: rig.source.id, seriesID: series)?.info.episodesBySeasonNumber[1]?.first?.title
    }

    @Test func aErsterAbrufTrifftNachAZweitemEinUndUeberschreibtNichts() async throws {
        let rig = try makeRig()
        rig.gate.script([Self.fixture("erste"), Self.fixture("zweite")], holdFirst: true)
        // A₁ startet und wird angehalten; in der Zwischenzeit lädt eine andere Serie B, dann startet A₂ und endet zuerst.
        let first = Task { try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source) }
        while rig.gate.startedCount < 1 { try await Task.sleep(for: .milliseconds(5)) }
        _ = try await rig.loader.loadSeriesInfo(seriesID: "43", source: rig.source)
        _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        let before = try await title(rig, "42")
        #expect(before == "zweite")
        rig.gate.release()
        _ = try await first.value
        // Die vertauschte, ältere Antwort schreibt nichts; Offline kommt A₂ heraus.
        rig.gate.fail(with: URLError(.notConnectedToInternet))
        let offline = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        #expect(offline.storedAt != nil)
        #expect(offline.info.episodesBySeasonNumber[1]?.first?.title == "zweite")
    }

    @Test func einEintragOhneRequestedAtGiltAlsAelter() async throws {
        let rig = try makeRig()
        let info = try JSONDecoder().decode(XtreamSeriesInfo.self, from: Self.fixture("alt"))
        try await rig.cache.store(info, sourceID: rig.source.id, seriesID: "42")
        rig.gate.script([Self.fixture("neu")])
        _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        #expect(try await title(rig, "42") == "neu")
    }

    @Test func eineJuengereAnfrageSchlaegtDieAeltereBeimSchreibenUnabhaengigVonDerAnkunft() async throws {
        let rig = try makeRig()
        let newer = try JSONDecoder().decode(XtreamSeriesInfo.self, from: Self.fixture("jung"))
        let older = try JSONDecoder().decode(XtreamSeriesInfo.self, from: Self.fixture("alt"))
        let early = Date(timeIntervalSince1970: 1_000), late = Date(timeIntervalSince1970: 2_000)
        try await rig.cache.store(newer, sourceID: rig.source.id, seriesID: "42", requestedAt: late)
        try await rig.cache.store(older, sourceID: rig.source.id, seriesID: "42", requestedAt: early)
        #expect(try await title(rig, "42") == "jung")
        try await rig.cache.store(newer, sourceID: rig.source.id, seriesID: "42", requestedAt: late)
        #expect(try await title(rig, "42") == "jung", "gleiche Anfragezeit schreibt (kein Verlust)")
    }

    @Test func offlineMitAbgelaufenerListeBleibtEinFehler() async throws {
        let rig = try makeRig()
        let info = try JSONDecoder().decode(XtreamSeriesInfo.self, from: Self.fixture("alt"))
        try await rig.cache.store(
            info, sourceID: rig.source.id, seriesID: "42", fetchedAt: Date().addingTimeInterval(-31 * 86_400),
            requestedAt: Date().addingTimeInterval(-31 * 86_400)
        )
        rig.gate.fail(with: URLError(.notConnectedToInternet))
        await #expect(throws: SeriesLoadError.network(.notConnectedToInternet)) {
            _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        }
    }

    @Test func offlineNachAnbieterablehnungFaelltNichtZurueck() async throws {
        let rig = try makeRig()
        rig.gate.script([Self.fixture("gut")])
        _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        rig.gate.fail(with: URLError(.badServerResponse))
        await #expect(throws: SeriesLoadError.network(.badServerResponse)) {
            _ = try await rig.loader.loadSeriesInfo(seriesID: "42", source: rig.source)
        }
        // Der Speicher selbst bleibt unberührt.
        #expect(try await title(rig, "42") == "gut")
    }
}
