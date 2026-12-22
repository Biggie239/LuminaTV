import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Nachträge zu PR #903** (B-908 P5d-3b): Das Lesergebnis trägt die Marke seines Versuchs (ES-L1, P1-G), die Revision der
/// Ausblendungen entwertet Zwischenlager auch beim Zurück zur selben Menge (ES-C11, ES-C12, P1-H) und ein Abruffehler lässt die gehaltene
/// Überlagerung sofort fallen (ES-F4, P2-c).
@Suite(.serialized) @MainActor struct M3UStandMarkHostedTests: M3UStandWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private var standard: [StandRow] { [StandRow(number: 1, finished: true), StandRow(number: 2)] }

    private func pinRows() -> [StandRow] {
        [
            StandRow(version: "d", number: 1, finished: true), StandRow(version: "d", number: 2),
            StandRow(version: "c", number: 3, position: 300)
        ]
    }

    /// Setzt oder löscht die Ausblendung einer Gruppe in einem **eigenen** Kontext (von jedem Thread aus).
    nonisolated static func setHidden(_ container: ModelContainer, source: UUID, title: String, hidden: Bool) {
        let context = ModelContext(container)
        if hidden {
            context.insert(HiddenGroup(sourceID: source, kind: .series, groupTitle: title))
        } else {
            for row in (try? context.fetch(FetchDescriptor<HiddenGroup>())) ?? [] where row.groupTitle == title { context.delete(row) }
        }
        try? context.save()
    }

    // MARK: P1-G

    @Test func esL1LeserErfasstMitFreiemSpenderUndDieGruppeKehrtVorDerRueckgabeZurueckKeinStandLandetAufDerSeite() async throws {
        try await withDebugGate(true) {
            let source = sourceSnapshot.id
            let title = group("b")
            let calls = Counter()
            // Der Leser: Beim ersten Aufruf wird D eingeblendet, der echte Leser erfasst mit freiem D, dann wird D wieder ausgeblendet.
            let tricky: EpisodeStandReaders.Read = { container, entry, key, ids, locks, enabled in
                let first = calls.next() == 1
                if first { Self.setHidden(container, source: source, title: title, hidden: false) }
                let reading = try await EpisodeStandReaders.live(container, entry, key, ids, locks, enabled)
                if first { Self.setHidden(container, source: source, title: title, hidden: true) }
                return reading
            }
            let rig = try await standRig(rows: standard, hidden: ["b"], waitsForRead: false, holds: [.beforeBegin], reader: tricky)
            await settleLong { rig.recorder.gate(.beforeBegin).heldCount >= 1 && rig.probe.hiddenGroups != nil }
            try #require(rig.probe.hiddenGroups).holdsOwnerPublish = true // nur die Marke des Versuchs kann den Stand verwerfen
            rig.recorder.gate(.beforeBegin).release()
            await settleLong { page(rig.hosted)?.phase == .loaded && rig.recorder.runEnds >= 1 }
            #expect(calls.value >= 1)
            #expect(finishedShown(rig, "a-1-1") != true, "kein D-Fortschritt auf der Seite")
            #expect(button(rig) == "a-1-1" && rig.recorder.overlayBuilds == 0, "auch nicht das Knopfziel von D")
            await rig.hosted.close()
        }
    }

    /// Aus- und Wiedereinblenden **während** der Lesung: Die Menge ist danach dieselbe, die Revision nicht — das Ergebnis wird verworfen
    /// und einmal wiederholt (P1-H am Leser).
    @Test func esL2AusUndWiedereinblendenWaehrendDerLesungVerwirftDasErgebnisUndLiestNeu() async throws {
        try await withDebugGate(true) {
            let source = sourceSnapshot.id
            let title = group("b")
            let calls = Counter()
            let box = CellBox()
            let reader: EpisodeStandReaders.Read = { container, entry, key, ids, locks, enabled in
                let first = calls.next() == 1
                if first, let cell = await box.cell {
                    let base = await cell.revision
                    Self.setHidden(container, source: source, title: title, hidden: true)
                    for _ in 0..<2_000 where await cell.revision < base + 1 { try? await Task.sleep(for: .milliseconds(5)) }
                    Self.setHidden(container, source: source, title: title, hidden: false)
                    for _ in 0..<2_000 where await cell.revision < base + 2 { try? await Task.sleep(for: .milliseconds(5)) }
                }
                return try await EpisodeStandReaders.live(container, entry, key, ids, locks, enabled)
            }
            let rig = try await standRig(rows: standard, waitsForRead: false, holds: [.beforeBegin], reader: reader)
            await settleLong { rig.recorder.gate(.beforeBegin).heldCount >= 1 && rig.probe.hiddenGroups != nil }
            box.set(try #require(rig.probe.hiddenGroups))
            rig.recorder.gate(.beforeBegin).release()
            await settleLong { rig.recorder.finishOutcomes.count >= 2 && finishedShown(rig, "a-1-1") == true }
            #expect(rig.recorder.finishOutcomes.first == false, "die Revision stieg während der Lesung: verworfen")
            #expect(rig.recorder.finishOutcomes.dropFirst().first == true && finishedShown(rig, "a-1-1") == true, "die Wiederholung gilt")
            await rig.hosted.close()
        }
    }

    // MARK: P1-H

    private func hideAndRestore(_ rig: StandRig) async throws {
        let cell = try #require(rig.probe.hiddenGroups)
        try hideGroup(rig, "d")
        await settleLong { !cell.keys.isEmpty }
        // Während D ausgeblendet ist, ändert der Spender seinen Stand: Folge 2 entfällt.
        let context = ModelContext(rig.hosted.container)
        for row in try context.fetch(FetchDescriptor<WatchProgress>()) where row.streamID == "d-1-2" { context.delete(row) }
        try context.save()
        try hideGroup(rig, "d", hidden: false)
        await settleLong { cell.keys.isEmpty }
    }

    private func expectNaturalTarget(_ rig: StandRig, on key: String) async {
        await settleLong { shownKey(rig.hosted) == key && positionShown(rig, "\(key)-1-3") == 300 }
        #expect(button(rig) != "\(key)-1-2", "das natürliche Ziel (C), nicht der alte Pin aus D")
        #expect(shown(rig)?.buttonAnnouncement?.contains("E02") == false)
    }

    @Test func esC11AusUndWiedereinblendenBeiOffenemAndereFassungDialogEntwertetDasTicket() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: pinRows(), versions: ["a", "b", "c", "d"])
            try await failAndChoose(rig, failed: EpisodeNumbering(season: 1, episode: 2), target: "b", waitsLoaded: false, beforeChoose: {
                try await hideAndRestore(rig)
            })
            await expectNaturalTarget(rig, on: "b")
            await rig.hosted.close()
        }
    }

    @Test func esC12AusUndWiedereinblendenBeiLadenderZielseiteEntwertetDieUebergabe() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: pinRows(), versions: ["a", "b", "c", "d"])
            rig.script.hold(dirRef("b"), true)
            try pick(rig.hosted, "b")()
            await settleLong { shownKey(rig.hosted) == "b" && page(rig.hosted)?.phase == .loading }
            try await hideAndRestore(rig)
            rig.script.release(dirRef("b"))
            await expectNaturalTarget(rig, on: "b")
            await rig.hosted.close()
        }
    }

    // MARK: P2-c

    @Test func esF4AbruffehlerEntwertetDieGehalteneUeberlagerungImSelbenLaufUndStartetDieEigeneFolge() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            #expect(finishedShown(rig, "a-1-1") == true && button(rig) == "a-1-2", "der Fremdstand steht")
            let reads = rig.recorder.reads
            try #require(rig.probe.hiddenGroups).forcedRefreshFailure = true
            rig.probe.playButton?()
            await settleLong { finishedShown(rig, "a-1-1") != true }
            #expect(finishedShown(rig, "a-1-1") != true, "die Anzeige fällt zurück")
            #expect(shown(rig)?.rowAnnouncements["a-1-1"]?.contains("Gesehen") == false, "auch die Ansage")
            #expect(button(rig) == "a-1-1", "auch der Knopf (und damit die automatische Staffel)")
            #expect(rig.probe.opened.map(\.streamID) == ["a-1-1"], "genau ein Start: die eigene Folge")
            #expect(rig.recorder.reads == reads, "ohne neuen Lauf, der Katalog blieb unverändert")
            await rig.hosted.close()
        }
    }
}

/// Hält die Zelle der Hülle für den Leser des Tests (nur Tests).
@MainActor final class CellBox {
    private(set) var cell: M3UHiddenGroupsCell?
    func set(_ cell: M3UHiddenGroupsCell) { self.cell = cell }
}

/// Ein Zähler für nebenläufige Aufrufe (nur Tests).
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
    var value: Int { lock.withLock { count } }
}
#endif
