import AVFoundation
import Foundation
import SwiftUI
import UIKit
import Testing
@testable import IPTVPlayer_iOS
import IPTVPlayback
import IPTVModels
import VLCKit

// MARK: - B-930 D2-3b Neuentwurf: Übernahmephase (HR1, HR2, HR4)

extension VLCArchiveStandbyLifecycleHostedTests {
    /// Eine Engine mit A, vorbereitetem B und beendetem A — Ausgangslage jeder Übernahme.
    @MainActor
    func engineReadyToTakeOver(
        fileA: URL, fileB: URL, window: inout UIWindow?
    ) async throws -> (VLCPlaybackEngine, StateLog) {
        let host = UIViewController()
        let newWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        newWindow.rootViewController = host
        newWindow.makeKeyAndVisible()
        window = newWindow
        let canvas = UIView(frame: host.view.bounds)
        host.view.addSubview(canvas)
        let engine = VLCPlaybackEngine()
        engine.attach(drawable: canvas)
        let log = StateLog()
        engine.stateTap = { log.states.append($0) }
        try await startA(engine, file: fileA)
        try await prepareSilentStandby(engine, file: fileB)
        #expect(await waitUntil(30) { engine.state == .ended }, "A endet nicht")
        return (engine, log)
    }

    /// **HR1 (K7):** Das Bild von B setzt spät ein (der Ton läuft schon, der Lauf ist bestätigt), und noch
    /// vor dem Bild kommt ein Neuansatz. Der neue Player ist bei jeder Probe stumm, vor der Anfrage gibt es kein
    /// `.playing`, und die Sitzung wird nach dem Bild des neuen Laufs genau einmal gefragt. Geprüft auch mit Ablehnung
    /// und mit fehlendem Rückruf (gilt als abgelehnt).
    @MainActor
    @Test(arguments: ["erteilt", "abgelehnt", "ohneRueckruf"]) func aRetryDuringAwaitingPictureKeepsThePhase(variant: String) async throws {
        let fileA = try await ArchiveTestMovie.make(name: "hr1-a", seconds: 5)
        let fileB = try await ArchiveTestMovie.make(name: "hr1-b", seconds: 10, videoStartsAt: 2)
        defer {
            try? FileManager.default.removeItem(at: fileA)
            try? FileManager.default.removeItem(at: fileB)
        }
        var window: UIWindow?
        let (engine, log) = try await engineReadyToTakeOver(fileA: fileA, fileB: fileB, window: &window)
        defer { engine.teardown() }
        let script = AudioGateScript([true, variant == "erteilt"])
        let statesBefore = log.states.count
        #expect(engine.takeOverArchiveStandby(generation: 2, mayStartAudio: script.ask, declined: {}) == .taken)
        if variant == "ohneRueckruf" { engine.handoffConsent = nil }
        let ticket = try #require(engine.gate.handoffTicket)
        // Ton läuft, das erste eigene Bild fehlt noch: Der Lauf ist bestätigt, die Phase wartet auf das Bild.
        #expect(await waitUntil(10) { engine.gate.phase == .confirmed }, "B bestätigt sich nicht über den Ton")
        guard engine.gate.handoff == .open(ticket, .awaitingPicture) else {
            Issue.record("Das Bild kam vor dem Neuansatz (Datei zu schnell): \(engine.gate.handoff)")
            return
        }
        weak var oldPlayer = engine.player
        engine.forceRetryForTesting()
        #expect(engine.gate.handoffTicket == ticket, "Ein Neuansatz erbt die Phase")
        #expect(engine.gate.audioHeld)
        let callsBeforeRetryPicture = script.calls

        // Proben bis nach dem Bild des neuen Laufs: stumm und nie „spielt“, solange die Phase offen ist.
        let probes = await probeHeldHandoff(engine, until: {
            variant == "ohneRueckruf" ? engine.gate.pauseWished : script.calls > callsBeforeRetryPicture
        })
        let (audibleWhileHeld, playingWhileOpen) = probes
        #expect(engine.player !== oldPlayer || oldPlayer == nil, "Der Neuansatz öffnet einen neuen Player")
        #expect(audibleWhileHeld == 0, "Der neue Player war bei \(audibleWhileHeld) Proben hörbar")
        #expect(playingWhileOpen == 0, "Vor der Anfrage wurde .playing gemeldet")
        try? await Task.sleep(for: .seconds(1))
        let afterTakeover = Array(log.states.dropFirst(statesBefore))
        if variant == "ohneRueckruf" {
            #expect(script.calls == callsBeforeRetryPicture, "Ohne Rückruf wird niemand gefragt")
        } else {
            #expect(script.calls == callsBeforeRetryPicture + 1, "Die Anfrage kommt genau einmal")
        }
        if variant == "erteilt" {
            #expect(engine.player?.audio?.isMuted == false)
            #expect(afterTakeover.filter { $0 == .playing }.count == 1, "Zustände: \(afterTakeover)")
        } else {
            #expect(engine.player?.audio?.isMuted == true)
            #expect(engine.pauseWished)
            #expect(!afterTakeover.contains(.playing), "Zustände: \(afterTakeover)")
            #expect(engine.wallClockAnchor == nil)
        }
    }

