import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Startwahl-Dialoge, Ausblendungen und Einzelsperre der Xtream-Seite** (B-908 P5d-4, Plan §29.29.4):
/// ES-D1 bis ES-D7, ES-D9 [X], ES-H24/24b/24c/24d/24e, ES-H25.
@Suite(.serialized)
@MainActor
struct SeriesStandChoiceHostedTests: SeriesStandWorld {
    let sourceSnapshot = SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Prüf-Xtream", credentialRef: nil, createdAt: Date())

    @Test func esD1UndD2ZeileAntwortStartetDieAngeboteneFolge() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 1, position: 600, finished: false)])
            let stream1 = episodeStreamID("a", 1, 1)
            let frame1 = try await openRowDialog(rig, stream1)
            frame1.answer(.automatic)
            #expect(rig.probe.opened.last?.streamID == stream1)
            #expect(rig.probe.opened.last?.policy == .automatic)
            let frame2 = try await openRowDialog(rig, stream1)
            frame2.answer(.fromStart)
            #expect(rig.probe.opened.last?.streamID == stream1)
            #expect(rig.probe.opened.last?.policy == .fromStart)
        }
    }

    @Test func esD3ZeileEntwertungSchliesstDenDialogUndFestgehalteneAntwortenStartenNichts() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(rows: [.init(number: 1, position: 600, finished: false)], model: model)
            let stream1 = episodeStreamID("a", 1, 1)
            let frame = try await openRowDialog(rig, stream1)
            await lockGroup(model, "b")
            await settleLong { frame.isOpen() == false }
            frame.answer(.automatic)
            frame.answer(.fromStart)
            #expect(rig.probe.opened.isEmpty)
        }
    }

    @Test func esD4HauptknopfEntwertungStartetWederAlteNochNeueZielfolge() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(
                rows: [.init(number: 3, position: 600, finished: false)], model: model
            )
            #expect(button(rig) == episodeStreamID("a", 1, 3))
            let frame = try await openButtonDialog(rig)
            await lockGroup(model, "b")
            await settleLong { button(rig) == episodeStreamID("a", 1, 1) && frame.isOpen() == false }
            frame.answer(.automatic)
            frame.answer(.fromStart)
            #expect(rig.probe.opened.isEmpty)
        }
    }

    @Test func esD4bReinerZielwechselOhneUeberlagerungDieAlteAntwortStartetNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(version: "a", number: 3, position: 600, updated: 100)], versions: ["a"]
            )
            #expect(button(rig) == episodeStreamID("a", 1, 3))
            let frame = try await openButtonDialog(rig)
            // Eigener Stand wechselt das Knopfziel auf Folge 1 (ohne Überlagerung).
            try addRow(rig, .init(version: "a", number: 1, position: 500, updated: 200))
            let endsBefore = rig.probe.returnTaskEnds
            rig.probe.playerDismissed?()
            await settleLong { rig.probe.returnTaskEnds > endsBefore && button(rig) == episodeStreamID("a", 1, 1) }
            frame.answer(.automatic)
            #expect(rig.probe.opened.isEmpty)
        }
    }

    @Test func esD5HauptknopfGueltigBeideAntwortenStartenDieAngeboteneFolge() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 2, position: 600, finished: false)])
            let stream2 = episodeStreamID("a", 1, 2)
            let frame1 = try await openButtonDialog(rig)
            frame1.answer(.automatic)
            #expect(rig.probe.opened.last?.streamID == stream2)
            #expect(rig.probe.opened.last?.policy == .automatic)
            let frame2 = try await openButtonDialog(rig)
            frame2.answer(.fromStart)
            #expect(rig.probe.opened.last?.streamID == stream2)
            #expect(rig.probe.opened.last?.policy == .fromStart)
        }
    }

    @Test func esD6FestgehalteneAntwortNachFassungswechselStartetNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 1, position: 600, finished: false)])
            let frame = try await openRowDialog(rig, episodeStreamID("a", 1, 1))
            await settleLong { rig.probe.frames.last?.presentation != nil }
            try pick(rig.hosted, "b")()
            await settleLong { shownSeries(rig.hosted) == "b" }
            frame.answer(.automatic)
            #expect(rig.probe.opened.isEmpty)
        }
    }

    @Test func esD7FestgehalteneAntwortNachEinstiegswechselStartetNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 1, position: 600, finished: false)])
            let frame = try await openRowDialog(rig, episodeStreamID("a", 1, 1))
            rig.hosted.navigator.snapshot = seriesRow("b")
            await settleLong { page(rig.hosted)?.seriesStreamID == "b" }
            frame.answer(.automatic)
            #expect(rig.probe.opened.isEmpty)
        }
    }

    /// **ES-D9 [X]:** Zeile mit Download-Bedienung (`SeriesDetailScreen+Downloads.episodeRow`): dieselbe Startwahl-Bindung,
    /// ES-D1 (gültige Antwort startet) und ES-D3 (Entwertung schließt, alte Antwort startet nichts) gelten.
    @Test func esD9ZeileMitDownloadBedienungHatDieselbeBindungUndSchliesstBeiEntwertung() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let spy = SeriesDownloadSpy()
            let rig = try await standRig(
                rows: [.init(number: 1, position: 600, finished: false)], model: model, downloads: spy.controller
            )
            let stream1 = episodeStreamID("a", 1, 1)
            // Download-Zeile ist verdrahtet und trägt dieselbe Startwahl-Bindung.
            #expect(rig.probe.downloads != nil)
            let validFrame = try await openRowDialog(rig, stream1)
            validFrame.answer(.automatic)
            #expect(rig.probe.opened.map(\.streamID) == [stream1])
            let staleFrame = try await openRowDialog(rig, stream1)
            await lockGroup(model, "b")
            await settleLong { staleFrame.isOpen() == false }
            staleFrame.answer(.automatic)
            staleFrame.answer(.fromStart)
            #expect(rig.probe.opened.count == 1)
        }
    }

    @Test func esH7bTorSchliesstAlteAntwortenStartenNichtFrischeTippsStartenDieEigeneFolge() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [
                .init(version: "a", number: 1, position: 400, updated: 50),
                .init(version: "b", number: 1, position: 900, updated: 100)
            ])
            let stream1 = episodeStreamID("a", 1, 1)
            let oldRow = try await openRowDialog(rig, stream1)
            let oldButton = try await openButtonDialog(rig)
            try await withDebugGate(false) {
                rig.hosted.model.noteCatalogChanged()
                await settleLong {
                    positionShown(rig, stream1) == 400
                        && rig.choices.latest[.playButton]?.isOpen() == false
                        && rowDialogFrame(rig, stream1)?.isOpen() == false
                        && rig.hosted.window.rootViewController?.presentedViewController == nil
                }
                oldRow.answer(.automatic)
                oldButton.answer(.automatic)
                #expect(rig.probe.opened.isEmpty)
                let freshRow = try await openRowDialog(rig, stream1)
                freshRow.answer(.automatic)
                #expect(rig.probe.opened.map(\.streamID) == [stream1])
                await settleLong { rig.hosted.window.rootViewController?.presentedViewController == nil }
                let freshButton = try await openButtonDialog(rig)
                freshButton.answer(.fromStart)
                #expect(rig.probe.opened.count == 2)
                #expect(rig.probe.opened.last?.policy == .fromStart)
            }
        }
    }

    // MARK: Ausblendungen (ES-H24 bis ES-H24e) und Einzelsperre (ES-H25)

    @Test func esH24AusblendungOhneNeuzeichnenEigenerStandNeuerLaufUndEinblendenKehrtZurueck() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 1, position: 0, finished: true)])
            let stream1 = episodeStreamID("a", 1, 1)
            #expect(finishedShown(rig, stream1) == true)
            let readsBefore = rig.recorder.reads
            try hideGroup(rig, "b", hidden: true)
            await settleLong { rig.recorder.reads > readsBefore && finishedShown(rig, stream1) == nil }
            #expect(finishedShown(rig, stream1) == nil)
            let readsAfterHide = rig.recorder.reads
            try hideGroup(rig, "b", hidden: false)
            await settleLong { rig.recorder.reads > readsAfterHide && finishedShown(rig, stream1) == true }
            #expect(finishedShown(rig, stream1) == true)
        }
    }

    @Test func esH24bAngehaltenerLeserDieMarkeWirdLiveGelesenDasErgebnisWirdVerworfen() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], waitsForRead: false, holds: [.afterReader]
            )
            await settleLong { rig.recorder.gate(.afterReader).heldCount == 1 }
            try hideGroup(rig, "b", hidden: true)
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishes >= 2 }
            #expect(rig.recorder.finishOutcomes.contains(false))
            #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == nil)
        }
    }

    @Test func esH24cFestgehalteneDialogantwortBeimAusblendenStartetNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 1, position: 600, finished: false)])
            let frame = try await openRowDialog(rig, episodeStreamID("a", 1, 1))
            try hideGroup(rig, "b", hidden: true)
            await settleLong { frame.isOpen() == false }
            frame.answer(.automatic)
            #expect(rig.probe.opened.isEmpty)
        }
    }

    @Test func esH24dLeserKehrtVorDemRueckrufDerAbfrageZurueckKeinStandWirdUebernommen() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(
                rows: [.init(number: 1, position: 0, finished: true)], waitsForRead: false, holds: [.afterReader]
            )
            await settleLong { rig.recorder.gate(.afterReader).heldCount == 1 }
            rig.probe.hiddenGroups?.holdsOwnerPublish = true
            try hideGroup(rig, "b", hidden: true)
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishes >= 2 }
            #expect(rig.recorder.finishOutcomes.contains(false))
            #expect(finishedShown(rig, episodeStreamID("a", 1, 1)) == nil)
        }
    }

    @Test func esH24eDialogantwortVorDemRueckrufDerAbfrageStartetNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [.init(number: 1, position: 600, finished: false)])
            let frame = try await openRowDialog(rig, episodeStreamID("a", 1, 1))
            rig.probe.hiddenGroups?.holdsOwnerPublish = true
            try hideGroup(rig, "b", hidden: true)
            frame.answer(.automatic)
            #expect(rig.probe.opened.isEmpty)
        }
    }

    @Test func esH25GesperrteEigeneFolgeBekommtKeineAnreicherungDieFreieSchon() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let ownEpisode2 = episodeStreamID("a", 1, 2)
            model.lockList = try #require(ContentLockList(
                locksRecognizedAdult: true,
                lockedChannels: [LockedChannelKey(sourceID: sourceSnapshot.id, kind: .series, streamID: ownEpisode2)]
            ))
            model.relock()
            let rig = try await standRig(
                rows: [
                    .init(number: 1, position: 0, finished: true),
                    .init(number: 2, position: 0, finished: true)
                ],
                model: model
            )
            let ownEpisode1 = episodeStreamID("a", 1, 1)
            #expect(finishedShown(rig, ownEpisode1) == true)
            #expect(finishedShown(rig, ownEpisode2) == nil)
            #expect(shown(rig)?.rowAnnouncements[ownEpisode2]?.contains("Gesehen") == false)
        }
    }
}
#endif
