#if DEBUG
import Testing
import Foundation
import Synchronization
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// B-908 P5b-2a (Plan §29.17.2, §29.17.7, §29.21.6): Die Ordnung von Sperrwechsel, Identität und Speichern. Jeder Sperrwechsel
/// läuft über das echte `store` der Kiste auf dem Hauptakteur; die Reihenfolge entsteht über Haken und Quittungen der Kiste
/// (`installTrace`), nie über Zeit. Die Frist der Quittungen ist nur der Notausgang gegen einen hängenden Lauf.
///
/// Die Suite hängt im seriellen Stamm der Stempel-Suiten (Gate-Generation und Schalter sind Prozesszustand).
extension WatchProgressTitleStamp {
    @Suite("Titel-Favorit Film, Ordnung und Identität (B-908 P5b-2a)") @MainActor struct TitleFavoriteOrder {
        // MARK: - Hilfen

        /// Hält das Nutzerdatentor der Quelle, bis `release` geöffnet wird (ein fremder Halter wie die Quellenlöschung).
        private func holdGate(of source: UUID) async -> (release: TestSignal, task: Task<Void, any Error>) {
            let held = TestSignal()
            let release = TestSignal()
            let task = Task {
                try await SourceWriteGate.withExclusiveAccess(sourceID: source, on: .syncedUserData) {
                    await held.open()
                    await release.wait()
                }
            }
            await held.wait()
            return (release, task)
        }

        /// Startet den Tipp und wartet, bis er am besetzten Tor wartet (`state(sourceID:)` zeigt einen Wartenden).
        private func startWaitingTap(
            _ bed: FavoriteBed, _ ticket: TitleFavoriteTicket, probe: FavoriteRepository.TitleFavoriteProbe? = nil
        ) async -> Task<TitleFavoriteOutcome, any Error> {
            let task = Task { try await bed.set(ticket, probe: probe) }
            for _ in 0..<5_000 {
                if await SourceWriteGate.syncedUserData.state(sourceID: bed.source).waiting == 1 { return task }
                try? await Task.sleep(for: .milliseconds(1))
            }
            Issue.record("der Tipp wartet nicht am Tor")
            return task
        }

        private nonisolated func flipGate() {
            TitleGroupingReleaseGate.setDebugWriteOverride(false)
            TitleGroupingReleaseGate.setDebugWriteOverride(true)
        }

        private func restoringGate<T>(_ body: () async throws -> T) async rethrows -> T {
            let previous = TitleGroupingReleaseGate.debugWriteRawValue
            defer { TitleGroupingReleaseGate.setDebugWriteOverride(previous) }
            return try await body()
        }

        private func traceLog(_ box: ContentLockSnapshotBox, pending: FavoriteTestLatch? = nil) -> FavoriteTestLog {
            let log = FavoriteTestLog()
            box.installTrace { step in
                switch step {
                case .registered: log.add("registered")
                case .changePending:
                    log.add("changePending")
                    pending?.open()
                case .waitEntered: break
                case .unregistered: log.add("unregistered")
                case .published: log.add("published")
                }
            }
            return log
        }

        // MARK: - TF9, TF10: Sperrwechsel

        @Test func tf9EinSperrwechselVorDemTorLehntAbAuchBeiRueckkehrZumAltenWert() async throws {
            let bed = try FavoriteBed()
            let ticket = await bed.run { bed.ticket(.on) }
            bed.box.store(.lockEverything)
            bed.box.store(.off)
            #expect(bed.box.reading == .init(snapshot: .off, revision: 2), "A → B → A zählt zweimal")
            #expect(try await bed.set(ticket) == .rejected(.lockChanged))
            #expect(try bed.rows().isEmpty)
        }

        /// **Pflichttest V1 (A4):** Der Wechsel kommt **hinter** der letzten Prüfung — im angemeldeten Abschnitt. Die Kiste
        /// veröffentlicht erst nach der Abmeldung; die gespeicherten Zeilen entsprechen dem alten Urteil.
        @Test func tf10aEinWechselImAbschnittWartetUndDieZeilenEntsprechenDemAltenUrteil() async throws {
            let bed = try FavoriteBed()
            let pending = FavoriteTestLatch()
            let log = traceLog(bed.box, pending: pending)
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterAccept = { [box = bed.box] in
                storeOnMainLater(box, .lockEverything)
                _ = pending.wait()
                // Leser warten nie und sehen noch den alten Stand.
                log.add(box.reading == .init(snapshot: .off, revision: 0) ? "reader:old" : "reader:NEW")
            }
            #expect(try await bed.tap(.on, probe: probe) == .applied)
            #expect(try bed.rows().map(\.channelStreamID) == ["11"], "gespeichert unter dem alten Urteil")
            #expect(log.all == ["registered", "changePending", "reader:old", "unregistered", "published"], "\(log.all)")
            #expect(bed.box.reading == .init(snapshot: .lockEverything, revision: 1), "der neue Stand erscheint erst danach")
        }

        @Test func tf10bEinVollzogenerWechselVorDerAnmeldungLaesstDieZeilenBitgleich() async throws {
            let bed = try FavoriteBed()
            try bed.favorite("11")
            try bed.favorite("12")
            let before = try bed.snapshot()
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterMembers = { [box = bed.box] in storeOnMain(box, .lockEverything) }
            #expect(try await bed.tap(.off, probe: probe) == .rejected(.lockChanged))
            #expect(try bed.snapshot() == before)
        }

        @Test func tf10cEinZweiterSchreiberEinerAnderenQuelleWirdBeiAnstehendemWechselAbgelehnt() async throws {
            let writerA = try FavoriteBed()
            let writerB = try FavoriteBed(box: writerA.box)
            let ticketA = await writerA.run { writerA.ticket(.on) }
            let ticketB = await writerB.run { writerB.ticket(.on) }
            let pending = FavoriteTestLatch()
            let pendingSeen = TestSignal()
            let bFinished = FavoriteTestLatch()
            writerA.box.installTrace { step in
                guard step == .changePending else { return }
                pending.open()
                Task { await pendingSeen.open() }
            }
            var probeA = FavoriteRepository.TitleFavoriteProbe()
            probeA.afterAccept = { [box = writerA.box] in
                storeOnMainLater(box, .lockEverything)
                _ = pending.wait()
                // A hält den Abschnitt, bis B seinen Versuch beendet hat: B kommt also bei **anstehendem** Wechsel.
                _ = bFinished.wait()
            }
            let taskA = Task { try await writerA.set(ticketA, probe: probeA) }
            // B beginnt erst, wenn der Wechsel ansteht (Quittung der Kiste), und endet vor A.
            await pendingSeen.wait()
            let outcomeB = try await writerB.set(ticketB)
            bFinished.open()
            #expect(outcomeB == .rejected(.lockChanged))
            #expect(try await taskA.value == .applied)
            #expect(try writerB.rows().isEmpty, "B schreibt nichts")
            #expect(try writerA.rows().map(\.channelStreamID) == ["11"])
        }

        // MARK: - TI1 bis TI10: die Identität am Tipp

        @Test func ti1EinBegonnenerAufrufHakenVorDemTorDannSperrwechselLehntAb() async throws {
            let bed = try FavoriteBed()
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.beforeGate = { [box = bed.box] in storeOnMain(box, .lockEverything) }
            #expect(try await bed.tap(.on, probe: probe) == .rejected(.lockChanged))
            #expect(try bed.rows().isEmpty)
        }

        @Test func ti2EinBesetztesTorDannSperrwechselLehntAb() async throws {
            let bed = try FavoriteBed()
            let ticket = await bed.run { bed.ticket(.on) }
            let holder = await holdGate(of: bed.source)
            let star = await startWaitingTap(bed, ticket)
            bed.box.store(.lockEverything)
            await holder.release.open()
            #expect(try await star.value == .rejected(.lockChanged))
            _ = try await holder.task.value
            #expect(try bed.rows().isEmpty)
        }

        @Test func ti3EinBesetztesTorDannGateAufZuAufLehntAb() async throws {
            try await restoringGate {
                let bed = try FavoriteBed()
                let ticket = await bed.run { bed.ticket(.on) }
                let holder = await holdGate(of: bed.source)
                let star = await startWaitingTap(bed, ticket)
                flipGate()
                await holder.release.open()
                #expect(try await star.value == .rejected(.gate), "die Generation des Öffners wich ab")
                _ = try await holder.task.value
                #expect(try bed.rows().isEmpty)
            }
        }

        @Test func ti3bEinGateWechselNachDerMitgliederlesungLehntImAbschnittAb() async throws {
            try await restoringGate {
                let bed = try FavoriteBed()
                var probe = FavoriteRepository.TitleFavoriteProbe()
                probe.afterMembers = { flipGate() }
                #expect(try await bed.tap(.on, probe: probe) == .rejected(.gate))
                #expect(try bed.rows().isEmpty, "weder Zeile noch Kennung")
            }
        }

        @Test func ti4EineNeuereRundeLehntAb() async throws {
            let bed = try FavoriteBed()
            let ticket = await bed.run { bed.ticket(.on) }
            _ = bed.rounds.begin()
            #expect(try await bed.set(ticket) == .rejected(.round))
            #expect(try bed.rows().isEmpty)
        }

        @Test func ti4bEinTicketMitRundeEinerFremdenZelleLehntAbUndDasEigeneTicketLaeuftDanach() async throws {
            let bed = try FavoriteBed()
            let base = await bed.run { bed.ticket(.on) }
            // Gleiche Rundennummer, andere Zelle: Das zusammengesetzte Ticket darf nie angenommen werden.
            let mixed = TitleFavoriteTicket(
                origin: base.origin, titleKey: base.titleKey, deckGeneration: base.deckGeneration,
                intent: base.intent, lockBox: base.lockBox, lockRevision: base.lockRevision, gateGeneration: base.gateGeneration,
                resetEpoch: base.resetEpoch, rounds: base.rounds, round: TitleFavoriteRounds().begin(), userGeneration: base.userGeneration
            )
            #expect(try await bed.set(mixed) == .rejected(.round))
            #expect(try await bed.set(base) == .applied, "die eigene Runde ist danach weiter annehmbar")
        }

        @Test func ti5EineZurueckgezogeneRundeLehntAb() async throws {
            let bed = try FavoriteBed()
            let ticket = await bed.run { bed.ticket(.on) }
            bed.rounds.retire()
            #expect(try await bed.set(ticket) == .rejected(.round))
            #expect(try bed.rows().isEmpty)
        }

        @Test func ti6aEineGewechselteKennungImKatalogLehntAb() async throws {
            let bed = try FavoriteBed()
            let ticket = await bed.run { bed.ticket(.on) }
            try bed.rekey("11", to: "t:neu")
            try bed.rekey("12", to: "t:neu")
            #expect(try await bed.set(ticket) == .rejected(.deck))
            #expect(try bed.rows().isEmpty)
        }

        @Test func ti6bEinGewechselterMarkerLehntAb() async throws {
            let bed = try FavoriteBed()
            // Das Ticket hält einen Marker fest, der nicht (mehr) der des Katalogs ist.
            let ticket = await bed.run { bed.ticket(.on, generation: .some(UUID())) }
            #expect(try await bed.set(ticket) == .rejected(.deck))
            #expect(try bed.rows().isEmpty)
        }

        @Test func ti7aEinWaehrendDesWartensAusgeschalteterSchalterLehntAb() async throws {
            let bed = try FavoriteBed()
            let ticket = await bed.run { bed.ticket(.on) }
            let holder = await holdGate(of: bed.source)
            let star = await startWaitingTap(bed, ticket)
            let defaults = UserDefaults.standard
            let previous = defaults.object(forKey: TitleGroupingUserSetting.key) as? Bool
            TitleGroupingUserSetting.setEnabled(false)
            defer {
                if let previous { TitleGroupingUserSetting.setEnabled(previous) } else {
                    TitleGroupingUserSetting.reset()
                }
            }
            await holder.release.open()
            #expect(try await star.value == .rejected(.gate))
            _ = try await holder.task.value
            #expect(try bed.rows().isEmpty)
        }

        /// P7-4: Ein Wechsel des Schalters entwertet den wartenden Tipp, auch wenn er wieder auf „an“ steht (Epoche im Ticket).
        @Test func ti7bEinWaehrendDesWartensAusUndWiederAngeschalteterSchalterLehntAb() async throws {
            let bed = try FavoriteBed()
            let ticket = await bed.run { bed.ticket(.on) }
            let holder = await holdGate(of: bed.source)
            let star = await startWaitingTap(bed, ticket)
            let defaults = UserDefaults.standard
            let previous = defaults.object(forKey: TitleGroupingUserSetting.key) as? Bool
            TitleGroupingUserSetting.setEnabled(false)
            TitleGroupingUserSetting.setEnabled(true)
            defer {
                if let previous { TitleGroupingUserSetting.setEnabled(previous) } else {
                    TitleGroupingUserSetting.reset()
                }
            }
            await holder.release.open()
            #expect(try await star.value == .rejected(.gate), "die Wechsel-Epoche des Tipps gilt nicht mehr")
            _ = try await holder.task.value
            #expect(try bed.rows().isEmpty)
        }

        @Test func ti8EinWechselNachDerRundenpruefungLehntBeiDerAnnahmeAb() async throws {
            let bed = try FavoriteBed()
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterRoundCheck = { [rounds = bed.rounds] in _ = rounds.begin() }
            #expect(try await bed.tap(.on, probe: probe) == .rejected(.round))
            #expect(try bed.rows().isEmpty)
        }

        @Test func ti9EinWechselNachDerDeckLesungLehntBeiDerAnnahmeAb() async throws {
            let bed = try FavoriteBed()
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterDeck = { [rounds = bed.rounds] in rounds.retire() }
            #expect(try await bed.tap(.on, probe: probe) == .rejected(.round))
            #expect(try bed.rows().isEmpty)
        }

        @Test func ti10EinWechselNachDerAnnahmeLaesstDenSchreibvorgangAbschliessen() async throws {
            let bed = try FavoriteBed()
            let ticket = await bed.run { bed.ticket(.on) }
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterAccept = { [rounds = bed.rounds] in
                rounds.retire()
                _ = rounds.begin()
            }
            #expect(try await bed.set(ticket, probe: probe) == .applied)
            #expect(bed.rounds.wasAccepted(ticket.round))
            #expect(try bed.rows().map(\.channelStreamID) == ["11"])
        }
    }
}
#endif
