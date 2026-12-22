import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Der Folgenstand der M3U-Seite, Läufe und Aufträge** (B-908 P5d-3b, Plan §29.29.4): ES-H9 bis ES-H11 und ES-O1 bis ES-O3 —
/// jede Ersetzung (Fassung, Einstieg, Ladelauf, Stempel) bei angehaltenem Leser, Ordnung nur über Halter und Zähler.
@Suite(.serialized) @MainActor struct M3UStandRunsHostedTests: M3UStandWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private var standard: [StandRow] { [StandRow(number: 1, finished: true), StandRow(number: 2)] }

    // MARK: Läufe und Aufträge (ES-H9 bis ES-H11, ES-O1 bis ES-O3)

    @Test func esH9FassungswechselBeiAngehaltenemLeserSchreibtNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard, waitsForRead: false, holds: [.afterReader])
            await settleLong { rig.recorder.gate(.afterReader).heldCount >= 1 }
            await settleLong { rig.probe.frames.contains { $0.presentation != nil } }
            try pick(rig.hosted, "b")()
            await settleLong { shownKey(rig.hosted) == "b" }
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishes >= 2 }
            // Ohne Reihenfolge (B-986, wie der Xtream-Zwilling): Hat die neue Seite ihr Lesen schon beendet, wenn der Halter
            // aufgeht, nimmt sie ihr Ergebnis vor der Ablehnung der alten an.
            #expect(rig.recorder.finishOutcomes.filter { !$0 }.count == 1, "das Ergebnis der ersetzten Seite wird abgelehnt")
            #expect(rig.recorder.finishOutcomes.filter { $0 }.count >= 1, "die neue Seite nimmt ihr eigenes an")
            #expect(rig.recorder.overlayBuilds == 0, "aus dem verworfenen Ergebnis entstand keine Überlagerung")
            #expect(finishedShown(rig, "b-1-1") == true, "Fassung b zeigt ihren eigenen Stand (positiv)")
            await rig.hosted.close()
        }
    }

    @Test func esH10ZweiterEinstiegBeiAngehaltenemLeserDieAlteHuelleBeginntNichtMehr() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard, waitsForRead: false, holds: [.beforeBegin])
            await settleLong { rig.recorder.gate(.beforeBegin).heldCount >= 1 }
            rig.hosted.navigator.series = dirRow("b")
            await settleLong { shownKey(rig.hosted) == "b" }
            rig.recorder.gate(.beforeBegin).release()
            await settleLong { page(rig.hosted)?.phase == .loaded && rig.recorder.finishes >= 1 }
            await settle()
            #expect(rig.recorder.reads == 1, "nur die neue Hülle liest; die alte beginnt nichts mehr")
            await rig.hosted.close()
        }
    }

    @Test func esH11ZweiLaeufeVertauschtDerAeltereWirdVerworfen() async throws {
        try await withDebugGate(true) {
            let stand = { (id: String, position: Double, finished: Bool) in
                TitleEpisodeStand(streamID: id, positionSeconds: position, durationSeconds: 1_800, updatedAt: base.addingTimeInterval(100), finished: finished)
            }
            let first = TitleEpisodeStandReading(foreign: [EpisodeNumbering(season: 1, episode: 1)!: stand("b-1-1", 0, true)])
            let second = TitleEpisodeStandReading(foreign: [EpisodeNumbering(season: 1, episode: 2)!: stand("b-1-2", 900, false)])
            let latch = StandReaderLatch(readings: [1: .own, 2: first, 3: second])
            let rig = try await standRig(rows: [], waitsForRead: false, reader: latch.read)
            await settleLong { latch.callCount >= 1 }
            latch.release(1)
            await settleLong { page(rig.hosted)?.phase == .loaded && rig.recorder.finishes >= 1 }
            noteCatalogChanged(rig)
            await settleLong { latch.callCount >= 2 }
            noteCatalogChanged(rig)
            await settleLong { latch.callCount >= 3 }
            latch.release(3)
            await settleLong { rig.recorder.finishes >= 2 }
            latch.release(2)
            await settleLong { rig.recorder.finishes >= 3 }
            #expect(finishedShown(rig, "a-1-1") != true, "der ältere Lauf (erste Lesung) wurde verworfen")
            #expect(positionShown(rig, "a-1-2") == 900, "es gilt der jüngste Lauf")
            await rig.hosted.close()
        }
    }

    @Test func esO1AlterAuftragMutiertVorDemErstenBeginNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard, waitsForRead: false, holds: [.beforeBegin])
            await settleLong { rig.recorder.gate(.beforeBegin).heldCount >= 1 }
            // Ein neuer Ladelauf ersetzt den Auftrag, bevor der alte `begin` erreicht.
            rig.probe.reload?()
            await settle()
            rig.recorder.gate(.beforeBegin).release()
            await settleLong { page(rig.hosted)?.phase == .loaded && rig.recorder.finishes >= 1 }
            #expect(rig.recorder.begins == 1 && rig.recorder.reads == 1, "nur der neue Lauf begann; der alte Auftrag mutierte nichts und rief den Leser nicht")
            await rig.hosted.close()
        }
    }

    @Test func esO2AuftragNachDemLeserErsetztSchreibtNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard, waitsForRead: false, holds: [.afterReader])
            await settleLong { rig.recorder.gate(.afterReader).heldCount >= 1 }
            // Der Nachfolger hat seinen Auftrag reserviert, erreicht den Standleser aber erst
            // nach der Ablehnung des Vorgängers. Die Reihenfolge der Freigaben ist damit eindeutig.
            rig.script.holdProgress(true)
            rig.probe.reload?()
            await settleLong { rig.script.heldProgressCount == 1 }
            #expect(rig.script.heldProgressCount == 1)
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishes >= 1 }
            #expect(rig.recorder.finishOutcomes == [false])
            rig.script.releaseProgress()
            await settleLong { page(rig.hosted)?.phase == .loaded && rig.recorder.finishes >= 2 && finishedShown(rig, "a-1-1") == true }
            #expect(rig.recorder.finishOutcomes.first == false, "der ersetzte Lauf wird abgelehnt und schreibt nichts")
            #expect(rig.recorder.finishOutcomes.last == true && finishedShown(rig, "a-1-1") == true, "der neue Lauf gilt (positiv)")
            await rig.hosted.close()
        }
    }

    @Test func esO3KeineWiederholungWennDerBesuchVorDemZweitenAufrufErsetztWurde() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard, waitsForRead: false, holds: [.afterReader])
            await settleLong { rig.recorder.gate(.afterReader).heldCount >= 1 }
            rig.recorder.gate(.beforeRetry).holds = true
            noteCatalogChanged(rig) // Stempelwechsel: die Annahme scheitert allein daran → Wiederholung
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.gate(.beforeRetry).heldCount >= 1 }
            let reads = rig.recorder.reads
            try pick(rig.hosted, "b")()
            await settleLong { shownKey(rig.hosted) == "b" }
            rig.recorder.gate(.beforeRetry).release()
            await settleLong { page(rig.hosted)?.phase == .loaded && rig.recorder.finishes >= 2 }
            await settle()
            #expect(rig.recorder.reads <= reads + 1, "die Wiederholung der ersetzten Seite ruft den Leser nicht mehr (nur die neue Seite liest)")
            await rig.hosted.close()
        }
    }
}
#endif
