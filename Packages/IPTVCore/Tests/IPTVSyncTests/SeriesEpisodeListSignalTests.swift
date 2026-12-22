import Testing
import Foundation
import Observation
import SwiftData
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-908 P5d-1 (Plan §29.29.4, SI1 bis SI3; Entscheid E17): Das Signal nach dem Speichern einer Folgenliste.
///
/// Zähler und Signal sind **prozessweit**; andere Suiten speichern parallel Listen. Ein Test misst deshalb die Änderung
/// um seine eigene Operation und wiederholt sie höchstens fünfmal, wenn ein fremder Schreiber dazwischenfunkte (erkennbar
/// an einer anderen Änderung als der erwarteten). Ein Fehler der Regel selbst zeigt sich in jedem Durchgang.
@MainActor @Suite struct SeriesEpisodeListSignalTests {
    private static let panelJSON = """
    {"info": {"name": "Serie"}, "episodes": {"1": [
      {"id": "101", "episode_num": 1, "title": "Pilot", "container_extension": "mkv", "season": 1}]}}
    """

    private func info() throws -> XtreamSeriesInfo {
        try JSONDecoder().decode(XtreamSeriesInfo.self, from: Data(Self.panelJSON.utf8))
    }

    private struct Rig {
        let container: ModelContainer
        let source: UUID
        let cache: SeriesEpisodeListCache
    }

    private func makeRig() throws -> Rig {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = UUID()
        try seedSource(sourceID: source, kind: .xtream, in: container)
        return Rig(container: container, source: source, cache: SeriesEpisodeListCache.make(modelContainer: container))
    }

    private struct Counters: Equatable { var epoch: Int; var signal: Int }

    private func counters() -> Counters {
        Counters(epoch: SeriesEpisodeListEpoch.current, signal: SeriesEpisodeListSignal.shared.generation)
    }

    /// Bereitet je Durchgang vor (`setup`, nicht gemessen), führt dann die Operation aus und besteht, sobald **ein** Durchgang
    /// genau die erwartete Änderung zeigt — höchstens fünf Durchgänge.
    private func expectChange<Prepared>(
        _ expected: Counters, _ comment: String, sourceLocation: SourceLocation = #_sourceLocation,
        setup: (Int) async throws -> Prepared, operation: (Prepared) async throws -> Void
    ) async throws {
        var last = Counters(epoch: 0, signal: 0)
        for attempt in 0..<5 {
            let prepared = try await setup(attempt)
            let before = counters()
            try await operation(prepared)
            let after = counters()
            last = Counters(epoch: after.epoch - before.epoch, signal: after.signal - before.signal)
            if last == expected { return }
        }
        Issue.record(
            "\(comment): erwartet Epoche +\(expected.epoch) und Signal +\(expected.signal), zuletzt +\(last.epoch)/+\(last.signal)",
            sourceLocation: sourceLocation
        )
    }

    @Test func si1ErfolgreichesSpeichernLaesstDasSignalUmEinsSteigenNachDerListengeneration() async throws {
        try await expectChange(Counters(epoch: 1, signal: 1), "ein Speichern, ein Anstieg") { _ in
            try makeRig()
        } operation: { rig in
            try await rig.cache.store(try info(), sourceID: rig.source, seriesID: "s")
        }

        // Reihenfolge: Wenn der Wecker auslöst, steht der Zähler schon höher (Neuzeichnen sieht die neue Generation).
        var woke = false
        for attempt in 0..<5 where !woke {
            let box = EpochBox()
            let before = SeriesEpisodeListEpoch.current
            withObservationTracking {
                _ = SeriesEpisodeListSignal.shared.generation
            } onChange: {
                box.set(SeriesEpisodeListEpoch.current)
            }
            let rig = try makeRig()
            try await rig.cache.store(try info(), sourceID: rig.source, seriesID: "o\(attempt)")
            woke = (box.value ?? -1) >= before + 1
        }
        #expect(woke, "beim Auslösen des Weckers ist die Listengeneration schon gestiegen")
    }

    @Test func si2AbgelehntesSpeichernLaesstZaehlerUndSignalUnberuehrt() async throws {
        let late = Date(), early = late.addingTimeInterval(-60)
        try await expectChange(Counters(epoch: 0, signal: 0), "abgelehnt: nichts") { _ in
            let rig = try makeRig()
            // Der jüngere Auftrag steht schon (nicht gemessen).
            try await rig.cache.store(try info(), sourceID: rig.source, seriesID: "r", requestedAt: late)
            return rig
        } operation: { rig in
            try await rig.cache.store(try info(), sourceID: rig.source, seriesID: "r", requestedAt: early)
        }
        // Positivprobe an derselben Bühne: Mit einem jüngeren Auftrag wird geschrieben und gezählt.
        try await expectChange(Counters(epoch: 1, signal: 1), "jünger: geschrieben") { _ in
            let rig = try makeRig()
            try await rig.cache.store(try info(), sourceID: rig.source, seriesID: "r", requestedAt: early)
            return rig
        } operation: { rig in
            try await rig.cache.store(try info(), sourceID: rig.source, seriesID: "r", requestedAt: late)
        }
    }

    @Test func si3SpeichernMitVerdraengungLaesstDasSignalGenauEinmalSteigen() async throws {
        let capacity = ChannelCacheRepository.seriesEpisodeListCapacity
        try await expectChange(Counters(epoch: 1, signal: 1), "Verdrängung im selben Vorgang: ein Anstieg") { _ in
            let rig = try makeRig()
            let payload = SeriesEpisodeListPayload(try info())
            let repository = ChannelCacheRepository.make(modelContainer: rig.container)
            let base = Date().addingTimeInterval(-1_000_000)
            // Das Auffüllen läuft am Repository vorbei: Es zählt weder Epoche noch Signal.
            for index in 0..<capacity {
                try await repository.storeSeriesEpisodeList(
                    payload, sourceID: rig.source, seriesID: "f\(index)", fetchedAt: base.addingTimeInterval(TimeInterval(index))
                )
            }
            return rig
        } operation: { rig in
            try await rig.cache.store(try info(), sourceID: rig.source, seriesID: "neu")
            let context = ModelContext(rig.container)
            #expect(try context.fetchCount(FetchDescriptor<CachedSeriesEpisodeList>()) == capacity, "die älteste Liste wurde verdrängt")
            let oldest = try context.fetch(FetchDescriptor<CachedSeriesEpisodeList>(predicate: #Predicate { $0.seriesID == "f0" }))
            #expect(oldest.isEmpty, "gerade die älteste")
        }
    }
}

private final class EpochBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Int?
    var value: Int? { lock.withLock { stored } }
    func set(_ value: Int) { lock.withLock { if stored == nil { stored = value } } }
}
