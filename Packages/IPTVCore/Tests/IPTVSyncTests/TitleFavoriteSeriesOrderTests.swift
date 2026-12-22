#if DEBUG
import Testing
import Foundation
import Synchronization
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// B-908 P5b-3a (Plan §29.23.5 TS6, TS9 bis TS13, Korrektur D8): Die Ordnung von Sperrwechsel, Identität, Gate, Runde und
/// Reset beim Titel-Favoriten einer Serie, in beiden Formen (`[X]` Xtream, `[M]` M3U). Jeder Sperrwechsel läuft über das echte
/// `store` der Kiste; die Reihenfolge entsteht über Haken, Quittungen und Zähler, nie über Zeit.
///
/// **Gate je Prüfzeitpunkt (D8):** TS12a vor dem Tor, TS12b am besetzten Tor, TS12c nach der Mitgliederlesung, TS12d an der
/// Anmeldung. Jeder Test belegt über die Zählnaht **wo** abgelehnt wurde, nicht nur dass.
///
/// Die Suite hängt im seriellen Stamm der Stempel-Suiten (Gate-Generation und Schalter sind Prozesszustand).
extension WatchProgressTitleStamp {
    @Suite("Titel-Favorit Serie, Ordnung und Identität (B-908 P5b-3a)") @MainActor struct TitleFavoriteSeriesOrder {
        // MARK: - TS6: Kennung und Marker

        @Test(arguments: TitleForm.series) func ts6aEineGewechselteKennungImKatalogLehntAb(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            let ticket = await bed.run { bed.ticket(.on) }
            try bed.rekey("11", to: "t:neu")
            try bed.rekey("12", to: "t:neu")
            #expect(try await bed.set(ticket) == .rejected(.deck))
            #expect(try bed.rows().isEmpty)
        }

        @Test(arguments: TitleForm.series) func ts6bEinGewechselterMarkerLehntAb(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            let ticket = await bed.run { bed.ticket(.on, generation: .some(UUID())) }
            #expect(try await bed.set(ticket) == .rejected(.deck))
            #expect(try bed.rows().isEmpty)
        }

        // MARK: - TS9, TS10: Sperrwechsel

        @Test(arguments: TitleForm.series) func ts9EinSperrwechselVorDemTorLehntAbAuchBeiRueckkehrZumAltenWert(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            let ticket = await bed.run { bed.ticket(.on) }
            bed.box.store(.lockEverything)
            bed.box.store(.off)
            #expect(bed.box.reading == .init(snapshot: .off, revision: 2), "A → B → A zählt zweimal")
            let reads = FavoriteReadLog()
            #expect(try await bed.set(ticket, probe: reads.probe) == .rejected(.lockChanged))
            #expect(reads.all.isEmpty, "der Zähler wird in Schritt 4 verglichen, vor jeder Lesung")
            #expect(try bed.rows().isEmpty)
        }

        @Test(arguments: TitleForm.series) func ts9bEinVollzogenerWechselNachDerMitgliederlesungLaesstDieZeilenBitgleich(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            try bed.anchor("11")
            try bed.anchor("12")
            let before = try bed.snapshot()
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterMembers = { [box = bed.box] in storeOnMain(box, .lockEverything) }
            #expect(try await bed.tap(.off, probe: probe) == .rejected(.lockChanged))
            #expect(try bed.snapshot() == before)
        }

        /// **Pflichttest V1:** Der Wechsel kommt **hinter** der letzten Prüfung, im angemeldeten Abschnitt. Die Kiste
        /// veröffentlicht erst nach der Abmeldung; die gespeicherten Zeilen entsprechen dem alten Urteil.
        @Test(arguments: TitleForm.series) func ts10aEinWechselImAbschnittWartetUndDieZeilenEntsprechenDemAltenUrteil(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            let pending = FavoriteTestLatch()
            let log = bed.traceLog(pending: pending)
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterAccept = { [box = bed.box] in
                storeOnMainLater(box, .lockEverything)
                _ = pending.wait()
                log.add(box.reading == .init(snapshot: .off, revision: 0) ? "reader:old" : "reader:NEW")
            }
            #expect(try await bed.tap(.on, probe: probe) == .applied)
            #expect(try bed.anchors() == ["11"], "gespeichert unter dem alten Urteil")
            #expect(log.all == ["registered", "changePending", "reader:old", "unregistered", "published"], "\(log.all)")
            #expect(bed.box.reading == .init(snapshot: .lockEverything, revision: 1), "der neue Stand erscheint erst danach")
        }

        // MARK: - TS11: Runde

        @Test(arguments: TitleForm.series) func ts11EinRueckzugNachDerDeckLesungLehntBeiDerAnnahmeAb(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterDeck = { [rounds = bed.rounds] in rounds.retire() }
            #expect(try await bed.tap(.on, probe: probe) == .rejected(.round))
            #expect(try bed.rows().isEmpty)
        }

        @Test(arguments: TitleForm.series) func ts11bEinRueckzugNachDerAnnahmeLaesstDenSchreibvorgangAbschliessen(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            let ticket = await bed.run { bed.ticket(.on) }
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterAccept = { [rounds = bed.rounds] in rounds.retire() }
            #expect(try await bed.set(ticket, probe: probe) == .applied)
            #expect(bed.rounds.wasAccepted(ticket.round))
            #expect(try bed.anchors() == ["11"])
        }

        // MARK: - TS12: das Gate je Prüfzeitpunkt

        @Test(arguments: TitleForm.series) func ts12aEinGeschlossenesGateVorDemTorLehntAbOhneZuLesen(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            let ticket = await bed.run { bed.ticket(.on) }
            let reads = FavoriteReadLog()
            let afterRound = Mutex(false)
            var probe = reads.probe
            probe.afterRoundCheck = { afterRound.withLock { $0 = true } }
            #expect(try await bed.set(ticket, probe: probe, gate: false) == .rejected(.gate))
            #expect(reads.all.isEmpty && !afterRound.withLock { $0 }, "schon in Schritt 2 abgelehnt, nichts gelesen")
            #expect(try bed.rows().isEmpty)
        }

        @Test(arguments: TitleForm.series) func ts12bGateZuUndAufBeiBesetztemTorLehntAbOhneZuLesen(_ form: TitleForm) async throws {
            try await FavoriteBed.restoringGate {
                let bed = try FavoriteBed(form: form)
                let ticket = await bed.run { bed.ticket(.on) }
                let reads = FavoriteReadLog()
                let holder = await bed.holdGate()
                let star = await bed.startWaitingTap(ticket, probe: reads.probe)
                FavoriteBed.flipGate()
                await holder.release.open()
                #expect(try await star.value == .rejected(.gate), "die Generation des Öffners wich ab")
                _ = try await holder.task.value
                #expect(reads.all.isEmpty, "in Schritt 2 abgelehnt")
                #expect(try bed.rows().isEmpty)
            }
        }

        @Test(arguments: TitleForm.series) func ts12cEinGateWechselNachDerMitgliederlesungLehntImAbschnittAb(_ form: TitleForm) async throws {
            try await FavoriteBed.restoringGate {
                let bed = try FavoriteBed(form: form)
                try bed.anchor("11")
                let before = try bed.snapshot()
                let reads = FavoriteReadLog()
                var probe = reads.probe
                probe.afterMembers = { FavoriteBed.flipGate() }
                #expect(try await bed.tap(.off, probe: probe) == .rejected(.gate))
                #expect(reads.all == ["deckAttempt", "favoriteRows"], "gelesen wurde, abgelehnt wurde erst im Abschnitt")
                #expect(try bed.snapshot() == before, "die Mitglieder bleiben")
            }
        }

        @Test(arguments: TitleForm.series) func ts12dEinGateWechselAnDerAnmeldungLehntNachDerAnnahmeAb(_ form: TitleForm) async throws {
            try await FavoriteBed.restoringGate {
                let bed = try FavoriteBed(form: form)
                let reads = FavoriteReadLog()
                let accepted = Mutex(false)
                var probe = reads.probe
                probe.afterAccept = {
                    accepted.withLock { $0 = true }
                    FavoriteBed.flipGate()
                }
                #expect(try await bed.tap(.on, probe: probe) == .rejected(.gate))
                #expect(accepted.withLock { $0 }, "die Anmeldung war durch, das Gate hat im Abschnitt abgelehnt")
                #expect(reads.all == ["deckAttempt", "favoriteRows", "sourceExists"])
                #expect(try bed.rows().isEmpty, "weder Zeile noch Kennung")
            }
        }

        // MARK: - TS13: Reset

        @Test(arguments: TitleForm.series) func ts13EinResetVorDemTorLehntViaEpocheAbAuchNachDerFreigabe(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            let ticket = await bed.run { bed.ticket(.on) }
            bed.quiesce.engage(.resetInProgress)
            let reads = FavoriteReadLog()
            #expect(try await bed.set(ticket, probe: reads.probe) == .rejected(.reset))
            #expect(reads.all.isEmpty, "die Epoche wird in Schritt 1 verglichen, vor jeder Lesung")
            bed.quiesce.release()
            #expect(try await bed.set(ticket, probe: reads.probe) == .rejected(.reset), "die Epoche ist ungleich, auch ohne Sperre")
            #expect(reads.all.isEmpty)
            #expect(try bed.rows().isEmpty)
            let fresh = await bed.run { bed.ticket(.on) }
            #expect(try await bed.set(fresh) == .applied, "nach der Freigabe geht ein frischer Tipp durch")
        }

        @Test(arguments: TitleForm.series) func ts13cEinLaufenderResetLehntAnDerAnmeldungAbAuchMitEpocheVonJetzt(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            bed.quiesce.engage(.resetInProgress)
            let ticket = await bed.run { bed.ticket(.on) }
            #expect(try await bed.set(ticket) == .rejected(.reset))
            #expect(try bed.rows().isEmpty)
            bed.quiesce.release()
        }
    }
}
#endif
