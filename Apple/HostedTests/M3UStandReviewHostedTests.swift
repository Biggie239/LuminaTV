import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **PR #903** (B-908 P5d-3b, P1-A bis P1-C): Bedienung bei geschlossenem Tor (ES-H7b), ein fremder
/// Pin lebt nicht über seine Erfassung hinaus (ES-C6, ES-C7, je über die normale Wahl und über „Andere Fassung“) und die
/// Ausblendung wirkt an den Wirkstellen **vor** dem Rückruf der Abfrage (ES-H24d, ES-H24e).
@Suite(.serialized) @MainActor struct M3UStandReviewHostedTests: M3UStandWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private var standard: [StandRow] { [StandRow(number: 1, finished: true), StandRow(number: 2)] }

    // MARK: P1-A — Tor zu bei offener Seite

    @Test func esH7bTorSchliesstAlteAntwortenStartenNichtFrischeTippsStartenDieEigeneFolge() async throws {
        try await withDebugGate(true) {
            // Fremd: Folge 1 fertig (die Überlagerung gilt). Eigen: Folge 2 mit Teilstand, jünger als jeder fremde Wert: Zeile 2 und der
            // Knopf (Ziel Folge 2) verlangen eine Wahl.
            let rows = [StandRow(number: 1, finished: true), StandRow(version: "a", number: 2, position: 300, updated: 500)]
            let rig = try await standRig(rows: rows, frameHeight: 1_700)
            #expect(button(rig) == "a-1-2" && rig.recorder.overlayBuilds >= 1, "die Überlagerung gilt, der Knopf zielt auf Folge 2")
            let heldRow = try await openRowDialog(rig, "a-1-2")
            let heldButton = try await openButtonDialog(rig)
            #expect(rig.probe.opened.isEmpty && heldRow.isOpen() && heldButton.isOpen(), "beide Dialoge offen, noch kein Start")
            TitleGroupingReadGate.setDebugOverride(false)
            await settleLong { rig.choices.latest[.playButton]?.isOpen() == false && rowDialogFrame(rig, "a-1-2")?.isOpen() == false }
            heldRow.answer(.automatic)
            heldButton.answer(.fromStart)
            #expect(rig.probe.opened.isEmpty, "alte Antworten starten nichts: \(rig.probe.opened.map { "\($0.streamID) \($0.policy)" })")
            // Frische Tipps: Zeile ohne Stand startet direkt, Zeile mit eigenem Teilstand über den Dialog, der Knopf über den Dialog.
            let third = try #require(rowDialogFrame(rig, "a-1-3"))
            third.tap()
            #expect(rig.probe.opened.map(\.streamID) == ["a-1-3"], "Zeile: direkter Start der eigenen Folge")
            let second = try await openRowDialog(rig, "a-1-2")
            second.answer(.fromStart)
            #expect(rig.probe.opened.last?.streamID == "a-1-2" && rig.probe.opened.last?.policy == .fromStart, "Zeile: Dialog, eigener Teilstand")
            // Der Knopf zielt auf die eigene Folge 2: Der frische Tipp startet sie (mit Dialog, falls der eigene Stand ihn verlangt).
            #expect(button(rig) == "a-1-2")
            await settle() // die Zeile hat ihren Dialog eben beantwortet: erst nach dessen Abbau kann der nächste erscheinen
            let play = try #require(rig.choices.latest[.playButton])
            let seen = rig.choices.observations[.playButton] ?? 0
            play.tap()
            if play.requiresChoice {
                await settleLong { (rig.choices.observations[.playButton] ?? 0) > seen && rig.choices.latest[.playButton]?.isOpen() == true }
                rig.choices.latest[.playButton]?.answer(.automatic)
            }
            let opened = "Wahl nötig: \(play.requiresChoice), gestartet: \(rig.probe.opened.map(\.streamID))"
            #expect(
                rig.probe.opened.count == 3 && rig.probe.opened.last?.streamID == "a-1-2",
                "Hauptknopf: die eigene Folge startet (\(opened))"
            )
            await rig.hosted.close()
        }
    }

    // MARK: P1-B — fremder Pin und seine Erfassung

    private func pinRows() -> [StandRow] {
        [
            StandRow(version: "d", number: 1, finished: true), StandRow(version: "d", number: 2),
            StandRow(version: "c", number: 3, position: 300)
        ]
    }

    /// Nach dem Entwerten des Spenders D bleibt die Überlagerung aus C sichtbar; Ziel und Ansage kommen nicht aus D.
    private func expectNoDonorTarget(_ rig: StandRig, on key: String) {
        #expect(button(rig) != "\(key)-1-2", "das Ziel stammt nicht mehr aus D")
        #expect(shown(rig)?.buttonAnnouncement?.contains("E02") == false, "auch die Ansage nicht")
        #expect(positionShown(rig, "\(key)-1-3") == 300, "die Überlagerung aus C bleibt sichtbar")
    }

    @Test func esC6aSperreDesSpendersDasZielAusDKehrtNichtWiederUeberDieNormaleWahl() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(rows: pinRows(), versions: ["a", "b", "c", "d"], model: model)
            #expect(button(rig) == "a-1-2", "A leitet das Ziel aus D ab")
            try pick(rig.hosted, "b")()
            await settleLong { shownKey(rig.hosted) == "b" && button(rig) == "b-1-2" }
            await lockGroup(model, "d")
            await settleLong { positionShown(rig, "b-1-2") == nil && positionShown(rig, "b-1-3") == 300 }
            expectNoDonorTarget(rig, on: "b")
            try pick(rig.hosted, "a")()
            await settleLong { shownKey(rig.hosted) == "a" && positionShown(rig, "a-1-2") == nil && positionShown(rig, "a-1-3") == 300 }
            expectNoDonorTarget(rig, on: "a")
            rig.probe.playButton?()
            #expect(rig.probe.opened.map { "\($0.streamID) \($0.policy)" } == ["a-1-3 automatic"], "genau ein Start: die Folge aus C")
            await rig.hosted.close()
        }
    }

    /// Die automatische Staffel: D liefert Staffel 2, C Staffel 1; nach der Sperre von D steht Staffel 1 (nicht die aus D).
    @Test func esC6cSperreDesSpendersDieAutomatischeStaffelKommtNichtMehrAusD() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rows = [
                StandRow(version: "d", season: 1, number: 1, finished: true, updated: 200),
                StandRow(version: "d", season: 1, number: 2, finished: true, updated: 200),
                StandRow(version: "d", season: 2, number: 1, updated: 200),
                StandRow(version: "c", season: 1, number: 2, position: 300)
            ]
            let rig = try await standRig(rows: rows, versions: ["a", "b", "c", "d"], seasons: [1: 2, 2: 2], model: model)
            #expect(page(rig.hosted)?.selectedSeason == "Staffel 2", "automatisch aus D")
            try pick(rig.hosted, "b")()
            await settleLong { shownKey(rig.hosted) == "b" && page(rig.hosted)?.selectedSeason == "Staffel 2" }
            await lockGroup(model, "d")
            await settleLong { page(rig.hosted)?.selectedSeason == "Staffel 1" && positionShown(rig, "b-1-2") == 300 }
            #expect(page(rig.hosted)?.selectedSeason == "Staffel 1", "die Staffel kommt aus C")
            #expect(button(rig) == "b-1-2", "das Ziel kommt aus C")
            await rig.hosted.close()
        }
    }

    @Test func esC6bSperreDesSpendersDasZielAusDKehrtNichtWiederUeberAndereFassung() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(rows: pinRows(), versions: ["a", "b", "c", "d"], model: model)
            try await failAndChoose(rig, failed: EpisodeNumbering(season: 1, episode: 2), target: "b")
            await settleLong { button(rig) == "b-1-2" }
            #expect(button(rig) == "b-1-2")
            await lockGroup(model, "d")
            await settleLong { positionShown(rig, "b-1-2") == nil && positionShown(rig, "b-1-3") == 300 }
            expectNoDonorTarget(rig, on: "b")
            await rig.hosted.close()
        }
    }

    @Test func esC7aAusblendungDesSpendersDasZielAusDKehrtNichtWiederUeberDieNormaleWahl() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: pinRows(), versions: ["a", "b", "c", "d"])
            try pick(rig.hosted, "b")()
            await settleLong { shownKey(rig.hosted) == "b" && button(rig) == "b-1-2" }
            try hideGroup(rig, "d")
            await settleLong { positionShown(rig, "b-1-2") == nil && positionShown(rig, "b-1-3") == 300 }
            expectNoDonorTarget(rig, on: "b")
            try pick(rig.hosted, "a")()
            await settleLong { shownKey(rig.hosted) == "a" && positionShown(rig, "a-1-2") == nil && positionShown(rig, "a-1-3") == 300 }
            expectNoDonorTarget(rig, on: "a")
            await rig.hosted.close()
        }
    }

    @Test func esC7bAusblendungDesSpendersDasZielAusDKehrtNichtWiederUeberAndereFassung() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: pinRows(), versions: ["a", "b", "c", "d"])
            try await failAndChoose(rig, failed: EpisodeNumbering(season: 1, episode: 2), target: "b")
            await settleLong { button(rig) == "b-1-2" }
            try hideGroup(rig, "d")
            await settleLong { positionShown(rig, "b-1-2") == nil && positionShown(rig, "b-1-3") == 300 }
            expectNoDonorTarget(rig, on: "b")
            await rig.hosted.close()
        }
    }

    // MARK: P1-C — Ausblendung vor dem Rückruf der Abfrage

    @Test func esMainContextSiehtEineInEinemAnderenKontextGespeicherteAusblendungSofort() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            let context = rig.hosted.container.mainContext
            let before = try context.fetch(FetchDescriptor<HiddenGroup>()).count
            try hideGroup(rig, "b") // zweiter ModelContext, gespeichert
            let after = try context.fetch(FetchDescriptor<HiddenGroup>()).count
            #expect(before == 0 && after == 1, "der Abruf im Hauptkontext sieht die Zeile des zweiten Kontexts sofort")
            try hideGroup(rig, "b", hidden: false)
            #expect(try context.fetch(FetchDescriptor<HiddenGroup>()).isEmpty, "auch das Entfernen")
            await rig.hosted.close()
        }
    }

    @Test func esH24dLeserKehrtVorDemRueckrufDerAbfrageZurueckKeinStandWirdUebernommen() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            let cell = try #require(rig.probe.hiddenGroups)
            cell.holdsOwnerPublish = true // der Besitzer veröffentlicht nicht: Das Fenster zwischen Speichern und Rückruf
            rig.recorder.gate(.afterReader).holds = true
            noteCatalogChanged(rig)
            await settleLong { rig.recorder.gate(.afterReader).heldCount >= 1 }
            try hideGroup(rig, "b")
            let finishes = rig.recorder.finishes
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishOutcomes.dropFirst(finishes).contains(false) && rig.recorder.runEnds >= 3 }
            // Ohne Reihenfolge (B-986, wie der Xtream-Zwilling): Ein Lauf unter der neuen Marke kann zuerst enden.
            #expect(rig.recorder.finishOutcomes.dropFirst(finishes).contains(false), "das Ergebnis unter der alten Marke wird verworfen")
            #expect(finishedShown(rig, "a-1-1") != true, "kein übernommener Stand: die Fassung ist ausgeblendet")
            await rig.hosted.close()
        }
    }

    @Test func esH24eDialogantwortVorDemRueckrufDerAbfrageStartetNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            let cell = try #require(rig.probe.hiddenGroups)
            let frame = try await openRowDialog(rig, "a-1-2")
            cell.holdsOwnerPublish = true
            try hideGroup(rig, "b")
            #expect(rowDialogFrame(rig, "a-1-2")?.isOpen() == true, "der Dialog ist noch offen: die Antwort kommt vor dem Schließen")
            frame.answer(.automatic)
            #expect(rig.probe.opened.isEmpty, "die Marke von jetzt gehört zur Identität des Angebots")
            await rig.hosted.close()
        }
    }
}
#endif
