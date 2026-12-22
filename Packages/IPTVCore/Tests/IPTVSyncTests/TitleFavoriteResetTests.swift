#if DEBUG
import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Was ein Lauf mit einem im Abschnitt beginnenden Reset beobachtet hat.
struct FavoriteResetObservation: Sendable {
    var engaged = false
    /// `true`: Während der Abschnitt noch lief, hat der Reset schon weitergemacht (die Anmeldung wartete nicht).
    var resetAdvancedDuringSection = false
}

/// B-908 P5b-2a (Plan §29.17.5 D-19 bis D-23, §29.21.6 B4, Korrektur C2): Reset und Quellenlöschung gegen den Titel-Favoriten.
///
/// **Die Ordnung:** Reset-Sperre außen (`performGuardedWrite`), Kiste innen (`performOrderedMutation`). Beginnt ein Reset
/// **nach der Annahme** (Haken im angemeldeten Abschnitt), wartet `engage` auf das Ende des Schreibers, und
/// `saveUnlessResetting` lehnt ab und rollt zurück: Nach dem Reset bleibt keine Zeile dieses Tipps. Die Abläufe laufen
/// an den echten Wegen (`AppResetEngine`, `AppResetEmergencyWipe`); „engage wartet auf den Schreiber“ wird belegt, indem
/// die Engine während des Abschnitts noch nichts weiter getan hat.
///
/// **Endzustand je Art** (C2): eigener Lauf, ferner Volllauf und ferne Aufräumung räumen Favoriten über
/// `AppResetCoverage` (`deleteSynced`); der lokale Reset (`.ownLocal`) und das Notlöschen räumen sie über
/// `eraseLocalStores` beziehungsweise die Store-Dateien, nicht über die Abdeckung. Ein fehlgeschlagener Reset lässt die
/// Sperre auf `.resetIncomplete`, und kein weiterer Schreibvorgang kommt durch.
///
/// Die Suite hängt im seriellen Stamm der Stempel-Suiten (Gate-Generation, Schalter).
extension WatchProgressTitleStamp {
    @Suite("Titel-Favorit Film, Reset und Quelle (B-908 P5b-2a)") struct TitleFavoriteReset {
        // MARK: - Der Reset beginnt im Abschnitt

        /// Wartet (nur im Haken, nur auf Quittungen und die Notfrist), bis `quiesce` gesperrt ist; danach beobachtet er ein
        /// kurzes Fenster lang, ob der Reset trotz des angemeldeten Abschnitts weiterkommt. Das Fenster ist ein
        /// **einseitiger** Nachweis: Es kann auf kaputtem Code grün bleiben, nie auf richtigem Code rot.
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
            #expect(try !bed.rows().contains { $0.channelStreamID == "11" }, "\(what): keine Zeile dieses Tipps")
        }

        private func environment() throws -> (env: ResetTestEnvironment, bed: FavoriteBed) {
            let env = try ResetTestEnvironment()
            try env.seed()
            // Die Quelle samt Alt-Zeilen hat `seed()` angelegt; die Bühne ergänzt Katalog mit Marker und Stempel.
            let bed = try FavoriteBed(container: env.container, source: env.sourceID, withSource: false, quiesce: env.quiesce)
            return (env, bed)
        }

        /// Der Tipp steht im Abschnitt, der Reset beginnt dort (Haken), und die Engine läuft zu Ende.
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

        @Test(arguments: [
            AppResetScope.own(broadcastWipesDeviceState: false), .remoteFull(number: 1), .remoteCleanup(number: 1)
        ])
        func tr2abcEinResetImAbschnittLaesstKeineZeileDiesesTippsUndRaeumtViaDeleteSynced(_ scope: AppResetScope) async throws {
            let (env, bed) = try environment()
            let stale = await bed.run { bed.ticket(.on) }
            let engine = env.makeEngine(cursorStore: MemoryResetSignalCursorStore())
            let (outcome, seen) = try await tapWhileResetBegins(env, bed, engine: engine, scope: scope)
            try expectNoRowAndLock(bed, outcome, "\(scope)")
            #expect(seen.engaged)
            #expect(!seen.resetAdvancedDuringSection, "engage wartet auf den angemeldeten Abschnitt")
            // Endzustand nach `AppResetCoverage.deleteSynced`: Alle synchronisierten Typen sind leer, die Sperre ist frei.
            #expect(try env.syncedCount() == 0)
            #expect(env.quiesce.mayStart())
            // Ein Tipp von vor dem Reset kommt auch nach der Freigabe nicht mehr durch (D-21, Epoche).
            #expect(try await bed.set(stale) == .rejected(.reset))
        }

