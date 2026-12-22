import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Gehostete Kern- und Rückfalltests des Folgenstands der Xtream-Seite** (B-908 P5d-4, Plan §29.29.4):
/// ES-H1 bis ES-H8, ES-H13, ES-H15 bis ES-H19, ES-H21 bis ES-H23, N4.
@Suite(.serialized)
@MainActor
struct SeriesStandHostedTests: SeriesStandWorld {
    let sourceSnapshot = SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Prüf-Xtream", credentialRef: nil, createdAt: Date())

    // MARK: Positive Anzeige und Basis-Rückfall

    @Test func esH1FolgeInAndererFassungFertigZeigtGesehen() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 1, position: 0, finished: true)])
            let stream1 = episodeStreamID("a", 1, 1)
            #expect(finishedShown(rig, stream1) == true)
            #expect(shown(rig)?.rowAnnouncements[stream1]?.contains("Gesehen") == true)
            #expect(rig.recorder.reads == 1)
            #expect(rig.recorder.overlayBuilds == 1)
        }
    }

    @Test func esH2KnopfzielUndStartstaffelFolgenDemTitelstand() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(season: 2, number: 1, position: 600, finished: false)],
                seasons: [1: 2, 2: 2]
            )
            #expect(button(rig) == episodeStreamID("a", 2, 1))
            #expect(page(rig.hosted)?.selectedSeason == "Staffel 2")
        }
    }

    @Test func esH3FremderTeilstandZeigtBalkenRestzeitUndStartwahl() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 1, position: 600, duration: 1_800, finished: false)])
            let stream1 = episodeStreamID("a", 1, 1)
            #expect(positionShown(rig, stream1) == 600)
            #expect(shown(rig)?.rowAnnouncements[stream1]?.contains("Noch 20 Min") == true)
            #expect(shown(rig)?.buttonAnnouncement?.contains("20 Min übrig") == true)
            await settleLong { rowDialogFrame(rig, stream1)?.requiresChoice == true }
            #expect(rowDialogFrame(rig, stream1)?.requiresChoice == true, "die Zeile von Folge 1 verlangt die Startwahl")
        }
    }

    @Test func esH18LeereLesungBleibtBitgleichZurBasis() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [])
            #expect(shown(rig)?.snapshots.isEmpty == true)
            #expect(button(rig) == episodeStreamID("a", 1, 1))
            #expect(rig.recorder.overlayBuilds == 0)
        }
    }

    @Test func esH21EineFassungKeineUeberlagerungEigeneMarkenPositiv() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(version: "a", number: 1, position: 0, finished: true)], versions: ["a"]
            )
            #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == true)
            #expect(button(rig) == episodeStreamID("a", 1, 2))
            #expect(rig.recorder.overlayBuilds == 0)
        }
    }

    // MARK: Rückkehr, Sperre, Katalog, Tor, Schalter

    @Test func esH4RueckkehrAusDemPlayerMitJuengeremEigenenStandEigeneWerteOhneNeuenLeseraufruf() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 1, position: 600, updated: 100)])
            let readsBefore = rig.recorder.reads
            let stream1 = episodeStreamID("a", 1, 1)
            #expect(positionShown(rig, stream1) == 600)
            try addRow(rig, .init(version: "a", number: 1, position: 1_200, updated: 200))
            let endsBefore = rig.probe.returnTaskEnds
            rig.probe.playerDismissed?()
            await settleLong { rig.probe.returnTaskEnds > endsBefore }
            await settleLong { positionShown(rig, stream1) == 1_200 }
            #expect(positionShown(rig, stream1) == 1_200)
            #expect(rig.recorder.reads == readsBefore)
        }
    }

    @Test func esH5SperreEntwertetImSelbenZeichnenUndLiestOhneDieGesperrteFassungNeu() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(rows: [.init(number: 1, position: 0, finished: true)], model: model)
            let stream1 = episodeStreamID("a", 1, 1)
            #expect(finishedShown(rig, stream1) == true)
            #expect(button(rig) == episodeStreamID("a", 1, 2))
            let readsBefore = rig.recorder.reads
            await lockGroup(model, "b")
            await settleLong { rig.recorder.reads > readsBefore && rig.recorder.finishes >= 2 }
            #expect(finishedShown(rig, stream1) == nil)
            #expect(shown(rig)?.rowAnnouncements[stream1]?.contains("Gesehen") == false)
            #expect(button(rig) == stream1)
            #expect(shown(rig)?.buttonAnnouncement?.contains("Noch") == false)
        }
    }

    @Test func esH6KatalogzaehlerEntwertetUndNachNeuemLaufIstDerStandWiederDa() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 1, position: 0, finished: true)])
            let readsBefore = rig.recorder.reads
            rig.hosted.model.noteCatalogChanged()
            await settleLong { rig.recorder.reads > readsBefore && rig.recorder.finishes >= 2 }
            #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == true)
        }
    }

    @Test func esH7TorZuBasisseiteNullAufrufeUndSchliessenBeiOffenerSeite() async throws {
        try await withDebugGate(false) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], waitsForRead: false,
                mode: DetailVersionVisit.series(gateOpen: false, userEnabled: true, isXtream: true)
            )
            await settleLong { rig.script.calls.count == 1 }
            #expect(rig.recorder.reads == 0)
        }
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 1, position: 0, finished: true)])
            #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == true)
            await withDebugGate(false) {
                rig.hosted.model.noteCatalogChanged()
                await settleLong { finishedShown(rig, episodeStreamID("a", 1, 1)) == nil }
                #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == nil)
            }
        }
    }

    @Test func esH8NutzerschalterAusBasisseiteNullAufrufe() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], waitsForRead: false,
                mode: DetailVersionVisit.series(gateOpen: true, userEnabled: false, isXtream: true)
            )
            await settleLong { rig.script.calls.count == 1 }
            #expect(rig.recorder.reads == 0)
        }
    }

    @Test func n4TorZuBeimEinstiegHatKeinenBesitzerDerAbfrage() async throws {
        try await withDebugGate(false) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], waitsForRead: false,
                mode: DetailVersionVisit.series(gateOpen: false, userEnabled: true, isXtream: true)
            )
            await settleLong { rig.script.calls.count == 1 }
            #expect(rig.probe.hiddenGroups == nil)
        }
    }

    // MARK: Neuladen, Fehler, Erstes Bild, Vorauswahl, Neuzeichnen, Sperrwechsel, Abbruch

    @Test func esH13NeuladenDerListeLiestNeuUndDieAlteUeberlagerungLiegtNieAufDerNeuen() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 1, position: 0, finished: true)])
            let stream1 = episodeStreamID("a", 1, 1)
            #expect(finishedShown(rig, stream1) == true)
            let readsBefore = rig.recorder.reads
            let imagesBefore = rig.recorder.images.count
            rig.recorder.gate(.afterReader).holds = true
            rig.probe.reload?()
            await settleLong { rig.recorder.gate(.afterReader).heldCount == 1 }
            #expect(rig.recorder.reads > readsBefore)
            // Solange der neue Lauf nicht abgeschlossen ist, liegt keine alte Überlagerung auf der neuen Liste.
            #expect(finishedShown(rig, stream1) == nil)
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishes >= 2 && finishedShown(rig, stream1) == true }
            #expect(rig.recorder.images.count > imagesBefore)
            #expect(finishedShown(rig, stream1) == true)
        }
    }

    @Test func esH15LesefehlerErledigtOhneWertEigenerStandSeiteBedienbar() async throws {
        try await withDebugGate(true) {
            let failing: EpisodeStandReaders.Read = { _, _, _, _, _, _ in throw StandReaderLatch.Failure() }
            let rig = try await standRig(
                rows: [.init(version: "a", number: 1, position: 300, updated: 50)], reader: failing
            )
            let stream1 = episodeStreamID("a", 1, 1)
            #expect(positionShown(rig, stream1) == 300)
            #expect(rig.recorder.overlayBuilds == 0)
            rig.probe.playButton?()
            #expect(rig.probe.opened.map(\.streamID) == [stream1])
        }
    }

    @Test func esH16AngehaltenerLeserHaeltDieSeiteImLadezustandUndDasErsteBildHatDieUeberlagerung() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], waitsForRead: false, holds: [.afterReader]
            )
            await settleLong { rig.recorder.gate(.afterReader).heldCount == 1 }
            #expect(page(rig.hosted)?.phase == .loading)
            rig.recorder.gate(.afterReader).release()
            await settleLong { page(rig.hosted)?.phase == .loaded && rig.recorder.finishes >= 1 }
            let firstLoadedIndex = rig.hosted.probe.pages.firstIndex { $0.phase == .loaded }
            #expect(firstLoadedIndex != nil)
            #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == true)
            #expect(button(rig) == episodeStreamID("a", 1, 2))
        }
    }

    @Test func esH17WeiterschauenVorauswahlBehaeltIhrKnopfzielUnterDerUeberlagerung() async throws {
        try await withDebugGate(true) {
            let preferred = episodeStreamID("a", 1, 3)
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], preferred: preferred
            )
            #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == true)
            #expect(button(rig) == preferred)
        }
    }

    @Test func esH19FuenfzigNeuzeichnungenBauenKeineUeberlagerungNeu() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 1, position: 0, finished: true)])
            let builds = rig.recorder.overlayBuilds
            for _ in 0..<50 {
                rig.hosted.window.rootViewController?.view.setNeedsLayout()
                rig.hosted.window.rootViewController?.view.layoutIfNeeded()
            }
            #expect(rig.recorder.overlayBuilds == builds)
        }
    }

    @Test func esH22SperrwechselZwischenErfassungUndLeserErgebnisVerworfenWiederholungMitNeuemSperrstand() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let box = LockedSnapshotsBox()
            let reader: EpisodeStandReaders.Read = { container, entry, key, ids, locks, enabled in
                box.append(locks)
                return try await EpisodeStandReaders.live(container, entry, key, ids, locks, enabled)
            }
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], model: model,
                waitsForRead: false, holds: [.afterReader], reader: reader
            )
            await settleLong { rig.recorder.gate(.afterReader).heldCount == 1 }
            await lockGroup(model, "b")
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishes >= 2 }
            #expect(rig.recorder.finishOutcomes.contains(false))
            #expect(box.snapshots.count >= 2)
            #expect(box.snapshots.last == model.lockSnapshot)
            #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == nil)
        }
    }

    @Test func esH23TaskAbbruchAlleinKeinAngenommenesFinish() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], waitsForRead: false, holds: [.afterReader]
            )
            await settleLong { rig.recorder.gate(.afterReader).heldCount == 1 }
            rig.hosted.window.rootViewController = nil
            await settleLong { rig.recorder.runEnds == 0 }
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.runEnds >= 1 }
            #expect(rig.recorder.finishOutcomes.allSatisfy { !$0 })
            #expect(rig.recorder.overlayBuilds == 0)
        }
    }
}

private final class LockedSnapshotsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [ContentLockSnapshot] = []
    var snapshots: [ContentLockSnapshot] { lock.withLock { values } }
    func append(_ snapshot: ContentLockSnapshot) { lock.withLock { values.append(snapshot) } }
}
#endif
