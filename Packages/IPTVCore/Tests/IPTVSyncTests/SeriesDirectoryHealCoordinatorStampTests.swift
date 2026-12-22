#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// B-908 P7-3b-2 (Plan §31.8, NA1 bis NA8): Der Auslöser des Nachstempelns im `SeriesDirectoryHealCoordinator` und sein
/// Gedächtnis (Schlüssel je Klasse). Alle Tore und der Nutzerschalter sind ausdrücklich gebunden; die Titel-Heilung ist
/// eine leere Naht. Läuft unter der seriellen Stempel-Gruppe (NA5 zählt den prozessweiten Listen-Zähler).
extension WatchProgressTitleStamp {
    @Suite("Nachstempel-Auslöser (B-908 P7-3b-2)") struct NachstempelAusloeser: NachstempelBed, StampTestBed {
        private static let all: Set<TitleStamping.StampClass> = [.film, .streamFavorite, .xtreamEpisode]

        /// Xtream-Welt mit je einer Altzeile für alle drei Klassen: Film „11“ (mit Favorit) und Folge „501“ der Serie „P1“.
        func world() throws -> TitleWorld {
            let world = try TitleWorld(kind: .xtream)
            try world.channel("11", kind: .vod)
            try world.progress("11", kind: .vod)
            try world.favorite("11", kind: .vod)
            try world.channel("P1", kind: .series)
            try edit(world) { context in
                context.insert(CachedSeriesEpisodeList(
                    sourceID: world.source, seriesID: "P1",
                    payload: Data(WatchProgressTitleStamp.list(#"{"id":501,"episodeNum":3}"#).utf8)
                ))
            }
            try world.progress("501", kind: .series)
            return world
        }

        /// Ein Auslöser samt Abschluss des Auftrags (Heilung, Nachstempeln, Übernahme).
        func trigger(
            _ coordinator: SeriesDirectoryHealCoordinator, _ world: TitleWorld, quiesce: ActivityQuiesce = ActivityQuiesce(),
            switchOn: Bool = true, stampGate: Bool = true, wait: Bool = true, configure: (inout Probe) -> Void = { _ in }
        ) async throws {
            let suite = "ausloeser-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            TitleGroupingUserSetting.setEnabled(switchOn, in: defaults)
            var probe = Probe()
            probe.defaults = .init(value: defaults)
            configure(&probe)
            await ActivityQuiesce.$current.withValue(quiesce) {
                await TitleGroupingReleaseGate.$testOverride.withValue(true) {
                    await TitleStampingReleaseGate.$testOverride.withValue(stampGate) {
                        await TitleGroupingReadGate.$testOverride.withValue(true) {
                            await Probe.$current.withValue(probe) {
                                await coordinator.ensureHealed(container: world.container, sourceID: world.source)
                                if wait { await coordinator.waitForTitleWork(world.source) }
                            }
                        }
                    }
                }
            }
        }

        func plans(_ events: NachstempelLog<TitleStamping.Seam>) -> Int { events.values.filter { $0 == .plan }.count }

        func editMeta(_ world: TitleWorld, _ change: (CachedSourceMeta) -> Void) throws {
            try edit(world) { context in
                for meta in try context.fetch(FetchDescriptor<CachedSourceMeta>()) { change(meta) }
            }
        }

        /// Der Standard-Koordinator: leere Heilung, echtes Nachstempeln.
        func coordinator(calls: NachstempelLog<Int>? = nil) -> SeriesDirectoryHealCoordinator {
            SeriesDirectoryHealCoordinator(titleHeal: { _, _, _ in }, titleStamp: { container, source, skipping in
                calls?.add(1)
                return try await SeriesDirectoryHealCoordinator.liveTitleStamp(
                    container: container, sourceID: source, skipping: skipping
                )
            })
        }

        // MARK: - NA1 bis NA4: Auslöser

        @Test func na1EinLaufJeQuelleAuchBeiZweiAusloesern() async throws {
            let world = try world()
            let calls = NachstempelLog<Int>()
            let started = TestSignal()
            let release = TestSignal()
            let coordinator = SeriesDirectoryHealCoordinator(
                titleHeal: { _, _, _ in await started.open(); await release.wait() },
                titleStamp: { _, _, _ in calls.add(1); return TitleStamping.Report() }
            )
            let first = Task { try await trigger(coordinator, world) }
            await started.wait()
            try await trigger(coordinator, world, wait: false)
            await release.open()
            try await first.value
            #expect(calls.values.count == 1, "zwei Auslöser, ein Lauf")
        }

        @Test func na2BeginImportBrichtDenLaufAbUndWartet() async throws {
            let world = try world()
            let started = TestSignal()
            let sawCancel = NachstempelLog<Bool>()
            let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, _ in }, titleStamp: { _, _, _ in
                await started.open()
                for _ in 0..<3_000 where !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
                sawCancel.add(Task.isCancelled)
                throw CancellationError()
            })
            let run = Task { try await trigger(coordinator, world) }
            await started.wait()
            await coordinator.beginImport(sourceID: world.source)
            #expect(sawCancel.values == [true], "beginImport kehrt erst zurück, wenn der Lauf beendet ist")
            await coordinator.endImport(sourceID: world.source)
            try await run.value
            #expect(await coordinator.stampedClassesForTest(world.source).isEmpty)
        }

        @Test func na3ResetSperrtDenStartUndCancelInFlightWorkBrichtAb() async throws {
            let world = try world()
            let calls = NachstempelLog<Int>()
            let gate = ActivityQuiesce()
            let started = TestSignal()
            let release = TestSignal()
            let blocked = SeriesDirectoryHealCoordinator(
                titleHeal: { _, _, _ in await started.open(); await release.wait() },
                titleStamp: { _, _, _ in calls.add(1); return TitleStamping.Report() }
            )
            let run = Task { try await trigger(blocked, world, quiesce: gate) }
            await started.wait()
            gate.engage()
            await release.open()
            try await run.value
            #expect(calls.values.isEmpty, "unter dem Reset startet kein Lauf")

            let running = TestSignal()
            let sawCancel = NachstempelLog<Bool>()
            let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, _ in }, titleStamp: { _, _, _ in
                await running.open()
                for _ in 0..<3_000 where !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
                sawCancel.add(Task.isCancelled)
                throw CancellationError()
            })
            let second = Task { try await trigger(coordinator, world) }
            await running.wait()
            await coordinator.cancelInFlightWork()
            #expect(sawCancel.values == [true])
            try await second.value
        }

        @Test func na4AbbruchZwischenStapelnLaesstKeineHalbeZeileUndMerktNichts() async throws {
            let world = try TitleWorld(kind: .xtream)
            for id in ["11", "12", "13"] {
                try world.channel(id, kind: .vod)
                try world.progress(id, kind: .vod)
            }
            let coordinator = coordinator()
            let once = OnceFlag()
            var limits = TitleStamping.Limits()
            limits.batchSize = 1
            try await trigger(coordinator, world) { probe in
                probe.limits = limits
                probe.afterSave = { _ in
                    guard once.take() else { return }
                    Task { await coordinator.cancelInFlightWork() }
                    // Der Abbruch landet, bevor der nächste Stapel beginnt (der Haken läuft im Auftrag selbst).
                    for _ in 0..<5_000 where !Task.isCancelled { usleep(1_000) }
                }
            }
            let stamped = try world.progressRows().filter { $0.titleKey != nil }.count
            #expect(stamped == 1, "ein gespeicherter Stapel bleibt, die übrigen Zeilen bleiben unberührt")
            #expect(await coordinator.stampedClassesForTest(world.source).isEmpty, "ein Abbruch merkt nichts")
            let events = NachstempelLog<TitleStamping.Seam>()
            try await trigger(coordinator, world) { $0.fetched = { events.add($0) } }
            #expect(plans(events) > 0, "der nächste Auslöser versucht es erneut")
            #expect(try world.progressRows().allSatisfy { $0.titleKey != nil })
        }

        // MARK: - NA5 bis NA8: Gedächtnis

        @Test func na5GleicheSchluesselUeberspringenNeuerSchluesselLeertNurDieKlasse() async throws {
            let world = try world()
            let coordinator = coordinator()
            let events = NachstempelLog<TitleStamping.Seam>()
            func run() async throws -> Int {
                let before = plans(events)
                try await trigger(coordinator, world) { $0.fetched = { events.add($0) } }
                return plans(events) - before
            }
            #expect(try await run() == 3, "erster Lauf: alle drei Klassen")
            #expect(await coordinator.stampedClassesForTest(world.source) == Self.all)
            #expect(try await run() == 0, "gleiche Schlüssel: nichts geplant")

            SeriesEpisodeListEpoch.bump()
            #expect(try await run() == 1, "neue Listen-Epoche: nur die Xtream-Folgen")

            try editMeta(world) { $0.setActiveChannelGeneration(UUID(), for: .vod) }
            #expect(try await run() == 2, "neue Generation der Filme: Film und Stream-Favorit, nicht die Folgen")
            #expect(try await run() == 0)
            #expect(await coordinator.stampedClassesForTest(world.source) == Self.all)
        }

        @Test func na6AlleKlassenSattGleicherSchluesselKeinLaufKeineAbfrage() async throws {
            let world = try world()
            let calls = NachstempelLog<Int>()
            let coordinator = coordinator(calls: calls)
            try await trigger(coordinator, world)
            let events = NachstempelLog<TitleStamping.Seam>()
            try await trigger(coordinator, world) { $0.fetched = { events.add($0) } }
            #expect(calls.values.count == 1)
            #expect(events.values.isEmpty, "keine Abfrage")
        }

        @Test func na7NichtAktuellerStempelUndGenerationswechselWerdenNieGemerkt() async throws {
            let world = try world()
            let coordinator = coordinator()
            let events = NachstempelLog<TitleStamping.Seam>()
            try editMeta(world) { $0.setTitleKeyVersion(0, for: .vod) }
            for expected in [3, 2] {
                let before = plans(events)
                try await trigger(coordinator, world) { $0.fetched = { events.add($0) } }
                #expect(plans(events) - before == expected, "ohne aktuellen Stempel läuft jeder Auslöser wieder (nur die Folgen sind satt)")
                #expect(await coordinator.stampedClassesForTest(world.source) == [.xtreamEpisode])
            }
            try editMeta(world) { $0.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod) }
            // Generationswechsel mitten im Lauf: der Schlüssel der Erfassung ist danach überholt.
            let once = OnceFlag()
            try await trigger(coordinator, world) { probe in
                probe.afterPlan = { if once.take() { try? self.editMeta(world) { $0.setActiveChannelGeneration(UUID(), for: .vod) } } }
            }
            #expect(await coordinator.stampedClassesForTest(world.source) == [.xtreamEpisode], "Film und Favorit nicht gemerkt")
            let before = plans(events)
            try await trigger(coordinator, world) { $0.fetched = { events.add($0) } }
            #expect(plans(events) - before == 2)
            #expect(await coordinator.stampedClassesForTest(world.source) == Self.all)
        }

        @Test func na8GedeckelterLaufMachtInDerSitzungKeinenZweitenSchreibendenLauf() async throws {
            let world = try TitleWorld(kind: .xtream)
            for id in ["11", "12", "13"] {
                try world.channel(id, kind: .vod)
                try world.progress(id, kind: .vod)
            }
            let calls = NachstempelLog<Int>()
            let coordinator = coordinator(calls: calls)
            var limits = TitleStamping.Limits()
            limits.stampCap = 1
            try await trigger(coordinator, world) { $0.limits = limits }
            #expect(try world.progressRows().filter { $0.titleKey != nil }.count == 1)
            try await trigger(coordinator, world) { $0.limits = limits }
            #expect(calls.values.count == 1, "gleicher Schlüssel: kein zweiter Lauf")
            #expect(try world.progressRows().filter { $0.titleKey != nil }.count == 1, "der Rest folgt beim nächsten Start")
        }
    }
}