        @Test func tr2dEinFehlgeschlagenerResetLaesstDieSperreStehenUndKeinSchreibvorgangKommtDurch() async throws {
            let (env, bed) = try environment()
            // Der lokale Lauf scheitert im Schritt `deleteFiles`; Katalog und Quelle bleiben also stehen.
            let engine = env.makeEngine(files: FailingFileCleaner(), storeEraser: RecordingStoreEraser())
            let (outcome, seen) = try await tapWhileResetBegins(
                env, bed, engine: engine, scope: .ownLocal, expectEngineFailure: true
            )
            try expectNoRowAndLock(bed, outcome, "fehlgeschlagen")
            #expect(seen.engaged)
            #expect(!seen.resetAdvancedDuringSection)
            #expect(env.quiesce.blockReason == .resetIncomplete)
            // Kein weiterer Schreibvorgang kommt durch: auch ein Tipp mit frischem Ticket lehnt an der Anmeldung ab.
            let again = await bed.run { bed.ticket(.on) }
            #expect(try await bed.set(again) == .rejected(.reset))
            #expect(try bed.rows().map(\.channelStreamID) == ["1"], "nur die Alt-Zeile der Ausgangslage, keine Zeile eines Tipps")
        }

        @Test func tr2fDerLokaleResetRaeumtUeberEraseLocalStoresNichtUeberDieAbdeckung() async throws {
            let (env, bed) = try environment()
            let engine = env.makeEngine(storeEraser: ModelContainerReset(container: env.container))
            let (outcome, seen) = try await tapWhileResetBegins(env, bed, engine: engine, scope: .ownLocal)
            try expectNoRowAndLock(bed, outcome, ".ownLocal")
            #expect(seen.engaged)
            #expect(!seen.resetAdvancedDuringSection)
            // `.ownLocal` hat keinen Schritt `deleteSynced`: Der Store wird als lokale Replik verworfen.
            #expect(!AppResetPlan.steps(for: .ownLocal).contains(.deleteSynced))
            #expect(AppResetPlan.steps(for: .ownLocal).contains(.eraseLocalStores))
            #expect(try env.syncedCount() == 0, "der Store ist leer, auch ohne Abdeckung")
            #expect(env.quiesce.mayStart())
        }

