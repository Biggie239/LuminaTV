import AVFoundation
import CoreMedia
import Foundation
import SwiftUI
import UIKit
import Testing
@testable import IPTVPlayer_iOS
import IPTVPlayback
import IPTVModels
import VLCKit

/// B-930 D2-4b: Engine-Wege des Gegenmittels (verzögerte Ereignisse, Pausenwunsch im Halt, Bedienung im Warten auf den Abbau).
struct TwoTrackLive {
    let server: HeaderRecordingServer
    let item: MediaItem
    let file: URL
}

extension VLCHeldResumeHostedTests {
    /// Das verzögerte Selbsthalt-Ereignis kommt, während VLC wieder spielt: Es nimmt weder Uhrprobe noch Position — verglichen werden
    /// die Werte **vor** der Zustellung.
    @MainActor
    @Test func aDelayedSelfHaltEventTakesNoPositionBeforeTheGateHolds() async throws {
        let file = try await ArchiveTestMovie.make(name: "h7-r2p1", seconds: 12)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing && rig.engine.run.clock.lastCredibleTime != nil })
        rig.engine.stopRunTasks()
        let relay = try #require(rig.engine.eventRelay)
        let stamp = try #require(rig.engine.gate.activeStamp)
        let seconds = rig.engine.run.confirmedSeconds
        let fraction = rig.engine.run.confirmedFraction
        let position = try #require(rig.engine.run.rawPosition)
        let fractionSampleTimes = rig.engine.run.confirmedFractionSamples.map(\.0)
        let credible = rig.engine.run.clock.lastCredibleTime
        let furthest = rig.engine.gate.budget.furthest
        try? await Task.sleep(for: .seconds(1)) // VLC spielt weiter, das Pausenereignis kommt verspätet
        #expect(!rig.engine.gate.holdsPositionWrites, "Vorbedingung: Das Gate führt noch keinen Halt")
        rig.engine.handleRelayEvent(.init(event: .paused, stamp: stamp), from: relay)
        let held = try #require(rig.engine.heldSnapshot, "Das Pausenereignis fror nichts ein")
        #expect(rig.engine.run.clock.lastCredibleTime == credible, "Uhrprobe beim Pausenereignis")
        #expect(rig.engine.run.confirmedSeconds == seconds && rig.engine.run.confirmedFraction == fraction, "bestätigte Lage beim Pausenereignis")
        #expect(rig.engine.run.rawPosition == position, "Position beim Pausenereignis")
        #expect(rig.engine.run.confirmedFractionSamples.map(\.0) == fractionSampleTimes, "Positionsverlauf beim Pausenereignis")
        #expect(rig.engine.gate.budget.furthest == furthest, "Fortschritt beim Pausenereignis")
        #expect(held.snapshot.confirmedSeconds == seconds, "Das Abbild trägt die vorlaufende Zeit")
    }

    /// Selbsthalt, Pausenwunsch, Sprung im Halt, spontanes Roh-Playing (echtes Ereignis): Abbild und Sprungziel gehören weiter demselben Halt.
    @MainActor
    @Test func aPauseWishKeepsSnapshotAndTargetAcrossASpontaneousPlaying() async throws {
        let file = try await ArchiveTestMovie.make(name: "h7-r2p2", seconds: 12)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing })
        rig.engine.stopRunTasks()
        let relay = try #require(rig.engine.eventRelay)
        let stamp = try #require(rig.engine.gate.activeStamp)
        rig.engine.handleRelayEvent(.init(event: .paused, stamp: stamp), from: relay) // Selbsthalt
        let first = try #require(rig.engine.heldSnapshot)
        let number = rig.engine.gate.haltEpoch
        rig.engine.pause() // Pausenwunsch
        rig.engine.seek(to: 5) // Sprung im Halt
        #expect(rig.engine.heldSeekTarget?.location == .seconds(5))
        rig.engine.handleRelayEvent(.init(event: .playing, stamp: stamp), from: relay) // VLC läuft von selbst weiter
        #expect(rig.engine.gate.haltEpoch == number, "Die Halt-Nummer änderte sich unter dem Wunsch")
        #expect(rig.engine.gate.isInEarlyHalt)
        let kept = try #require(rig.engine.currentHeldSnapshot, "Das Abbild des Halts ging verloren")
        #expect(kept.runAge == first.runAge, "Das Abbild wurde ersetzt")
        #expect(rig.engine.heldSeekTarget?.location == .seconds(5), "Das Sprungziel ging verloren")
    }

    /// Ein Live-Strom mit zwei Tonspuren (MP4 vom lokalen Server als „Live“: Profil „neu öffnen“).
    @MainActor
    private static func twoTrackLive(path: String) async throws -> TwoTrackLive {
        let file = try await ArchiveTestMovie.make(name: "h7-spuren", seconds: 14, networkOptimized: true, secondAudioTrack: true)
        let server = try await HeaderRecordingServer.start()
        server.serve(file: HeaderRecordingServer.ServedFile(body: try Data(contentsOf: file)), at: path)
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)\(path)"))
        return TwoTrackLive(server: server, item: MediaItem(id: "b930-spuren", title: "Live", url: url, streamType: .unknown, kind: .live), file: file)
    }

    /// Ton- und Untertitelwahl im verzögerten Abbau gilt für den Ersatzplayer.
    @MainActor
    @Test func aTrackChoiceDuringTheReopenWaitReachesTheReplacementPlayer() async throws {
        let live = try await Self.twoTrackLive(path: "/b930/spuren.mp4")
        let (server, item, file) = (live.server, live.item, live.file)
        defer { server.stop(); try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(item)
        rig.engine.play()
        rig.engine.pause()
        #expect(await rig.waitUntil(20) { rig.engine.audioTracks.count == 2 }, "Die zweite Tonspur erschien nie")
        try? await Task.sleep(for: .seconds(2))
        let current = rig.engine.currentAudioSelection
        let other = try #require(rig.engine.audioTracks.first { TrackSelection.track($0.id) != current }, "Keine andere Tonspur")
        rig.engine.stopDelayForTesting = 1.5
        rig.engine.play()
        #expect(rig.engine.heldReopenWaitingFor != nil, "Das Neuöffnen trat nicht ins Wartefenster ein")
        rig.engine.setAudioTrack(other.id)
        rig.engine.setSubtitleTrack(nil)
        rig.engine.setPlaybackRate(.double)
        rig.engine.seek(to: 5) // im Warten gibt es keinen Player, der springen könnte: abgelehnt, nicht offen gelassen
        #expect(rig.engine.gate.seek.stand != .pending, "Ein Sprung im Warten blieb offen")
        #expect(rig.engine.pendingStallRestore?.rate == .double, "Das Tempo im Warten wurde nicht vorgemerkt")
        #expect(rig.engine.pendingStallRestore?.audio == .track(other.id), "Die Tonwahl im Warten wurde nicht vorgemerkt")
        #expect(rig.engine.pendingStallRestore?.subtitle == .off, "Das Abschalten der Untertitel wurde nicht vorgemerkt")
        #expect(await rig.waitUntil(10) { rig.engine.heldReopenOpenedCount == 1 }, "Der Ersatzplayer wurde nie geöffnet")
        #expect(await rig.waitUntil(15) { rig.engine.currentAudioSelection == .track(other.id) }, "Der Ersatzplayer bekam die alte Tonspur")
    }

    @MainActor
    @Test(arguments: [false, true])
    func aLiveTrackChoiceSurvivesEitherSideOfTheReopen(afterOpening: Bool) async throws {
        let path = "/b930/track-boundary.mp4"
        let live = try await Self.twoTrackLive(path: path)
        defer { live.server.stop(); try? FileManager.default.removeItem(at: live.file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(live.item)
        rig.engine.play()
        rig.engine.pause()
        try #require(await rig.waitUntil(20) {
            rig.engine.state == .paused && rig.engine.audioTracks.count == 2 && rig.engine.currentAudioSelection.trackID != nil
        })
        let original = rig.engine.currentAudioSelection
        let wanted = try #require(rig.engine.audioTracks.first { TrackSelection.track($0.id) != original })
        // Reproduziert den älteren Stand, den der letzte spielende Takt hinterlassen kann.
        rig.engine.run.rememberedChoice = StallRestore(rate: .normal, audio: original, subtitle: .off)
        if afterOpening {
            var delayedFile = HeaderRecordingServer.ServedFile(body: try Data(contentsOf: live.file))
            delayedFile.responseDelay = 1.5
            live.server.serve(file: delayedFile, at: path)
        } else {
            rig.engine.setAudioTrack(wanted.id)
        }
        rig.engine.play()
        if afterOpening {
            try #require(await rig.waitUntil(10) { rig.engine.heldReopenOpenedCount == 1 })
            try #require(rig.engine.gate.phase == .opening)
            rig.engine.setAudioTrack(wanted.id)
            try await disableActiveSubtitleBeforePlaying(rig)
            #expect(rig.engine.run.rememberedChoice?.audio == .track(wanted.id))
            #expect(rig.engine.run.rememberedChoice?.subtitle == .off)
        }
        #expect(await rig.waitUntil(10) {
            rig.engine.heldReopenOpenedCount == 1 && rig.engine.currentAudioSelection == .track(wanted.id)
        }, "Der Ersatzplayer hat die jüngste Auswahl verloren")
    }

    enum InitialLiveTrackChoice: CaseIterable {
        case audio, subtitle, subtitlesOff
    }

    @MainActor
    @Test(arguments: InitialLiveTrackChoice.allCases)
    func firstChoiceInEarlyLiveHoldIsSavedBeforeReopen(choice: InitialLiveTrackChoice) async throws {
        let live = try await Self.twoTrackLive(path: "/b930/first-choice.mp4")
        defer { live.server.stop(); try? FileManager.default.removeItem(at: live.file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(live.item)
        rig.engine.play()
        rig.engine.pause()
        try #require(await rig.waitUntil(20) {
            rig.engine.state == .paused && rig.engine.audioTracks.count == 2 && rig.engine.currentAudioSelection.trackID != nil
        })
        try #require(rig.engine.run.rememberedChoice == nil)

        var audio: TrackSelection?
        var subtitle: TrackSelection?
        switch choice {
        case .audio:
            let wanted = try #require(rig.engine.audioTracks.first { TrackSelection.track($0.id) != rig.engine.currentAudioSelection })
            audio = .track(wanted.id)
            rig.engine.setAudioTrack(wanted.id)
        case .subtitle, .subtitlesOff:
            let player = try #require(rig.engine.player)
            let file = try Self.makeTestSubtitle()
            defer { try? FileManager.default.removeItem(at: file) }
            try #require(player.addPlaybackSlave(file, type: .subtitle, enforce: true) == 0)
            try #require(await rig.waitUntil(5) { rig.engine.currentSubtitleSelection.trackID != nil })
            try #require(rig.engine.run.rememberedChoice == nil)
            let id = try #require(rig.engine.currentSubtitleSelection.trackID)
            if choice == .subtitle { player.deselectAllTextTracks() }
            subtitle = choice == .subtitle ? .track(id) : .off
            rig.engine.setSubtitleTrack(subtitle?.trackID)
        }

        // Der gemerkte Wunsch muss vor dem ersten VLC-Rücklauf existieren.
        let saved = try #require(rig.engine.run.rememberedChoice)
        if let audio { #expect(saved.audio == audio) }
        if let subtitle { #expect(saved.subtitle == subtitle) }
        rig.engine.play()
        let pending = try #require(rig.engine.pendingStallRestore)
        if let audio {
            #expect(pending.audio == audio)
            #expect(await rig.waitUntil(10) {
                rig.engine.heldReopenOpenedCount == 1 && rig.engine.currentAudioSelection == audio
            })
        }
        if let subtitle { #expect(pending.subtitle == subtitle) }
    }

    private static func makeTestSubtitle() throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).srt")
        try "1\n00:00:00,000 --> 00:00:10,000\nTest\n".write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    @MainActor
    private func disableActiveSubtitleBeforePlaying(_ rig: EngineRig) async throws {
        // VLC darf die echte Spur laden. Das Gate erhält seine Wiedergabemeldung erst nach der Wahl.
        rig.engine.eventTask?.cancel()
        rig.engine.stopRunTasks()
        let player = try #require(rig.engine.player)
        let relay = try #require(rig.engine.eventRelay)
        let stamp = try #require(rig.engine.gate.activeStamp)
        let subtitle = try Self.makeTestSubtitle()
        defer { try? FileManager.default.removeItem(at: subtitle) }
        try #require(await rig.waitUntil(10) { player.state == .playing })
        try #require(player.addPlaybackSlave(subtitle, type: .subtitle, enforce: true) == 0)
        try #require(await rig.waitUntil(5) { rig.engine.currentSubtitleSelection.trackID != nil })
        try #require(rig.engine.gate.phase == .opening)
        try #require(rig.engine.pendingStallRestore != nil)
        // Die frühere Wahl war eine Spur. „Aus“ muss diesen Wunsch ausdrücklich ersetzen.
        rig.engine.pendingStallRestore?.subtitle = rig.engine.currentSubtitleSelection
        rig.engine.setSubtitleTrack(nil)
        rig.engine.handleRelayEvent(.init(event: .opening, stamp: stamp), from: relay)
        rig.engine.handleRelayEvent(.init(event: .playing, stamp: stamp), from: relay)
        #expect(await rig.waitUntil(5) { rig.engine.currentSubtitleSelection == .off })
    }

    /// Pause → Play im Wartefenster: Der Ersatzplayer spielt hörbar (Stumm wird vorgemerkt und durch Play wieder aufgehoben).
    @MainActor
    @Test func aPauseThenPlayInTheReopenWaitStartsAudibly() async throws {
        let path = "/b930/h7c-pauseplay.ts"
        let (server, url) = try await Self.liveServer(path: path)
        defer { server.stop() }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(MediaItem(id: "b930-h7c-pp", title: "Live", url: url, streamType: .ts, kind: .live))
        rig.engine.play()
        rig.engine.pause()
        try? await Task.sleep(for: .seconds(3))
        rig.engine.stopDelayForTesting = 1
        rig.engine.play()
        #expect(rig.engine.heldReopenWaitingFor != nil, "Das Neuöffnen trat nicht ins Wartefenster ein")
        rig.engine.pause()
        rig.engine.play()
        #expect(await rig.waitUntil(10) { rig.engine.heldReopenOpenedCount == 1 }, "Der Ersatzplayer wurde nie geöffnet")
        #expect(await rig.waitUntil(15) { rig.engine.state == .playing }, "Kein .playing nach Pause und Play im Warten: \(rig.log.states)")
        #expect(rig.engine.player?.audio?.isMuted == false, "Der Ersatzplayer blieb stumm")
        #expect(!rig.engine.pauseWished)
    }

    /// Messfenster nach einer gereiften Pause (H7d): beide Stichproben beziehen sich auf die bestätigte Fortsetzung
    /// (`origin`), begrenzen die Scheduler-Abweichung und verlangen mindestens 15 Bilder pro Sekunde bei höchstens 6 Verlusten.
    struct MatureResumeWindow: Sendable, Equatable {
        static let maxResumeDelay: TimeInterval = 1.0
        static let maxSchedulerDrift: TimeInterval = 0.25
        static let minWindowDuration: TimeInterval = 0.9
        static let maxWindowDuration: TimeInterval = 1.25
        static let minShownPerSecond: Double = 15.0
        static let maxLost: Int = 6

        let resumeDelay: TimeInterval
        let firstSampleOffset: TimeInterval
        let secondSampleOffset: TimeInterval
        let shown: Int
        let lost: Int

        var duration: TimeInterval { secondSampleOffset - firstSampleOffset }
        var shownPerSecond: Double { duration > 0 ? Double(shown) / duration : 0 }

        func failureReasons() -> [String] {
            var reasons: [String] = []
            if resumeDelay < 0 || resumeDelay > Self.maxResumeDelay {
                reasons.append("Vorlauf bis .playing \(resumeDelay) s außerhalb 0–\(Self.maxResumeDelay) s")
            }
            if firstSampleOffset < 1.0 || firstSampleOffset > 1.0 + Self.maxSchedulerDrift {
                reasons.append("erste Probe bei +\(firstSampleOffset) s außerhalb 1,0–\(1.0 + Self.maxSchedulerDrift) s")
            }
            if secondSampleOffset < 2.0 || secondSampleOffset > 2.0 + Self.maxSchedulerDrift {
                reasons.append("zweite Probe bei +\(secondSampleOffset) s außerhalb 2,0–\(2.0 + Self.maxSchedulerDrift) s")
            }
            if duration < Self.minWindowDuration || duration > Self.maxWindowDuration {
                reasons.append("Fensterdauer \(duration) s außerhalb \(Self.minWindowDuration)–\(Self.maxWindowDuration) s")
            }
            if shown < Int(Self.minShownPerSecond) || shownPerSecond < Self.minShownPerSecond {
                reasons.append("gezeigte Bilder \(shown) in \(duration) s (\(shownPerSecond) fps < \(Self.minShownPerSecond))")
            }
            if lost > Self.maxLost {
                reasons.append("verlorene Bilder \(lost) > \(Self.maxLost)")
            }
            return reasons
        }
    }

    @Test func h7dWindowRejectsLateResumeOrOversizedWindow() {
        let healthy = MatureResumeWindow(
            resumeDelay: 0.08, firstSampleOffset: 1.02, secondSampleOffset: 2.03, shown: 25, lost: 0
        )
        #expect(healthy.failureReasons().isEmpty)

        let latePlaying = MatureResumeWindow(
            resumeDelay: 1.05, firstSampleOffset: 1.02, secondSampleOffset: 2.03, shown: 25, lost: 0
        )
        #expect(!latePlaying.failureReasons().isEmpty)

        let lateFirstSample = MatureResumeWindow(
            resumeDelay: 0.08, firstSampleOffset: 1.4, secondSampleOffset: 2.1, shown: 20, lost: 0
        )
        #expect(!lateFirstSample.failureReasons().isEmpty)

        // 20 Bilder in 2 s sind nur 10 fps und dürfen trotz >= 15 Gesamtbildern nicht bestehen.
        let oversizedWindow = MatureResumeWindow(
            resumeDelay: 0.08, firstSampleOffset: 1.02, secondSampleOffset: 3.02, shown: 20, lost: 0
        )
        #expect(!oversizedWindow.failureReasons().isEmpty)

        // Selbst innerhalb der Driftgrenze reichen 16 Bilder in 1,2 s (13,3 fps) nicht für 15 fps.
        let lowRateWithinDrift = MatureResumeWindow(
            resumeDelay: 0.08, firstSampleOffset: 1.0, secondSampleOffset: 2.2, shown: 16, lost: 0
        )
        #expect(!lowRateWithinDrift.failureReasons().isEmpty)

        let tooManyLost = MatureResumeWindow(
            resumeDelay: 0.08, firstSampleOffset: 1.02, secondSampleOffset: 2.03, shown: 25, lost: 7
        )
        #expect(!tooManyLost.failureReasons().isEmpty)
    }
}