extension WatchProgressTitleStamp.NachstempelAusloeser {
    private func ausgefallenerFilm(_ world: TitleWorld) async throws {
        let holder = StampHolder()
        let before = StampOutageCounter.shared.value(sourceID: world.source)
        try await holder.start(world.source)
        do {
            try await play(world, "12", .vod, claim: claim(film: "12", in: world))
        } catch {
            await holder.release()
            throw error
        }
        await holder.release()
        #expect(try fields(world, "12") == .none)
        #expect(StampOutageCounter.shared.value(sourceID: world.source) == before + 1)
    }

    @Test func sattPlusAusfallPlantNurFortschritteNeu() async throws {
        for kind in [SourceKind.xtream, .m3uURL] {
            let world = try TitleWorld(kind: kind)
            let coordinator = coordinator()
            try await trigger(coordinator, world)
            try world.channel("12", kind: .vod)
            try await ausgefallenerFilm(world)
            let events = NachstempelLog<TitleStamping.Seam>()
            try await trigger(coordinator, world) { $0.fetched = { events.add($0) } }
            #expect(plans(events) == 2)
            #expect(try key(world, progress: "12") != nil)
            try await trigger(coordinator, world) { $0.fetched = { events.add($0) } }
            #expect(plans(events) == 2)
        }
    }