        /// **Reichweite:** Der Tipp läuft auf einem In-Memory-Store; das Löschen der Store-Dateien ersetzt
        /// der protokollierende Dienst des `EmergencyHarness`. Belegt sind der Aufruf dieses Löschdienstes (`storeFiles`) und
        /// das abgelehnte Speichern des Tipps (kein Insert, `engage` wartet auf den Abschnitt). Nicht belegt: dass echte Dateien
        /// einer echten Store-Datei verschwinden.
        @Test func tr2eDasNotloeschenRaeumtUeberDieStoreDateienUndLaesstKeineZeileDiesesTipps() async throws {
            let harness = try EmergencyHarness(marker: EmergencyHarness.runningMarker())
            let bed = try FavoriteBed(quiesce: harness.quiesce)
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

        // MARK: - TR1, TR3: vor dem Tor, nach der Freigabe

        @Test func tr1EinResetVorDemTorLehntViaEpocheAb() async throws {
            let bed = try FavoriteBed()
            let ticket = await bed.run { bed.ticket(.on) }
            bed.quiesce.engage(.resetInProgress)
            #expect(try await bed.set(ticket) == .rejected(.reset))
            bed.quiesce.release()
            #expect(try bed.rows().isEmpty)
        }

        @Test func tr1bEinLaufenderResetLehntAnDerAnmeldungAbAuchMitEpocheVonJetzt() async throws {
            let bed = try FavoriteBed()
            bed.quiesce.engage(.resetInProgress)
            let ticket = await bed.run { bed.ticket(.on) }
            #expect(try await bed.set(ticket) == .rejected(.reset))
            #expect(try bed.rows().isEmpty)
            bed.quiesce.release()
            let fresh = await bed.run { bed.ticket(.on) }
            #expect(try await bed.set(fresh) == .applied, "nach der Freigabe geht ein frischer Tipp durch")
        }

        @Test func tr3EinResetBeendetDerAlteTippKommtAuchNachDerFreigabeNichtDurch() async throws {
            let bed = try FavoriteBed()
            let ticket = await bed.run { bed.ticket(.on) }
            bed.quiesce.engage(.resetInProgress)
            bed.quiesce.release()
            #expect(try await bed.set(ticket) == .rejected(.reset), "die Epoche ist ungleich, auch ohne Sperre")
            #expect(try bed.rows().isEmpty)
        }

        // MARK: - TF15: Wurf mit Rollback

        @Test func tf15EineImAbschnittAbgelehnteMutationBleibtNichtImKontextLiegen() async throws {
            let bed = try FavoriteBed()
            let repository = FavoriteRepository.make(modelContainer: bed.container)
            let reset = Mutex<Task<Void, Never>?>(nil)
            let quiesce = bed.quiesce
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterAccept = {
                reset.withLock { $0 = Task.detached { quiesce.engage(.resetInProgress) } }
                for _ in 0..<10_000 where quiesce.blockReason == nil { usleep(1_000) }
            }
            let first = await bed.run { bed.ticket(.on, stream: "11") }
            #expect(try await bed.set(first, probe: probe, repository: repository) == .rejected(.reset))
            let engageTask = try #require(reset.withLock { $0 })
            await engageTask.value
            bed.quiesce.release()
            #expect(try bed.rows().isEmpty)
            // Dasselbe Repository, neuer Tipp auf einer anderen Fassung: Wäre die Zeile der ersten Mutation liegen
            // geblieben, fände dieser Tipp sie als Mitglied und änderte nichts (`unchanged`).
            let second = await bed.run { bed.ticket(.on, stream: "12") }
            #expect(try await bed.set(second, repository: repository) == .applied)
            #expect(try bed.rows().map(\.channelStreamID) == ["12"])
        }

        // MARK: - TR4, TR5: Quellenlöschung

        /// Die echte Quellenlöschung (`SourceRepository.delete`) hält das Tor: Ihr `proceed`-Haken (nach dem Warten im Tor,
        /// vor der Zeilenprüfung) quittiert den Eintritt und hält dort an. Der Stern wartet nachweislich am selben Tor
        /// (`state(sourceID:)`); danach räumt der echte Löschpfad Quelle und Favoriten.
        private func starWaitsBehindRealDeletion(
            _ intent: TitleFavoriteTicket.Intent, seedMember: Bool
        ) async throws -> (outcome: Result<TitleFavoriteOutcome, any Error>, bed: FavoriteBed) {
            let bed = try FavoriteBed()
            if seedMember { try bed.favorite("11") }
            let ticket = await bed.run { bed.ticket(intent) }
            let entered = FavoriteTestLatch()
            let release = FavoriteTestLatch()
            let proceed: SourceWriteProceed = {
                entered.open()
                // Hält die Löschung im Tor an; der Haken läuft auf dem Hauptakteur, der Test braucht ihn währenddessen nicht.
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

        @Test func tr4aOffMitVorhandenerZeileDerSternWartetUndDerEchteLoeschpfadRaeumtSie() async throws {
            let (outcome, bed) = try await starWaitsBehindRealDeletion(.off, seedMember: true)
            // Die Zeile war bei Beginn da; die echte Löschung hat sie mitgenommen, der Stern findet nichts mehr zu tun.
            #expect(try outcome.get() == .unchanged)
            #expect(try bed.rows().isEmpty, "entfernt durch den echten Löschpfad")
        }

        @Test func tr4bOnWirftNachDerEchtenLoeschungGenauSourceRemoved() async throws {
            let (outcome, bed) = try await starWaitsBehindRealDeletion(.on, seedMember: false)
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

        @Test func tr5DerSternZuerstDieLoeschungDanachNimmtDieNeueZeileMit() async throws {
            let bed = try FavoriteBed()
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