    /// **HR2:** Nach einer Ablehnung bleibt die Ersatzuhr leer, auch über einen `seek` vor dem Roh-`Paused`, bis ein Play
    /// die Sitzung neu fragt und sie zustimmt.
    @MainActor
    @Test func afterADenialTheWallClockStaysEmptyUntilPlay() async throws {
        let fileA = try await ArchiveTestMovie.make(name: "hr2-a", seconds: 5)
        let fileB = try await ArchiveTestMovie.make(name: "hr2-b", seconds: 10)
        defer {
            try? FileManager.default.removeItem(at: fileA)
            try? FileManager.default.removeItem(at: fileB)
        }
        var window: UIWindow?
        let (engine, _) = try await engineReadyToTakeOver(fileA: fileA, fileB: fileB, window: &window)
        defer { engine.teardown() }
        let script = AudioGateScript([true, false, true])
        #expect(engine.takeOverArchiveStandby(generation: 2, mayStartAudio: script.ask, declined: {}) == .taken)
        #expect(await waitUntil(10) { script.calls >= 2 }, "kein erstes Bild von B")
        // Sofort nach der Ablehnung, vor dem Roh-Paused: ein Sprung.
        engine.seek(to: 1)
        var anchored = 0
        for _ in 0..<100 {
            if engine.wallClockAnchor != nil { anchored += 1 }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(anchored == 0, "Die Ersatzuhr war nach der Ablehnung bei \(anchored) Proben verankert")
        engine.play()
        #expect(script.calls == 3)
        #expect(await waitUntil(8) { engine.state == .playing }, "Kein Start nach dem Ja")
        #expect(await waitUntil(3) { engine.wallClockAnchor != nil }, "Die Ersatzuhr läuft nach dem Ja nicht")
    }

    /// **HR4 (E1):** Ein Medium ohne Bild: Die Gate-Marke bleibt aus, ohne dass der Zähler wächst.
    @MainActor
    @Test func aMediumWithoutPictureNeverMarksAPicture() async throws {
        let file = try await ArchiveTestMovie.make(name: "hr4-ton", seconds: 8, withVideo: false)
        defer { try? FileManager.default.removeItem(at: file) }
        let engine = VLCPlaybackEngine()
        defer { engine.teardown() }
        engine.load(item(file))
        engine.play()
        #expect(await waitUntil(15) { engine.state == .playing }, "Reiner Ton startet nicht")
        try? await Task.sleep(for: .seconds(1.5))
        #expect(!engine.hasDisplayedPictureOfCurrentMedia)
        #expect(!engine.mediumShowedPicture)
    }

    /// **HR4 (K5):** B hat nur Ton. Eine leere Videoliste ist ohne Abschlussbeleg der
    /// Spurerkennung kein Befund: VLCKit 4 meldet kein Ende der Spurerkennung, die Erwartung bleibt `unknown`, auch nach
    /// den Spurereignissen. Die Übernahme gelingt, die Engine bricht nie selbst ab (kein `.noPicture`, kein `declined`),
    /// und B bleibt stumm und ohne „spielt“, solange kein eigenes Bild da ist. Das Ende des Falls gehört dem Wächter der
    /// Sitzung (Sitzungstest „Wächter beendet ein Medium ohne Bild genau einmal“).
    @MainActor
    @Test func aStandbyWithoutVideoTrackIsNeverCutOffByTheEngine() async throws {
        let fileA = try await ArchiveTestMovie.make(name: "hr4-a", seconds: 5)
        let fileB = try await ArchiveTestMovie.make(name: "hr4-b", seconds: 8, withVideo: false)
        defer {
            try? FileManager.default.removeItem(at: fileA)
            try? FileManager.default.removeItem(at: fileB)
        }
        var window: UIWindow?
        let (engine, log) = try await engineReadyToTakeOver(fileA: fileA, fileB: fileB, window: &window)
        defer { engine.teardown() }
        var declined = 0
        let statesBefore = log.states.count
        let script = AudioGateScript([true])
        let answer = engine.takeOverArchiveStandby(generation: 2, mayStartAudio: script.ask, declined: { declined += 1 })
        #expect(answer == .taken, "Antwort: \(answer)")
        // Ton fließt, Spurereignisse sind angekommen, eine Videospur gibt es nicht — und es bleibt `unknown`.
        #expect(await waitUntil(10) { engine.gate.phase == .confirmed && !(engine.player?.audioTracks.isEmpty ?? true) },
                "B bestätigt sich nicht über den Ton")
        for _ in 0..<60 {
            #expect(engine.pictureExpectation == .unknown, "ohne Abschlussbeleg gilt `unknown`")
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(declined == 0, "Die Engine bricht ein Medium ohne Bild nicht selbst ab")
        let ticket = try #require(engine.gate.handoffTicket, "Die Phase endete ohne Bild")
        #expect(engine.gate.handoff == .open(ticket, .awaitingPicture))
        #expect(script.calls == 1, "Ohne Bild wird der Ton nicht erneut erfragt")
        #expect(engine.player?.audio?.isMuted == true)
        #expect(!log.states.dropFirst(statesBefore).contains(.playing), "Es gab ein .playing: \(Array(log.states.dropFirst(statesBefore)))")
    }

    /// Liest alle 5 ms, ob der Player bei offener Phase hörbar ist oder „spielt“ gemeldet wurde, bis `until` gilt.
    @MainActor
    private func probeHeldHandoff(_ engine: VLCPlaybackEngine, until condition: () -> Bool) async -> (audible: Int, playing: Int) {
        var audible = 0
        var playing = 0
        let deadline = ContinuousClock.now + .seconds(12)
        while ContinuousClock.now < deadline {
            if engine.gate.handoff != .none {
                if engine.player?.audio?.isMuted == false { audible += 1 }
                if engine.state == .playing { playing += 1 }
            }
            if condition() { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return (audible, playing)
    }
}