    @Test func ausfallImImportWirdNachImportEndeNachgeholt() async throws {
        let world = try world()
        let coordinator = coordinator()
        try await trigger(coordinator, world)
        try world.channel("12", kind: .vod)
        await coordinator.beginImport(sourceID: world.source)
        try await ausgefallenerFilm(world)
        try await trigger(coordinator, world)
        #expect(try key(world, progress: "12") == nil)
        await coordinator.endImport(sourceID: world.source)
        try await trigger(coordinator, world)
        #expect(try key(world, progress: "12") != nil)
    }

    @Test func ausfallNachDerPlanungVerhindertDieUebernahmeDerFortschritte() async throws {
        let world = try world()
        let coordinator = coordinator()
        try await trigger(coordinator, world) { probe in
            probe.afterPlan = { StampOutageCounter.shared.note(sourceID: world.source) }
        }
        #expect(await coordinator.stampedClassesForTest(world.source) == [.streamFavorite])
        let events = NachstempelLog<TitleStamping.Seam>()
        try await trigger(coordinator, world) { $0.fetched = { events.add($0) } }
        #expect(plans(events) == 2)
    }

    @Test func besetzteKlammerWirdNichtGemerkt() async throws {
        let world = try world()
        let first = OnceFlag()
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, _ in }, titleStamp: { container, source, skipping in
            if first.take() {
                var report = TitleStamping.Report()
                report.keys = try TitleStamping.currentKeys(sourceID: source, in: ModelContext(container))
                report.windowEpoch = ImportActivityRegistry.shared.windowEpoch(sourceID: source)
                report.ended = .busy
                return report
            }
            return try await SeriesDirectoryHealCoordinator.liveTitleStamp(container: container, sourceID: source, skipping: skipping)
        })
        try await trigger(coordinator, world)
        #expect(await coordinator.stampedClassesForTest(world.source).isEmpty)
        try await trigger(coordinator, world)
        #expect(try key(world, progress: "11") != nil)
    }
}
#endif
