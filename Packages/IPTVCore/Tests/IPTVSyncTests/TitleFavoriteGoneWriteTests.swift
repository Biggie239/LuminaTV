#if DEBUG
import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P6-7a (Plan §30.q.7, GR1 bis GR10): Das Speichern des Titel-Favoriten mit entfernten Ankern. Jeder Test läuft am echten
/// Weg (`setTitleFavorite`, frisches Repository je Tipp); der geordnete Abschnitt ist unverändert (Diff-Beleg im PR).
extension WatchProgressTitleStamp {
    @Suite struct TitleFavoriteGoneWrites {
        /// Ein Tipp unter offenem Lese-Tor (Schreib-Gate und Reset-Sperre bindet die Bühne).
        private func tap(
            _ rig: GoneRig, _ intent: TitleFavoriteTicket.Intent, readGate: Bool = true, probe: FavoriteRepository.TitleFavoriteProbe? = nil
        ) async throws -> TitleFavoriteOutcome {
            try await TitleGroupingReadGate.$testOverride.withValue(readGate) { try await rig.bed.tap(intent, probe: probe) }
        }

        @Test(arguments: TitleForm.allCases)
        func gr1gr10OffLoeschtDeckUndEntfernteMitgliederInEinemSpeichern(_ form: TitleForm) async throws {
            let rig = try GoneRig(form)
            try rig.bed.anchor("11")
            try rig.removed("90")
            try rig.removed("91", key: "t:fremd")
            try rig.bed.anchor("92")
            #expect(try await tap(rig, .off) == .applied)
            #expect(try rig.bed.anchors() == ["91", "92"], "weg: Mitglied des Decks und entfernter Anker mit der Kennung; bleibt: fremde und leere Kennung")
        }

        @Test(arguments: TitleForm.allCases)
        func gr2OnBeiNurEntferntemMitgliedAendertNichts(_ form: TitleForm) async throws {
            let rig = try GoneRig(form)
            try rig.removed("90")
            let before = try rig.bed.snapshot()
            #expect(try await tap(rig, .on) == .unchanged)
            #expect(try rig.bed.snapshot() == before, "keine zweite Zeile")
        }

        /// Die Zählnaht des Gone-Lesers über die Prüfnaht dieses Tipps.
        private func goneSteps(_ body: () async throws -> TitleFavoriteOutcome) async throws -> (TitleFavoriteOutcome, [String]) {
            let log = FavoriteTestLog()
            let probe = TitleFavoriteGoneRead.Probe(read: { log.add("\($0)") })
            let outcome = try await TitleFavoriteGoneRead.Probe.$current.withValue(probe) { try await body() }
            return (outcome, log.all)
        }

        @Test(arguments: TitleForm.allCases)
        func gr2bUnterSperreUndOhneLeseTorZaehltDerEntfernteAnkerNicht(_ form: TitleForm) async throws {
            let source = UUID()
            let rig = try GoneRig(form, lock: FavoriteBed.locked(versions: ["12"], form: form, source: source), source: source)
            try rig.bed.anchor("11")
            try rig.removed("90")
            let (outcome, steps) = try await goneSteps { try await tap(rig, .off) }
            #expect(outcome == .applied)
            #expect(try rig.bed.anchors() == ["90"], "GR5 unter greifender Sperre bleibt der entfernte Stern liegen (E30 a)")
            #expect(steps.isEmpty, "unter Sperre keine Lesung, Zählnaht 0: \(steps)")
            let closed = try GoneRig(form)
            try closed.removed("90")
            let (closedOutcome, closedSteps) = try await goneSteps { try await tap(closed, .on, readGate: false) }
            #expect(closedOutcome == .applied, "Lese-Tor zu: der entfernte Stern zählt nicht, `on` legt an")
            #expect(try closed.bed.anchors().count == 2)
            #expect(closedSteps.isEmpty, "Lese-Tor zu: keine Gone-Lesung, Zählnaht 0: \(closedSteps)")
        }

        @Test(arguments: TitleForm.allCases)
        func tm4bEinAnkerMitAusgeblendeterKatalogzeileIstNichtEntferntUndKeinMitglied(_ form: TitleForm) async throws {
            let rig = try GoneRig(form)
            try rig.bed.channel("13", group: form == .directory ? nil : "Versteckt")
            try rig.bed.hide(form == .directory ? "G13" : "Versteckt")
            try rig.removed("13")
            let before = try rig.bed.snapshot()
            #expect(try await tap(rig, .off) == .unchanged, "Gegenfall zu TM4: vorhanden, nur ausgeblendet")
            #expect(try rig.bed.snapshot() == before)
        }

        @Test(arguments: TitleForm.allCases)
        func gr3gr9DieMengeKommtAusDerKlammerDesDecksUndDieNahtZaehltJeVersuch(_ form: TitleForm) async throws {
            let rig = try GoneRig(form)
            try rig.removed("90")
            let reads = Mutex(0)
            let log = FavoriteTestLog()
            var probe = FavoriteRepository.TitleFavoriteProbe()
            let stable = rig.bed.generation
            probe.generationReader = { _, _ in
                // Die erste Klammer sieht zwei verschiedene Marker (verworfen), die zweite einen stabilen.
                let call = reads.withLock { $0 += 1; return $0 }
                return call == 2 ? UUID() : stable
            }
            probe.read = { log.add("\($0)") }
            probe.afterAccept = { log.add("accept") }
            let (outcome, steps) = try await goneSteps { try await tap(rig, .off, probe: probe) }
            #expect(outcome == .applied)
            #expect(steps.filter { $0 == "favoriteRows" }.count == 2, "je Versuch der Deck-Klammer genau eine Lesung der Menge: \(steps)")
            #expect(log.all == ["deckAttempt", "deckAttempt", "favoriteRows", "accept"], "danach nichts mehr bis zur Annahme: \(log.all)")
            #expect(try rig.bed.rows().isEmpty)
        }

        @Test(arguments: TitleForm.allCases)
        func gr4EinSperrwechselNachDemDeckLehntMitEntfernterZeileAb(_ form: TitleForm) async throws {
            let rig = try GoneRig(form)
            try rig.removed("90")
            let before = try rig.bed.snapshot()
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterMembers = { [box = rig.bed.box] in storeOnMain(box, .lockEverything) }
            #expect(try await tap(rig, .off, probe: probe) == .rejected(.lockChanged))
            #expect(try rig.bed.snapshot() == before)
        }

        @Test(arguments: TitleForm.allCases)
        func gr7EinAbbruchInDerLesungDerEntferntenAnkerSchreibtNichts(_ form: TitleForm) async throws {
            let rig = try GoneRig(form)
            try rig.bed.anchor("11")
            try rig.removed("90")
            let before = try rig.bed.snapshot()
            let probe = TitleFavoriteGoneRead.Probe(read: { step in
                if step == .favoriteRows { withUnsafeCurrentTask { $0?.cancel() } }
            })
            await #expect(throws: CancellationError.self) {
                try await TitleFavoriteGoneRead.Probe.$current.withValue(probe) { try await tap(rig, .off) }
            }
            #expect(try rig.bed.snapshot() == before, "ein Wurf der Lesung ändert nichts")
        }
    }
}
#endif
