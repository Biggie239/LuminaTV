import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **PR #903** (B-908 P5d-3b): Ein fremdes Knopfziel und die Ausblendungsmarke wirken nur, solange die Erfassung gilt,
/// aus der sie stammen. Die Wege: Erfassen (ES-C8), Zwischenlagern bei Fassungswechsel und Fehlerticket (ES-C8, ES-C9), Anwenden
/// (ES-C9), direkter Start (ES-D9), Dialogantwort und Leser bei Abruffehler (ES-F1 bis ES-F3), früher Rückweg (ES-C10), geschlossene
/// und ersetzte Wege (ES-P3).
@Suite(.serialized) @MainActor struct M3UStandPinHostedTests: M3UStandWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private var standard: [StandRow] { [StandRow(number: 1, finished: true), StandRow(number: 2)] }

    /// D (Spender des Ziels, Folge 2 als Ziel) und C (weiter freier Spender mit Teilstand auf Folge 3).
    private func pinRows() -> [StandRow] {
        [
            StandRow(version: "d", number: 1, finished: true), StandRow(version: "d", number: 2),
            StandRow(version: "c", number: 3, position: 300)
        ]
    }

    private func expectNoDonorTarget(_ rig: StandRig, on key: String) {
        #expect(button(rig) != "\(key)-1-2", "das Ziel stammt nicht aus D")
        #expect(shown(rig)?.buttonAnnouncement?.contains("E02") == false, "auch die Ansage nicht")
        #expect(positionShown(rig, "\(key)-1-3") == 300, "die Überlagerung aus C bleibt sichtbar")
    }

    private func waitForC(_ rig: StandRig, on key: String) async {
        await settleLong { shownKey(rig.hosted) == key && positionShown(rig, "\(key)-1-2") == nil && positionShown(rig, "\(key)-1-3") == 300 }
    }

    // MARK: P1-D — direkter Hauptknopf (Apple-TV-Weg)

    @Test func esD9DirekterHauptknopfStartetDieEigeneFolgeObwohlDieVeroeffentlichungAussteht() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            #expect(button(rig) == "a-1-2", "mit Überlagerung zielt der Knopf auf Folge 2")
            try #require(rig.probe.hiddenGroups).holdsOwnerPublish = true
            try hideGroup(rig, "b")
            rig.probe.playButton?()
            #expect(rig.probe.opened.map(\.streamID) == ["a-1-1"], "genau ein Start, die eigene Folge")
            #expect(rig.probe.opened.first?.policy == SeriesEpisodeProgressResolver.Action.play.playbackResumePolicy, "mit der Startart des eigenen Ziels")
            await rig.hosted.close()
        }
    }

    // MARK: P2-a — Abruffehler

    @Test func esF1AbruffehlerAnFinishKeineUeberlagerung() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            let cell = try #require(rig.probe.hiddenGroups)
            cell.holdsOwnerPublish = true
            rig.recorder.gate(.afterReader).holds = true
            noteCatalogChanged(rig)
            await settleLong { rig.recorder.gate(.afterReader).heldCount >= 1 }
            cell.forcedRefreshFailure = true
            let finishes = rig.recorder.finishes
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishes >= finishes + 1 && rig.recorder.runEnds >= 3 }
            #expect(finishedShown(rig, "a-1-1") != true && button(rig) == "a-1-1", "nur der eigene Stand gilt")
            await rig.hosted.close()
        }
    }

    @Test func esF2AbruffehlerAnDerDialogantwortStartetNichtMitUeberlagerungsstand() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            let cell = try #require(rig.probe.hiddenGroups)
            let frame = try await openRowDialog(rig, "a-1-2")
            cell.forcedRefreshFailure = true
            frame.answer(.automatic)
            #expect(rig.probe.opened.isEmpty, "ein Angebot mit Überlagerungsstand startet bei Abruffehler nicht")
            await rig.hosted.close()
        }
    }

    @Test func esF3AbruffehlerAmDirektenHauptknopfStartetDieEigeneFolge() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            try #require(rig.probe.hiddenGroups).forcedRefreshFailure = true
            rig.probe.playButton?()
            #expect(rig.probe.opened.map(\.streamID) == ["a-1-1"], "bei Abruffehler gilt nur der eigene Stand")
            await rig.hosted.close()
        }
    }

    // MARK: P1-E — Erfassen, Zwischenlagern, Anwenden

    @Test func esC8aWechselImFensterVorDemRueckrufTraegtDasEigeneZiel() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(rows: pinRows(), versions: ["a", "b", "c", "d"], model: model)
            #expect(button(rig) == "a-1-2")
            try #require(rig.probe.hiddenGroups).holdsOwnerPublish = true
            try hideGroup(rig, "d")
            try pick(rig.hosted, "b")()
            await waitForC(rig, on: "b")
            expectNoDonorTarget(rig, on: "b")
            await rig.hosted.close()
        }
    }

    @Test func esC8bAndereFassungImFensterVorDemRueckrufTraegtDasEigeneZiel() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: pinRows(), versions: ["a", "b", "c", "d"])
            let cell = try #require(rig.probe.hiddenGroups)
            try await failAndChoose(rig, failed: EpisodeNumbering(season: 1, episode: 2), target: "b", beforeChoose: {
                cell.holdsOwnerPublish = true
                try hideGroup(rig, "d")
            })
            await waitForC(rig, on: "b")
            expectNoDonorTarget(rig, on: "b")
            await rig.hosted.close()
        }
    }

    @Test func esC9aVerzoegerterLaderuecklaufDerZielseiteNormaleWahl() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: pinRows(), versions: ["a", "b", "c", "d"])
            rig.script.hold(dirRef("b"), true) // die Zielseite lädt noch
            try pick(rig.hosted, "b")()
            await settleLong { shownKey(rig.hosted) == "b" && page(rig.hosted)?.phase == .loading }
            try hideGroup(rig, "d")
            await settleLong { rig.probe.hiddenGroups?.keys.isEmpty == false }
            rig.script.release(dirRef("b"))
            await waitForC(rig, on: "b")
            expectNoDonorTarget(rig, on: "b")
            await rig.hosted.close()
        }
    }

    @Test func esC9bVerzoegerterLaderuecklaufDerZielseiteAndereFassung() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: pinRows(), versions: ["a", "b", "c", "d"])
            rig.script.hold(dirRef("b"), true)
            try await failAndChoose(rig, failed: EpisodeNumbering(season: 1, episode: 2), target: "b", waitsLoaded: false)
            try hideGroup(rig, "d")
            await settleLong { rig.probe.hiddenGroups?.keys.isEmpty == false }
            rig.script.release(dirRef("b"))
            await waitForC(rig, on: "b")
            expectNoDonorTarget(rig, on: "b")
            await rig.hosted.close()
        }
    }

    @Test func esC9cWechselWaehrendDieZielseiteLaedtTraegtDieUrspruenglicheErfassungWeiter() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: pinRows(), versions: ["a", "b", "c", "d"])
            rig.script.hold(dirRef("b"), true)
            try pick(rig.hosted, "b")()
            await settleLong { shownKey(rig.hosted) == "b" && page(rig.hosted)?.phase == .loading }
            await settleLong { shownM3U(rig.hosted) == menuID("b") }
            try hideGroup(rig, "d") // D entfällt, während B noch lädt (die Sperrrevision bleibt gleich)
            await settleLong { rig.probe.hiddenGroups?.keys.isEmpty == false }
            try pick(rig.hosted, "a")() // B → A, ohne dass B je geladen hätte: die empfangene Übernahme wandert weiter
            await settleLong { shownKey(rig.hosted) == "a" && page(rig.hosted)?.phase == .loaded }
            await waitForC(rig, on: "a")
            expectNoDonorTarget(rig, on: "a")
            await rig.hosted.close()
        }
    }

    // MARK: P1-F — Pin bei leerem Fremdstand

    @Test func esC10PinNachEntwertungUndEinblendenWirdNieWiederWirksam() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: pinRows(), versions: ["a", "b", "c", "d"])
            try pick(rig.hosted, "b")()
            await settleLong { shownKey(rig.hosted) == "b" && button(rig) == "b-1-2" }
            // Beide Spender ausblenden: Nur der eigene Stand ist bestätigt (die Überlagerung ist leer, der Pin wird entwertet).
            try hideGroup(rig, "d")
            try hideGroup(rig, "c")
            await settleLong { finishedShown(rig, "b-1-1") != true && positionShown(rig, "b-1-3") == nil && rig.recorder.runEnds >= 3 }
            #expect(positionShown(rig, "b-1-3") == nil, "eigene Anzeige bestätigt")
            // Der Spender D ändert seinen Stand (Folge 2 entfällt), dann kehren beide Gruppen zur selben Schlüsselmenge zurück.
            let context = ModelContext(rig.hosted.container)
            for row in try context.fetch(FetchDescriptor<WatchProgress>()) where row.streamID == "d-1-2" { context.delete(row) }
            try context.save()
            try hideGroup(rig, "d", hidden: false)
            try hideGroup(rig, "c", hidden: false)
            // Das natürliche Ziel des neuen Fremdstands (C: Folge 3) weicht vom alten Pin (Folge 2) ab.
            await settleLong { positionShown(rig, "b-1-3") == 300 }
            #expect(button(rig) != "b-1-2" && shown(rig)?.buttonAnnouncement?.contains("E02") == false, "das natürliche Ziel gilt, nicht der alte Pin")
            await rig.hosted.close()
        }
    }

    // MARK: P3 — kein Abruf bei geschlossenem Tor oder ersetztem Weg

    @Test func esP3KeinAbrufBeiGeschlossenemTorOderErsetzterHuelle() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard, frameHeight: 1_700)
            let cell = try #require(rig.probe.hiddenGroups)
            let held = try await openRowDialog(rig, "a-1-2")
            TitleGroupingReadGate.setDebugOverride(false)
            await settleLong { finishedShown(rig, "a-1-1") != true }
            let before = cell.refreshes
            rig.probe.playButton?()
            #expect(rig.probe.opened.count == 1, "frischer Start mit dem eigenen Stand")
            #expect(cell.refreshes == before, "bei geschlossenem Tor kein Abruf")
            TitleGroupingReadGate.setDebugOverride(true)
            rig.hosted.navigator.series = dirRow("b")
            await settleLong { shownKey(rig.hosted) == "b" }
            let replaced = cell.refreshes
            held.answer(.automatic)
            #expect(cell.refreshes == replaced, "eine Antwort der ersetzten Hülle ruft nichts ab")
            await rig.hosted.close()
        }
    }
}
#endif
