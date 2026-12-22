#if DEBUG
import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P5b-3a (Plan §29.23.5, Korrektur D7): Reset und Quellenlöschung gegen den Titel-Favoriten einer Serie, in beiden
/// Formen (`[X]`, `[M]`). Die Abläufe laufen an den echten Wegen (`AppResetEngine`, `AppResetEmergencyWipe`,
/// `SourceRepository.delete`); die Ordnung und der Endzustand je Reset-Art folgen `TitleFavoriteReset` (Film, P5b-2a):
/// TR2a bis TR2f (Reset nach der Annahme je Art), TR4a und TR4b (Quellenlöschung am Tor), TR5 (Stern zuerst, Löschung danach).
///
/// Die Suite hängt im seriellen Stamm der Stempel-Suiten (Gate-Generation, Schalter).
extension WatchProgressTitleStamp {
    @Suite("Titel-Favorit Serie, Reset und Quelle (B-908 P5b-3a)") struct TitleFavoriteSeriesReset {
        // MARK: - Der Reset beginnt im Abschnitt

        /// Wartet (nur im Haken, nur auf Quittungen und die Notfrist), bis `quiesce` gesperrt ist; danach beobachtet er ein
        /// kurzes Fenster lang, ob der Reset trotz des angemeldeten Abschnitts weiterkommt (einseitiger Nachweis).
        private static func awaitEngagedAndObserve(
            _ quiesce: ActivityQuiesce, advanced: @Sendable () -> Bool
        ) -> FavoriteResetObservation {
            var observation = FavoriteResetObservation()
            for _ in 0..<10_000 where quiesce.blockReason == nil { usleep(1_000) }
            observation.engaged = quiesce.blockReason != nil
            for _ in 0..<150 {
                if advanced() { observation.resetAdvancedDuringSection = true }
                usleep(1_000)
            }
            return observation
        }

        private func expectNoRowAndLock(_ bed: FavoriteBed, _ outcome: TitleFavoriteOutcome, _ what: String) throws {
            #expect(outcome == .rejected(.reset), "\(what)")
            #expect(try !bed.anchors().contains("11"), "\(what): keine Zeile dieses Tipps")
        }

        private func environment(_ form: TitleForm) throws -> (env: ResetTestEnvironment, bed: FavoriteBed) {
            let env = try ResetTestEnvironment()
            try env.seed()
            let bed = try FavoriteBed(
                container: env.container, source: env.sourceID, withSource: false, quiesce: env.quiesce, form: form
            )
            return (env, bed)
        }

        private func tapWhileResetBegins(
            _ env: ResetTestEnvironment, _ bed: FavoriteBed, engine: AppResetEngine, scope: AppResetScope?,
            expectEngineFailure: Bool = false
        ) async throws -> (outcome: TitleFavoriteOutcome, observation: FavoriteResetObservation) {
            let reset = Mutex<Task<Void, any Error>?>(nil)
            let observation = Mutex(FavoriteResetObservation())
            let (quiesce, participant, stateStore) = (env.quiesce, env.participant, env.stateStore)
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterAccept = {
                reset.withLock {
                    $0 = Task.detached {
                        try await ActivityQuiesce.$current.withValue(quiesce) { try await engine.run(scope: scope) }
                    }
                }
                let seen = Self.awaitEngagedAndObserve(quiesce) { participant.count > 0 || stateStore.load().isRunning }
                observation.withLock { $0 = seen }
            }
            let ticket = await bed.run { bed.ticket(.on) }
            let outcome = try await bed.set(ticket, probe: probe)
            let task = try #require(reset.withLock { $0 })
            if expectEngineFailure {
                await #expect(throws: AppResetError.self) { try await task.value }
            } else {
                try await task.value
            }
            return (outcome, observation.withLock { $0 })
        }

        // MARK: - TR2a bis TR2f

        @Test(arguments: [
            AppResetScope.own(broadcastWipesDeviceState: false), .remoteFull(number: 1), .remoteCleanup(number: 1)
        ], TitleForm.series)
        func tr2abcEinResetImAbschnittLaesstKeineZeileDiesesTippsUndRaeumtViaDeleteSynced(
            _ scope: AppResetScope, _ form: TitleForm
        ) async throws {
            let (env, bed) = try environment(form)
            let stale = await bed.run { bed.ticket(.on) }
            let engine = env.makeEngine(cursorStore: MemoryResetSignalCursorStore())
            let (outcome, seen) = try await tapWhileResetBegins(env, bed, engine: engine, scope: scope)
            try expectNoRowAndLock(bed, outcome, "\(scope)")
            #expect(seen.engaged)
            #expect(!seen.resetAdvancedDuringSection, "engage wartet auf den angemeldeten Abschnitt")
            #expect(try env.syncedCount() == 0)
            #expect(env.quiesce.mayStart())
            #expect(try await bed.set(stale) == .rejected(.reset), "ein Tipp von vor dem Reset kommt nicht mehr durch (Epoche)")
        }

        @Test(arguments: TitleForm.series)
        func tr2dEinFehlgeschlagenerResetLaesstDieSperreStehenUndKeinSchreibvorgangKommtDurch(_ form: TitleForm) async throws {
            let (env, bed) = try environment(form)
            let engine = env.makeEngine(files: FailingFileCleaner(), storeEraser: RecordingStoreEraser())
            let (outcome, seen) = try await tapWhileResetBegins(
                env, bed, engine: engine, scope: .ownLocal, expectEngineFailure: true
            )
            try expectNoRowAndLock(bed, outcome, "fehlgeschlagen")
            #expect(seen.engaged)
            #expect(!seen.resetAdvancedDuringSection)
            #expect(env.quiesce.blockReason == .resetIncomplete)
            let again = await bed.run { bed.ticket(.on) }
            #expect(try await bed.set(again) == .rejected(.reset), "auch ein frischer Tipp lehnt an der Anmeldung ab")
            #expect(try bed.rows().map(\.channelStreamID) == ["1"], "nur die Alt-Zeile der Ausgangslage, keine Zeile eines Tipps")
        }

        @Test(arguments: TitleForm.series)
        func tr2fDerLokaleResetRaeumtUeberEraseLocalStoresNichtUeberDieAbdeckung(_ form: TitleForm) async throws {
            let (env, bed) = try environment(form)
            let engine = env.makeEngine(storeEraser: ModelContainerReset(container: env.container))
            let (outcome, seen) = try await tapWhileResetBegins(env, bed, engine: engine, scope: .ownLocal)
            try expectNoRowAndLock(bed, outcome, ".ownLocal")
            #expect(seen.engaged)
            #expect(!seen.resetAdvancedDuringSection)
            #expect(!AppResetPlan.steps(for: .ownLocal).contains(.deleteSynced))
            #expect(AppResetPlan.steps(for: .ownLocal).contains(.eraseLocalStores))
            #expect(try env.syncedCount() == 0, "der Store ist leer, auch ohne Abdeckung")
            #expect(env.quiesce.mayStart())
        }

        /// **Reichweite wie im Film-Test:** Der Tipp läuft auf einem In-Memory-Store; das Löschen der Store-Dateien ersetzt der
        /// protokollierende Dienst des `EmergencyHarness`. Belegt sind der Aufruf dieses Löschdienstes und das abgelehnte
        /// Speichern des Tipps. Nicht belegt: dass echte Dateien einer echten Store-Datei verschwinden.
        @Test(arguments: TitleForm.series)
        func tr2eDasNotloeschenRaeumtUeberDieStoreDateienUndLaesstKeineZeileDiesesTipps(_ form: TitleForm) async throws {
            let harness = try EmergencyHarness(marker: EmergencyHarness.runningMarker())
            let bed = try FavoriteBed(quiesce: harness.quiesce, form: form)
            let wipe = harness.makeWipe()
            let reset = Mutex<Task<Void, any Error>?>(nil)
            let observation = Mutex(FavoriteResetObservation())
            let (quiesce, journal) = (harness.quiesce, harness.journal)
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterAccept = {
                reset.withLock {
                    $0 = Task.detached {
                        try await ActivityQuiesce.$current.withValue(quiesce) {
                            try await wipe.run(policy: EmergencyHarness.keepsWithPIN)
                        }
                    }
                }
                let seen = Self.awaitEngagedAndObserve(quiesce) { !journal.entries.isEmpty }
                observation.withLock { $0 = seen }
            }
            let ticket = await bed.run { bed.ticket(.on) }
            let outcome = try await bed.set(ticket, probe: probe)
            let wipeTask = try #require(reset.withLock { $0 })
            try await wipeTask.value
            try expectNoRowAndLock(bed, outcome, "Notlöschen")
            let seen = observation.withLock { $0 }
            #expect(seen.engaged)
            #expect(!seen.resetAdvancedDuringSection, "auch das Notlöschen wartet auf den angemeldeten Abschnitt")
            #expect(harness.journal.entries.contains("storeFiles"), "Store-Dateien sind der Weg des Notlöschens")
            #expect(harness.quiesce.mayStart())
        }

        // MARK: - TR4, TR5: Quellenlöschung

        /// Die echte Quellenlöschung hält das Tor: Ihr `proceed`-Haken quittiert den Eintritt und hält dort an. Der Stern
        /// wartet nachweislich am selben Tor (`state(sourceID:)`); danach räumt der echte Löschpfad Quelle und Favoriten.
        private func starWaitsBehindRealDeletion(
            _ form: TitleForm, _ intent: TitleFavoriteTicket.Intent, seedMember: Bool
        ) async throws -> (outcome: Result<TitleFavoriteOutcome, any Error>, bed: FavoriteBed) {
            let bed = try FavoriteBed(form: form)
            if seedMember { try bed.anchor("11") }
            let ticket = await bed.run { bed.ticket(intent) }
            let entered = FavoriteTestLatch()
            let release = FavoriteTestLatch()
            let proceed: SourceWriteProceed = {
                entered.open()
                release.wait()
                return true
            }
            let deletion = Task {
                try await TitleGroupingReleaseGate.$testOverride.withValue(true) {
                    try await SourceRepository.make(modelContainer: bed.container).delete(id: bed.source, proceed: proceed)
                }
            }
            #expect(entered.wait(), "die Löschung hält das Tor")
            let star = Task { try await bed.set(ticket) }
            var waiting = false
            for _ in 0..<5_000 where !waiting {
                waiting = await SourceWriteGate.syncedUserData.state(sourceID: bed.source).waiting == 1
                if !waiting { try await Task.sleep(for: .milliseconds(1)) }
            }
            #expect(waiting, "der Stern wartet am Tor der Löschung")
            release.open()
            let removed = try await deletion.value
            guard case .removed = removed else { Issue.record("die echte Löschung hätte die Quelle entfernen müssen: \(removed)"); throw CancellationError() }
            return (await star.result, bed)
        }

        @Test(arguments: TitleForm.series)
        func tr4aOffMitVorhandenerZeileDerSternWartetUndDerEchteLoeschpfadRaeumtSie(_ form: TitleForm) async throws {
            let (outcome, bed) = try await starWaitsBehindRealDeletion(form, .off, seedMember: true)
            #expect(try outcome.get() == .unchanged)
            #expect(try bed.rows().isEmpty, "entfernt durch den echten Löschpfad")
        }

        @Test(arguments: TitleForm.series)
        func tr4bOnWirftNachDerEchtenLoeschungGenauSourceRemoved(_ form: TitleForm) async throws {
            let (outcome, bed) = try await starWaitsBehindRealDeletion(form, .on, seedMember: false)
            switch outcome {
            case .success(let value):
                Issue.record("on hätte sourceRemoved werfen müssen, lieferte \(value)")
            case .failure(let error):
                guard let importError = error as? ImportError, case .sourceRemoved = importError else {
                    Issue.record("falscher Fehler: \(error)")
                    return
                }
            }
            #expect(try bed.rows().isEmpty)
        }

        @Test(arguments: TitleForm.series)
        func tr5DerSternZuerstDieLoeschungDanachNimmtDieNeueZeileMit(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            #expect(try await bed.tap(.on) == .applied)
            #expect(try bed.rows().count == 1)
            try await TitleGroupingReleaseGate.$testOverride.withValue(true) {
                _ = try await SourceRepository.make(modelContainer: bed.container).delete(id: bed.source)
            }
            #expect(try bed.rows().isEmpty)
        }
    }
}
#endif
