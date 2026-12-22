import Foundation
import Testing
import IPTVDownloads
import IPTVSync
@testable import IPTVPlayerSession

/// Die Tabelle von `PlaybackStartGate` (B-859, B-860 PR 3a): Gefragt wird nur bei Grenze 1, ohne eigene
/// Sperre und mit eigenem laufenden Transfer desselben Kontos — oder (PR 3a) mit einem anderen eigenen
/// Gerät auf dem Konto. Höchstens eine Frage, eigener Download zuerst.
@Suite("PlaybackStartGate")
struct PlaybackStartGateTests {
    private let running = PlaybackStartAssessment.OwnTransfer(percent: 64, resumable: false)
    private let resumable = PlaybackStartAssessment.OwnTransfer(percent: 12, resumable: true)

    @Test func askingNeedsAllThreeConditions() {
        let single = ConnectionLimit.single(account: "a")
        #expect(PlaybackStartGate.decide(limit: single, ownHoldCount: 0, ownTransfer: running)
                == .askPauseDownload(percent: 64, resumable: false))
        #expect(PlaybackStartGate.decide(limit: single, ownHoldCount: 0, ownTransfer: resumable)
                == .askPauseDownload(percent: 12, resumable: true))
    }

    @Test func noTransferMeansNoQuestion() {
        #expect(PlaybackStartGate.decide(
            limit: .single(account: "a"), ownHoldCount: 0, ownTransfer: nil
        ) == .start)
    }

    @Test func anExistingOwnHoldMeansNoQuestion() {
        // Zappen, Bild-in-Bild-Rückkehr und „nächste Folge": Die Sperre ist schon da.
        #expect(PlaybackStartGate.decide(
            limit: .single(account: "a"), ownHoldCount: 1, ownTransfer: running
        ) == .start)
    }

    @Test func otherLimitsNeverAsk() {
        #expect(PlaybackStartGate.decide(limit: .multiple, ownHoldCount: 0, ownTransfer: running) == .start)
        #expect(PlaybackStartGate.decide(limit: .unknown, ownHoldCount: 0, ownTransfer: running) == .start)
    }

    @Test func theAssessmentOverloadAgrees() {
        let assessment = PlaybackStartAssessment(
            limit: .single(account: "a"), ownHoldCount: 0, transfer: running
        )
        #expect(PlaybackStartGate.decide(assessment) == .askPauseDownload(percent: 64, resumable: false))
        #expect(PlaybackStartGate.decide(.unrestricted) == .start)
    }

    // MARK: B-860 PR 3a — fremdes Gerät

    private let foreignPlayback = PlaybackStartAssessment.ForeignOccupant(kind: .playback, deviceName: "iPad")
    private let foreignDownload = PlaybackStartAssessment.ForeignOccupant(kind: .download, deviceName: "iPhone")

    @Test func aForeignPlaybackOnASingleAccountAsksBeforeStart() {
        let single = ConnectionLimit.single(account: "a")
        #expect(PlaybackStartGate.decide(
            limit: single, ownHoldCount: 0, ownTransfer: nil, foreign: foreignPlayback
        ) == .askForeignPlayback(deviceName: "iPad"))
        // Die Assessment-Überladung stimmt überein.
        let assessment = PlaybackStartAssessment(
            limit: single, ownHoldCount: 0, transfer: nil, foreign: foreignPlayback
        )
        #expect(PlaybackStartGate.decide(assessment) == .askForeignPlayback(deviceName: "iPad"))
    }

    @Test func anOwnTransferOutranksAnyForeignConflict() {
        let single = ConnectionLimit.single(account: "a")
        for foreign in [foreignPlayback, foreignDownload] {
            #expect(PlaybackStartGate.decide(
                limit: single, ownHoldCount: 0, ownTransfer: running, foreign: foreign
            ) == .askPauseDownload(percent: 64, resumable: false), "Ein Dialog je Start: der eigene Download zuerst.")
        }
    }

    @Test func aForeignDownloadAsksOnlyWithoutForeignPlayback() {
        let single = ConnectionLimit.single(account: "a")
        #expect(PlaybackStartGate.decide(
            limit: single, ownHoldCount: 0, ownTransfer: nil, foreign: foreignDownload
        ) == .askForeignDownload(deviceName: "iPhone"))
        // Ohne fremde Belegung startet die Wiedergabe sofort; die Wahl „Wiedergabe vor Download“ trifft
        // die Auswahl des Fremden (`startConflict`), das Gate bekommt genau einen Kandidaten.
        #expect(PlaybackStartGate.decide(limit: single, ownHoldCount: 0, ownTransfer: nil, foreign: nil) == .start)
        #expect(PlaybackStartGate.decide(PlaybackStartAssessment(
            limit: single, ownHoldCount: 0, transfer: nil
        )) == .start, "Die Assessment ohne `foreign` verhält sich wie vor PR 3a.")
    }

    @Test func aHeldAccountOrAMultiConnectionLimitNeverAsksAboutForeignDevices() {
        for foreign in [foreignPlayback, foreignDownload] {
            // Zappen, Bild-in-Bild-Rückkehr, nächste Folge: Die Sperre ist schon da.
            #expect(PlaybackStartGate.decide(
                limit: .single(account: "a"), ownHoldCount: 1, ownTransfer: nil, foreign: foreign
            ) == .start)
            #expect(PlaybackStartGate.decide(
                limit: .multiple, ownHoldCount: 0, ownTransfer: nil, foreign: foreign
            ) == .start)
            #expect(PlaybackStartGate.decide(
                limit: .unknown, ownHoldCount: 0, ownTransfer: nil, foreign: foreign
            ) == .start)
        }
    }
}
