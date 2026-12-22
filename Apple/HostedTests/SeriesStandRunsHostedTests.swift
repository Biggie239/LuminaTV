import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVMetadata
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Läufe, Aufträge und Sitzungsspeicher der Xtream-Seite** (B-908 P5d-4, Plan §29.29.4):
/// ES-H9, ES-H10, ES-H11, ES-O1, ES-O2, ES-O3, ES-O4 [X].
@Suite(.serialized)
@MainActor
struct SeriesStandRunsHostedTests: SeriesStandWorld {
    let sourceSnapshot = SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Prüf-Xtream", credentialRef: nil, createdAt: Date())

    private func stand(_ streamID: String, _ position: Double, _ finished: Bool) -> TitleEpisodeStand {
        TitleEpisodeStand(
            streamID: streamID, positionSeconds: position, durationSeconds: 1_800,
            updatedAt: standBaseDate.addingTimeInterval(100), finished: finished
        )
    }

    @Test func esH9FassungswechselBeiAngehaltenemLeserSchreibtNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], waitsForRead: false, holds: [.afterReader]
            )
            await settleLong { rig.recorder.gate(.afterReader).heldCount == 1 }
            await settleLong { rig.probe.frames.last?.presentation != nil }
            try pick(rig.hosted, "b")()
            await settleLong { shownSeries(rig.hosted) == "b" }
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishes >= 2 }
            #expect(rig.recorder.finishOutcomes.filter { !$0 }.count == 1)
            #expect(rig.recorder.finishOutcomes.filter { $0 }.count >= 1)
            #expect(rig.recorder.overlayBuilds == 0)
            #expect(page(rig.hosted)?.seriesStreamID == "b")
        }
    }

    @Test func esH10ZweiterEinstiegBeiAngehaltenemLeserDieAlteHuelleBeginntNichtMehr() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], waitsForRead: false, holds: [.beforeBegin]
            )
            await settleLong { rig.recorder.gate(.beforeBegin).heldCount >= 1 }
            let beginsBefore = rig.recorder.begins
            rig.hosted.navigator.snapshot = seriesRow("b")
            await settleLong { shownSeries(rig.hosted) == "b" }
            rig.recorder.gate(.beforeBegin).release()
            await settleLong { page(rig.hosted)?.phase == .loaded && rig.recorder.finishes >= 1 }
            await settle()
            // Nur die neue Hülle beginnt; die alte scheitert an `orderHolds` vor `begin`.
            #expect(rig.recorder.begins == beginsBefore + 1)
            #expect(rig.recorder.reads == 1)
        }
    }

    @Test func esH11ZweiLaeufeVertauschtDerAeltereWirdVerworfen() async throws {
        try await withDebugGate(true) {
            let first = TitleEpisodeStandReading(foreign: [EpisodeNumbering(season: 1, episode: 1)!: stand("2011", 0, true)])
            let second = TitleEpisodeStandReading(foreign: [EpisodeNumbering(season: 1, episode: 2)!: stand("2012", 900, false)])
            let latch = StandReaderLatch(readings: [1: first, 2: second])
            let rig = try await standRig(rows: [], waitsForRead: false, reader: latch.read)
            await settleLong { latch.callCount == 1 }
            rig.hosted.model.noteCatalogChanged()
            latch.release(1)
            await settleLong { latch.callCount >= 2 }
            latch.release(2)
            await settleLong { rig.recorder.finishes >= 2 }
            #expect(rig.recorder.finishOutcomes.first == false)
            #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == nil)
            #expect(positionShown(rig, episodeStreamID("a", 1, 2)) == 900)
        }
    }

    @Test func esO1AlterAuftragMutiertVorDemErstenBeginNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], waitsForRead: false, holds: [.beforeBegin]
            )
            await settleLong { rig.recorder.gate(.beforeBegin).heldCount == 1 }
            let beginsBefore = rig.recorder.begins
            rig.probe.reload?()
            await settleLong { rig.recorder.gate(.beforeBegin).heldCount >= 2 }
            rig.recorder.gate(.beforeBegin).release()
            await settleLong { rig.recorder.runEnds >= 2 && rig.recorder.finishes >= 1 }
            // Genau ein `begin` (für den neuen Lauf); der alte Lauf mutierte nichts.
            #expect(rig.recorder.begins == beginsBefore + 1)
        }
    }

    @Test func esO2AuftragNachDemLeserErsetztSchreibtNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], waitsForRead: false, holds: [.afterReader]
            )
            await settleLong { rig.recorder.gate(.afterReader).heldCount == 1 }
            rig.probe.reload?()
            await settleLong { rig.recorder.gate(.afterReader).heldCount >= 2 }
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishes >= 2 }
            #expect(rig.recorder.finishOutcomes.filter { !$0 }.count == 1)
            #expect(rig.recorder.finishOutcomes.filter { $0 }.count >= 1)
        }
    }

    @Test func esO3KeineWiederholungWennDerBesuchVorDemZweitenAufrufErsetztWurde() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], waitsForRead: false, holds: [.afterReader, .beforeRetry]
            )
            await settleLong { rig.recorder.gate(.afterReader).heldCount == 1 }
            await settleLong { rig.probe.frames.last?.presentation != nil }
            // Stempel ändern → erster Versuch wird abgelehnt und läuft bis `beforeRetry`.
            rig.hosted.model.noteCatalogChanged()
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.gate(.beforeRetry).heldCount == 1 }
            let readsBefore = rig.recorder.reads
            try pick(rig.hosted, "b")()
            await settleLong { shownSeries(rig.hosted) == "b" }
            rig.recorder.gate(.beforeRetry).release()
            await settleLong { rig.recorder.runEnds >= 2 }
            // Die ersetzte Seite macht keine Wiederholung; nur die neue Seite B liest einmal.
            #expect(rig.recorder.reads == readsBefore + 1)
        }
    }

    /// **ES-O4 [X]:** Sitzungsspeicher-Weg: Die Katalogzahl ändert sich während der Standlesung (wie beim Import samt
    /// `noteCatalogChanged`). Der gehaltene 2-Folgen-Stand wird verworfen, das Stand-Fach entwertet und der Rückfall auf
    /// `loadSeries` liest den Folgenstand mit der frischen 3-Folgen-Liste neu — eine dort neu hinzugekommene, einzeln
    /// gesperrte Folge 3 (F9) bekommt keinen fremden Stand (Plan §29.29.2 C).
    @Test func esO4SitzungsspeicherKatalogzahlAendertSichWaehrendDerStandlesungNichtsUebernommen() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let lockedEpisode3 = episodeStreamID("a", 1, 3)
            model.lockList = try #require(ContentLockList(
                locksRecognizedAdult: true,
                lockedChannels: [LockedChannelKey(sourceID: sourceSnapshot.id, kind: .series, streamID: lockedEpisode3)]
            ))
            model.relock()
            let generation = DetailCatalogGeneration()
            let cachedInfo = seriesInfo(base: 1_000, seasons: [1: 2])
            let freshInfo = seriesInfo(base: 1_000, seasons: [1: 3])
            let rig = try await standRig(
                rows: [
                    .init(number: 1, position: 0, finished: true),
                    .init(number: 3, position: 0, finished: true)
                ],
                seasons: [1: 3], model: model, waitsForRead: false, holds: [.afterReader], generation: generation,
                beforeHost: { _, store in
                    store.store(
                        .init(info: cachedInfo, tmdb: nil),
                        for: sessionKey("a"),
                        generation: store.currentCatalogGeneration(for: sourceSnapshot.id)
                    )
                }
            )
            rig.script.set(freshInfo, for: "a")
            // Der Sitzungsspeicher-Weg startet die Standlesung, ohne `loadSeries` zu rufen.
            await settleLong { rig.recorder.gate(.afterReader).heldCount == 1 }
            #expect(rig.script.calls.isEmpty)
            // Während der Standlesung ändert sich die Katalogzahl des Sitzungsspeichers und der Katalogzähler des Modells.
            generation.bump(sourceID: sourceSnapshot.id)
            rig.hosted.model.noteCatalogChanged()
            rig.recorder.gate(.afterReader).release()
            await settleLong {
                page(rig.hosted)?.phase == .loaded
                    && rig.script.calls == ["a"]
                    && rig.recorder.reads >= 3
            }
            // Der gehaltene 2-Folgen-Stand wurde verworfen; die frische 3-Folgen-Liste las den Stand neu und hält F9 ein.
            #expect(page(rig.hosted)?.visibleEpisodes.count == 3)
            #expect(rig.script.calls == ["a"])
            #expect(rig.recorder.reads >= 3)
            #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == true)
            #expect(finishedShown(rig, lockedEpisode3) == nil)
        }
    }
}
#endif
