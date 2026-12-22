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

/// **H7 (B-930 D2-4b): das stehende Bild nach frühem Halt, mit dem echten VLC.** Wird VLC vor der Reife des Laufs angehalten, läuft
/// seine Uhr im Halt weiter (M12a: 36/36); nach dem Fortsetzen verwirft es fast jedes Bild als zu spät. Die Tests messen nach dem
/// Fortsetzen das Fenster 1–2 s (N1-Konstanten: defekt ≥ 12 verloren und ≥ 1,5 × gezeigte, gesund höchstens 6 verloren), die Stelle
/// nach 2 s (kleiner als die Haltedauer), das Gegenmittel (genau eines, nie zwei `.playing` hintereinander) und das Ende **relativ zu
/// einem gesunden Vergleichslauf derselben Datei** (nicht früher als dieser minus 0,3 s; ein lokales MP4 endet auch gesund früher).
/// Bei H7b (HTTP-TS) zählen beide Enden **ab dem ersten `.playing`** (B-951): Ab `play()` gezählt trägt der Vergleichslauf die Anlaufzeit
/// des HTTP-Stroms mit, der fortgesetzte kaum. Belegt ist nur der Ausreißer des Vergleichslaufs (CI 2026-12-05: gesund 15,44 s statt
/// üblich 14,80–14,91 s); dass er im Anlauf lag, ist eine Hypothese — die Zeile `H7-Anlauf … Inhalt …` zeigt es beim nächsten Mal.
///
/// Mutant 6 („Gegenmittel entfernt“) macht H7a und H7b rot: Die Tests sehen den Defekt wirklich.
@Suite(.serialized) struct VLCHeldResumeHostedTests {
    /// Halt wie bei Abdeckung oder Hintergrund beim Start: der Wunsch steht vor dem ersten Roh-`Playing` (Klasse W2).
    static let hold: TimeInterval = 10

    struct Outcome {
        var windowShown = 0
        var windowLost = 0
        var positionAfterTwoSeconds: TimeInterval?
        var endElapsed: TimeInterval?
        var states: [PlaybackState] = []
        var resyncCount = 0
        var reopenCount = 0
        var skippedCount = 0
        var clockAdvancedCount = 0
        var maxActiveConnections = 0
        /// Offene Erlaubnisse nach dem Fortsetzen: Der Sprung der Engine geht über das Gate (K5), die Erlaubnis ist verbraucht.
        var openGrants = 0
        /// Erfasste Zeit- und Bildgrenzen der gereiften Pause (H7d).
        var matureWindow: MatureResumeWindow?

        /// Zwei `.playing` unmittelbar hintereinander wären eine doppelte Meldung (M10d).
        var hasConsecutivePlaying: Bool {
            zip(states, states.dropFirst()).contains { $0 == .playing && $1 == .playing }
        }
    }

    static func hasConsecutivePlaying(_ states: [PlaybackState]) -> Bool {
        zip(states, states.dropFirst()).contains { $0 == .playing && $1 == .playing }
    }

    @MainActor
    private static func statistics(_ rig: EngineRig) -> (shown: Int, lost: Int) {
        guard let stats = rig.engine.activeVLCMedia?.statistics else { return (0, 0) }
        return (Int(truncatingIfNeeded: stats.displayedPictures), Int(truncatingIfNeeded: stats.lostPictures))
    }

    @MainActor
    private static func sleep(until uptime: TimeInterval, tracking server: HeaderRecordingServer? = nil, max active: inout Int) async {
        while ProcessInfo.processInfo.systemUptime < uptime {
            if let server { active = Swift.max(active, server.activeConnectionCount) }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Fortsetzen nach dem Halt und Messen: Fenster 1–2 s, Stelle nach 2 s, Ende. `server` zählt gleichzeitige Verbindungen mit.
    @MainActor
    private static func resumeAndMeasure(
        _ rig: EngineRig, maturePause: Bool = false, server: HeaderRecordingServer? = nil, endFromFirstPlaying: Bool = false
    ) async -> Outcome {
        var outcome = Outcome()
        let playedAt = ProcessInfo.processInfo.systemUptime
        rig.engine.play()
        var origin = playedAt
        if maturePause {
            // H7d: Die Pause endet mit der gemeldeten Wiedergabe. Bleibt diese im
            // bisherigen Vorlauf aus, ist das selbst ein Fehler.
            while ProcessInfo.processInfo.systemUptime < playedAt + 1, rig.log.firstPlaying(since: playedAt) == nil {
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard let resumed = rig.log.firstPlaying(since: playedAt) else {
                Issue.record("Nach der Pause wurde kein Spielen gemeldet: \(rig.log.states)")
                return outcome
            }
            let resumeDelay = resumed - playedAt
            guard resumeDelay <= MatureResumeWindow.maxResumeDelay else {
                Issue.record("Nach der Pause kam .playing erst nach \(resumeDelay) s (Grenze \(MatureResumeWindow.maxResumeDelay) s)")
                return outcome
            }
            origin = resumed
        }
        await sleep(until: origin + 1.0, tracking: server, max: &outcome.maxActiveConnections)
        let firstSampleAt = ProcessInfo.processInfo.systemUptime
        let atOneSecond = statistics(rig)
        await sleep(until: origin + 2.0, tracking: server, max: &outcome.maxActiveConnections)
        let secondSampleAt = ProcessInfo.processInfo.systemUptime
        let atTwoSeconds = statistics(rig)
        // Ein Neuöffnen geschieht beim `play()`: Beide Proben lesen dasselbe, dann schon neue Medienobjekt.
        outcome.windowShown = atTwoSeconds.shown - atOneSecond.shown
        outcome.windowLost = atTwoSeconds.lost - atOneSecond.lost
        if maturePause {
            outcome.matureWindow = MatureResumeWindow(
                resumeDelay: origin - playedAt,
                firstSampleOffset: firstSampleAt - origin,
                secondSampleOffset: secondSampleAt - origin,
                shown: outcome.windowShown,
                lost: outcome.windowLost
            )
        }
        outcome.positionAfterTwoSeconds = rig.engine.playbackTime?.position
        if !maturePause {
            outcome.endElapsed = await contentEnd(of: rig, from: endFromFirstPlaying ? .firstPlaying(after: playedAt) : .at(playedAt))
        }
        outcome.states = rig.log.states
        outcome.resyncCount = rig.engine.heldResyncCount
        outcome.reopenCount = rig.engine.heldReopenCount
        outcome.skippedCount = rig.engine.heldSkippedCount
        outcome.clockAdvancedCount = rig.engine.heldClockAdvancedCount
        outcome.openGrants = rig.engine.gate.openRemedyGrants
        return outcome
    }

    /// Ab wann ein Ende gezählt wird (B-951).
    enum EndStart {
        /// Ab diesem Zeitpunkt (bisheriges Maß).
        case at(TimeInterval)
        /// Ab dem ersten `.playing` ab diesem Zeitpunkt: ohne die schwankende Anlaufzeit eines Netzstroms (H7b).
        case firstPlaying(after: TimeInterval)
    }

    /// Das Ende des Inhalts: der erste VLC-Stopp des Laufs (`firstStopUptime`), gemessen seit `since`. Ein TS-Strom ohne Länge meldet erst nach
    /// zwei Neuansätzen `.ended` (rund 45 s); der Stopp am Inhaltsende ist für beide Medien derselbe Zeitpunkt.
    @MainActor
    private static func contentEnd(of rig: EngineRig, since: TimeInterval) async -> TimeInterval? {
        await contentEnd(of: rig, from: .at(since))
    }

    /// Wie oben, mit wählbarem Zählbeginn. Fehlt `.playing` oder der Stopp, gibt es keinen Messwert (Fehlschlag beim Aufrufer, nie still).
    @MainActor
    private static func contentEnd(of rig: EngineRig, from start: EndStart) async -> TimeInterval? {
        let origin: TimeInterval
        switch start {
        case .at(let uptime), .firstPlaying(after: let uptime): origin = uptime
        }
        let deadline = origin + 40
        while ProcessInfo.processInfo.systemUptime < deadline, rig.engine.firstStopUptime == nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard let stop = rig.engine.firstStopUptime else { return nil }
        switch start {
        case .at(let uptime):
            return stop - uptime
        case .firstPlaying(after: let uptime):
            guard let began = rig.log.firstPlaying(since: uptime) else { return nil }
            print("H7-Anlauf \(began - uptime) s, Inhalt \(stop - began) s")
            return stop - began
        }
    }

    /// Der gesunde Vergleichslauf derselben Datei: Laden, spielen, bis zum Ende — Zeit von `play()` (bzw. vom ersten `.playing`) bis zum Inhaltsende.
    @MainActor
    private static func healthyEnd(of item: MediaItem, fromFirstPlaying: Bool = false) async -> TimeInterval? {
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(item)
        let playedAt = ProcessInfo.processInfo.systemUptime
        rig.engine.play()
        return await contentEnd(of: rig, from: fromFirstPlaying ? .firstPlaying(after: playedAt) : .at(playedAt))
    }

    /// Wunsch vor dem ersten `Playing`, 10 s halten, fortsetzen (Klasse W2, M12a (1)).
    @MainActor
    private static func earlyHold(
        item: MediaItem, server: HeaderRecordingServer? = nil, endFromFirstPlaying: Bool = false
    ) async -> Outcome {
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(item)
        rig.engine.play()
        rig.engine.pause()
        var peak = 0
        await sleep(until: ProcessInfo.processInfo.systemUptime + hold, tracking: server, max: &peak)
        var outcome = await resumeAndMeasure(rig, server: server, endFromFirstPlaying: endFromFirstPlaying)
        outcome.maxActiveConnections = Swift.max(outcome.maxActiveConnections, peak)
        return outcome
    }

    /// Das Abnahmekriterium 4 (Plan 10): Fenster, Stelle, genau ein Gegenmittel, keine doppelte Meldung, Ende gegen den Vergleichslauf.
    private static func expectHealthy(
        _ outcome: Outcome, healthyEnd: TimeInterval?, remedies: Int = 1, hold: TimeInterval = hold, checksPosition: Bool = true
    ) throws {
        print("H7-Messwert Fenster \(outcome.windowShown)/\(outcome.windowLost) Stelle \(outcome.positionAfterTwoSeconds ?? -1) "
            + "Ende \(outcome.endElapsed ?? -1) gesund \(healthyEnd ?? -1) Gegenmittel \(outcome.resyncCount)+\(outcome.reopenCount)")
        #expect(outcome.windowShown >= 15, "gezeigte Bilder im Fenster 1–2 s: \(outcome.windowShown)")
        #expect(outcome.windowLost <= 6, "verlorene Bilder im Fenster 1–2 s: \(outcome.windowLost)")
        // Fehlende Messwerte sind Fehlschläge, nie ein stilles Überspringen.
        let position = try #require(outcome.positionAfterTwoSeconds, "Keine Stelle nach 2 s gemessen")
        if checksPosition { #expect(position < hold, "Die Stelle nach 2 s (\(position) s) darf nicht der Haltedauer folgen") }
        #expect(outcome.resyncCount + outcome.reopenCount == remedies, "Gegenmittel: \(outcome.resyncCount) + \(outcome.reopenCount)")
        #expect(!outcome.hasConsecutivePlaying, "zwei .playing hintereinander: \(outcome.states)")
        #expect(outcome.openGrants == 0, "Der Sprung ging am Gate vorbei: \(outcome.openGrants) Erlaubnis offen")
        let healthy = try #require(healthyEnd, "Der gesunde Vergleichslauf lieferte kein Ende")
        let end = try #require(outcome.endElapsed, "Kein Ende nach dem Fortsetzen: \(outcome.states)")
        #expect(end >= healthy - 0.3, "Ende \(end) s früher als der gesunde Vergleichslauf \(healthy) s")
    }

    // MARK: - H7a, H7b

    /// H7a: MP4, Klasse W2.
    @MainActor
    @Test func h7aMP4AfterAnEarlyHoldShowsRunningPictures() async throws {
        let file = try await ArchiveTestMovie.make(name: "h7a", seconds: 14)
        defer { try? FileManager.default.removeItem(at: file) }
        let item = MediaItem(id: "b930-h7a", title: "Film", url: file, streamType: .unknown, kind: .onDemand)
        let healthy = await Self.healthyEnd(of: item)
        let outcome = await Self.earlyHold(item: item)
        try Self.expectHealthy(outcome, healthyEnd: healthy)
    }

    /// H7b: HTTP-TS, Klasse W2 — das Archivformat.
    @MainActor
    @Test func h7bHTTPTSAfterAnEarlyHoldShowsRunningPictures() async throws {
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let path = "/b930/h7b.ts"
        server.serve(file: HeaderRecordingServer.ServedFile(body: ArchiveTestStream.data), at: path)
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)\(path)"))
        let item = MediaItem(id: "b930-h7b", title: "Film", url: url, streamType: .ts, kind: .onDemand)
        // B-951: beide Enden ab dem ersten `.playing` (gestempelt bei der Veröffentlichung). Belegt ist ein Ausreißer des Vergleichslaufs
        // (CI: gesund 15,44 s statt üblich 14,80–14,91 s ab `play()`); Hypothese: Er lag in der Anlaufzeit des HTTP-Stroms.
        let healthy = await Self.healthyEnd(of: item, fromFirstPlaying: true)
        let outcome = await Self.earlyHold(item: item, server: server, endFromFirstPlaying: true)
        try Self.expectHealthy(outcome, healthyEnd: healthy)
    }

    // MARK: - H7c

    /// Ein Live-Server, der die Verbindung offen hält und ihr Schließen beobachtet (`watchesClose`).
    @MainActor
    static func liveServer(path: String) async throws -> (server: HeaderRecordingServer, url: URL) {
        let server = try await HeaderRecordingServer.start()
        var served = HeaderRecordingServer.ServedFile(body: ArchiveTestStream.data)
        served.announcedLength = served.body.count * 100 // endlos: die Verbindung bleibt offen
        served.holdsOpen = true
        served.watchesClose = true
        server.serve(file: served, at: path)
        return (server, try #require(URL(string: "http://127.0.0.1:\(server.port)\(path)")))
    }

    /// H7c: Echtes Live nach frühem Halt lädt neu (U5 a), **erst wenn die alte Verbindung am Server zu ist**. Der Abbau
    /// ist absichtlich um 1 s verzögert: Wer nicht auf ihn wartet, nimmt die neue Verbindung an, während die alte noch steht.
    @MainActor
    @Test func h7cLiveReopensOnlyAfterTheOldConnectionIsClosed() async throws {
        let path = "/b930/h7c.ts"
        let (server, url) = try await Self.liveServer(path: path)
        defer { server.stop() }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(MediaItem(id: "b930-h7c", title: "Live", url: url, streamType: .ts, kind: .live))
        rig.engine.play()
        rig.engine.pause()
        try? await Task.sleep(for: .seconds(Self.hold))
        let budgetBefore = rig.engine.gate.budget.used
        let generation = rig.engine.loadGeneration
        let audioApplied = rig.engine.didApplyPreferredAudio
        rig.engine.stopDelayForTesting = 1
        let playedAt = ProcessInfo.processInfo.systemUptime
        rig.engine.play()
        let reopened = await rig.waitUntil(8) { server.connectionEvents.contains { $0.isOpen && $0.uptime > playedAt } }
        #expect(reopened, "Das Neuöffnen fragte den Server nicht neu")
        // Fenster 1–2 s nach der ersten angenommenen neuen Verbindung.
        let openedAt = try #require(server.connectionEvents.first { $0.isOpen && $0.uptime > playedAt }?.uptime)
        while ProcessInfo.processInfo.systemUptime < openedAt + 1.0 { try? await Task.sleep(for: .milliseconds(20)) }
        let atOne = Self.statistics(rig)
        while ProcessInfo.processInfo.systemUptime < openedAt + 2.0 { try? await Task.sleep(for: .milliseconds(20)) }
        let atTwo = Self.statistics(rig)
        let events = server.connectionEvents.filter { $0.path == path }
        let oldCloses = events.filter { !$0.isOpen && $0.uptime <= openedAt }
        let olds = events.filter { $0.isOpen && $0.uptime <= playedAt }
        // Streng: Jede alte Verbindung ist geschlossen, und das vor der Annahme der neuen.
        #expect(!olds.isEmpty && oldCloses.count >= olds.count, "alte Verbindungen \(olds.count), davor geschlossen \(oldCloses.count)")
        let lastClose = try #require(oldCloses.map(\.uptime).max(), "Die alte Verbindung wurde nie geschlossen")
        #expect(lastClose <= openedAt, "Die neue Verbindung wurde angenommen, bevor die alte zu war")
        #expect(openedAt >= playedAt + 0.9, "Das Neuöffnen wartete nicht auf den verzögerten Abbau")
        print("H7c-Messwert Fenster \(atTwo.shown - atOne.shown)/\(atTwo.lost - atOne.lost) alt zu +\(lastClose - playedAt) neu auf +\(openedAt - playedAt)")
        #expect(rig.engine.heldReopenCount == 1 && rig.engine.heldResyncCount == 0)
        #expect(rig.engine.heldReopenOpenedCount == 1, "Das Neuöffnen öffnete nicht genau einmal")
        #expect(rig.engine.gate.budget.used == budgetBefore, "Das Neuöffnen verbrauchte Budget")
        #expect(rig.engine.loadGeneration == generation, "kein neuer Ladevorgang, nur ein Neuansatz")
        #expect(rig.engine.run.followUp == nil, "Das Neuöffnen legte eine Folge-Epoche an")
        #expect(rig.engine.didApplyPreferredAudio == audioApplied, "Das Neuöffnen sperrte die Sprachvorgabe")
        #expect(atTwo.shown - atOne.shown >= 15, "gezeigte Bilder im Fenster 1–2 s: \(atTwo.shown - atOne.shown)")
        #expect(atTwo.lost - atOne.lost <= 6, "verlorene Bilder im Fenster 1–2 s: \(atTwo.lost - atOne.lost)")
        #expect(!Self.hasConsecutivePlaying(rig.log.states), "zwei .playing hintereinander: \(rig.log.states)")
        #expect(rig.engine.gate.openRemedyGrants == 0)
    }

}

// MARK: - Warten auf den Abbau

extension VLCHeldResumeHostedTests {
    /// Während des Wartens auf den Abbau gilt ein Pausenwunsch: Der neue Lauf öffnet stumm und angehalten und meldet nie `.playing`.
    @MainActor
    @Test func aPauseWhileTheReopenWaitsKeepsTheNewRunHeld() async throws {
        let path = "/b930/h7c-pause.ts"
        let (server, url) = try await Self.liveServer(path: path)
        defer { server.stop() }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(MediaItem(id: "b930-h7c-pause", title: "Live", url: url, streamType: .ts, kind: .live))
        rig.engine.play()
        rig.engine.pause()
        try? await Task.sleep(for: .seconds(3))
        rig.engine.stopDelayForTesting = 1
        let statesBefore = rig.log.states.count
        rig.engine.play()
        #expect(rig.engine.heldReopenWaitingFor != nil, "Das Neuöffnen trat nicht ins Wartefenster ein")
        try? await Task.sleep(for: .milliseconds(300))
        rig.engine.pause()
        try? await Task.sleep(for: .seconds(4))
        #expect(rig.engine.heldReopenOpenedCount == 1, "Der Ersatzplayer wurde nie geöffnet")
        #expect(rig.engine.pauseWished, "Der Pausenwunsch ging verloren")
        #expect(!rig.log.states.dropFirst(statesBefore).contains(.playing), "Der neue Lauf spielte trotz Pause: \(rig.log.states)")
        #expect(rig.engine.player?.audio?.isMuted == true)
    }

    /// Ein `load` während des Wartens ersetzt den Lauf: Die späte Bestätigung des alten Abbaus öffnet den verworfenen Lauf nicht mehr.
    @MainActor
    @Test func aLateCloseConfirmationDoesNotOpenAReplacedRun() async throws {
        let path = "/b930/h7c-load.ts"
        let (server, url) = try await Self.liveServer(path: path)
        defer { server.stop() }
        let otherPath = "/b930/h7c-other.ts"
        server.serve(file: HeaderRecordingServer.ServedFile(body: ArchiveTestStream.data), at: otherPath)
        let other = try #require(URL(string: "http://127.0.0.1:\(server.port)\(otherPath)"))
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(MediaItem(id: "b930-h7c-load", title: "Live", url: url, streamType: .ts, kind: .live))
        rig.engine.play()
        rig.engine.pause()
        try? await Task.sleep(for: .seconds(3))
        rig.engine.stopDelayForTesting = 1
        rig.engine.play()
        try? await Task.sleep(for: .milliseconds(300))
        let opensBefore = server.connectionEvents.filter { $0.path == path && $0.isOpen }.count
        rig.engine.stopDelayForTesting = 0
        rig.engine.load(MediaItem(id: "b930-h7c-other", title: "Anderes", url: other, streamType: .ts, kind: .onDemand))
        try? await Task.sleep(for: .seconds(4))
        #expect(rig.engine.heldReopenWaitingFor == nil)
        #expect(rig.engine.heldReopenOpenedCount == 0, "Die späte Bestätigung öffnete den verworfenen Lauf")
        #expect(server.connectionEvents.filter { $0.path == path && $0.isOpen }.count == opensBefore, "Der verworfene Lauf öffnete doch")
        #expect(server.connectionEvents.contains { $0.path == otherPath && $0.isOpen }, "Der neue Titel wurde nicht geöffnet")
    }

    // MARK: - H7d

    /// H7d: Eine gereifte Pause bekommt kein Gegenmittel, und das Bild läuft nach dem Fortsetzen (M12a (3)–(5): sauber).
    @MainActor
    @Test func h7dAMaturePauseGetsNoRemedyAndKeepsRunning() async throws {
        let file = try await ArchiveTestMovie.make(name: "h7d", seconds: 30)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(MediaItem(id: "b930-h7d", title: "Film", url: file, streamType: .unknown, kind: .onDemand))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.gate.isMatured }, "Der Lauf reifte nie: \(rig.log.states)")
        rig.engine.pause()
        #expect(await rig.waitUntil(10) { rig.engine.state == .paused })
        try? await Task.sleep(for: .seconds(Self.hold))
        let outcome = await Self.resumeAndMeasure(rig, maturePause: true)
        let window = try #require(outcome.matureWindow, "H7d lieferte kein gültiges Messfenster")
        print(
            "H7d-Messwert Fenster \(window.shown)/\(window.lost) Dauer \(window.duration) s "
                + "(Vorlauf \(window.resumeDelay) s, Proben \(window.firstSampleOffset)–\(window.secondSampleOffset) s)"
        )
        #expect(outcome.resyncCount == 0 && outcome.reopenCount == 0, "Gegenmittel nach der Reife: \(outcome.resyncCount)")
        #expect(window.failureReasons().isEmpty, "H7d-Messfenster verletzt: \(window.failureReasons().joined(separator: "; "))")
        #expect(!outcome.hasConsecutivePlaying, "zwei .playing hintereinander: \(outcome.states)")
    }

    // MARK: - H7e

    /// H7e: Ein Sprung im Halt landet am Ziel (Rang 1 der Stellenregel, W9); das Ende folgt dem gesunden Vergleichslauf derselben Datei.
    @MainActor
    @Test func h7eASeekDuringTheHoldLandsAtTheTarget() async throws {
        let file = try await ArchiveTestMovie.make(name: "h7e", seconds: 20)
        defer { try? FileManager.default.removeItem(at: file) }
        let item = MediaItem(id: "b930-h7e", title: "Film", url: file, streamType: .unknown, kind: .onDemand)
        let target: TimeInterval = 8

        // Vergleichslauf: gesund, ohne Halt — dieselbe Datei, derselbe Sprung gleich nach dem Start.
        var healthyEnd: TimeInterval?
        do {
            let rig = EngineRig()
            defer { rig.stop() }
            rig.engine.load(item)
            rig.engine.play()
            #expect(await rig.waitUntil(20) { rig.engine.state == .playing })
            rig.engine.seek(to: target)
            healthyEnd = await Self.contentEnd(of: rig, since: ProcessInfo.processInfo.systemUptime)
        }

        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(item)
        rig.engine.play()
        rig.engine.pause()
        var peak = 0
        await Self.sleep(until: ProcessInfo.processInfo.systemUptime + Self.hold / 2, max: &peak)
        rig.engine.seek(to: target)
        await Self.sleep(until: ProcessInfo.processInfo.systemUptime + Self.hold / 2, max: &peak)
        let outcome = await Self.resumeAndMeasure(rig)
        try Self.expectHealthy(outcome, healthyEnd: healthyEnd, checksPosition: false)
        let position = try #require(outcome.positionAfterTwoSeconds, "Keine Zielposition gemessen")
        #expect(
            position >= target - 0.5 && position <= target + 4,
            "Der Sprung im Halt landete nicht am Ziel \(target): Stelle nach 2 s \(position)"
        )
    }
}

// MARK: - Engine-Wege (K6, K7)

extension VLCHeldResumeHostedTests {

    /// H7f: Ein Sprung im Halt **im Archiv** (`seekByArchivePromise`, K6c) hat Vorrang: Das Gegenmittel springt an die zugesagte Stelle,
    /// nicht an den Laufanfang.
    @MainActor
    @Test func h7fAnArchiveSeekDuringTheHoldWinsOverTheFrozenLocation() async throws {
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let path = "/b930/h7f.ts"
        server.serve(file: HeaderRecordingServer.ServedFile(body: ArchiveTestStream.data), at: path)
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)\(path)"))
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(MediaItem(id: "b930-h7f", title: "Archiv", url: url, streamType: .ts, kind: .live, archiveSegmentDuration: 60))
        rig.engine.play()
        rig.engine.pause()
        try? await Task.sleep(for: .seconds(3))
        rig.engine.seek(to: 30) // die Hälfte der zugesagten 60 s
        #expect(rig.engine.heldSeekTarget?.location == .fraction(0.5), "Das Sprungziel dieses Halts fehlt: \(String(describing: rig.engine.heldSeekTarget))")
        try? await Task.sleep(for: .seconds(2))
        rig.engine.play()
        try? await Task.sleep(for: .seconds(2))
        #expect(rig.engine.heldResyncCount == 1, "Gegenmittel: \(rig.engine.heldResyncCount)")
        let position = rig.engine.player?.position ?? 0
        #expect(position >= 0.4, "Der Sprung im Halt wurde zurückgenommen: Position \(position)")
    }

    /// K6a: Die Stelle wird **einmal je Halt** eingefroren; ein zweites Einfrieren überschreibt die saubere Haltestelle nicht.
    @MainActor
    @Test func theFirstCaptureOfAHaltIsKept() async throws {
        let file = try await ArchiveTestMovie.make(name: "h7-capture", seconds: 12)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing })
        rig.engine.execute([.captureHeldLocation])
        let first = try #require(rig.engine.heldSnapshot)
        try? await Task.sleep(for: .seconds(1))
        rig.engine.execute([.captureHeldLocation])
        let second = try #require(rig.engine.heldSnapshot)
        #expect(second.runAge == first.runAge, "Das zweite Einfrieren überschrieb die Haltestelle")
        // Das Fortsetzen verbraucht sie: Danach beginnt ein neuer Halt mit einer neuen Stelle.
        rig.engine.execute([.sendPlay])
        #expect(rig.engine.heldSnapshot == nil)
    }

    /// K7a (Engine-Seite): Ohne Stelle (Restklasse) springt die Engine nicht, protokolliert und gibt die Erlaubnis zurück.
    @MainActor
    @Test func aHeldResumeWithoutALocationSkipsTheJump() async throws {
        let file = try await ArchiveTestMovie.make(name: "h7-ohne-stelle", seconds: 12)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing })
        // Ein Lauf, der schon länger lief, ohne bestätigte Stelle: die Restklasse.
        rig.engine.heldSnapshot = HeldSnapshot(
            snapshot: RestartPoint.Snapshot(), nothingPlayed: false, isFirstRun: true, runAge: 60, rawClockSeconds: nil,
            haltEpoch: rig.engine.gate.haltEpoch
        )
        let seekStand = rig.engine.gate.seek.stand
        rig.engine.resyncHeldPosition()
        #expect(rig.engine.heldSkippedCount == 1 && rig.engine.heldResyncCount == 0)
        #expect(rig.engine.gate.seek.stand == seekStand, "Es gab einen Sprung ohne Stelle")
        #expect(rig.engine.heldSnapshot == nil)
    }

    /// K6b: Ein Roh-`Playing` im Halt (Wunsch oder Selbstanhalten) nimmt vor dem Gate keine Uhrprobe: Die Uhr läuft im Halt weiter, die Probe
    /// schriebe die vorlaufende Zeit als belegte Stelle.
    @MainActor
    @Test func aRawPlayingDuringTheHoldTakesNoClockSample() async throws {
        let file = try await ArchiveTestMovie.make(name: "h7-k6b", seconds: 12)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing && rig.engine.run.clock.lastCredibleTime != nil })
        rig.engine.stopRunTasks() // kein Takt dazwischen: Nur das Ereignis darf probieren
        let before = rig.engine.run.clock.lastCredibleTime
        try? await Task.sleep(for: .seconds(1)) // VLC läuft weiter, seine Uhr rückt vor
        _ = rig.engine.gate.requestPause() // der Wunsch gilt; VLC steht (noch) auf `playing`
        let relay = try #require(rig.engine.eventRelay)
        let stamp = try #require(rig.engine.gate.activeStamp)
        rig.engine.handleRelayEvent(.init(event: .playing, stamp: stamp), from: relay)
        #expect(rig.engine.run.clock.lastCredibleTime == before, "Das Roh-Playing im Halt hat die Uhr probiert")
    }

    /// Ein Takt, während das Gate hält (Selbstanhalten) und VLC schon wieder läuft, schreibt weder bestätigte Position noch Fortschritt noch Uhr.
    @MainActor
    @Test func aTickWhileTheGateHoldsWritesNoPosition() async throws {
        let file = try await ArchiveTestMovie.make(name: "h7-takt", seconds: 12)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing && rig.engine.run.clock.lastCredibleTime != nil })
        rig.engine.stopRunTasks() // kein Takt dazwischen
        let runID = try #require(rig.engine.gate.current)
        let relay = try #require(rig.engine.eventRelay)
        let stamp = try #require(rig.engine.gate.activeStamp)
        // Das Gate führt ein Selbstanhalten; der echte VLC läuft weiter (er meldet nur noch nichts).
        rig.engine.handleRelayEvent(.init(event: .paused, stamp: stamp), from: relay)
        #expect(rig.engine.gate.holdsPositionWrites)
        let seconds = rig.engine.run.confirmedSeconds
        let fraction = rig.engine.run.confirmedFraction
        let position = rig.engine.run.rawPosition
        let credible = rig.engine.run.clock.lastCredibleTime
        let furthest = rig.engine.gate.budget.furthest
        try? await Task.sleep(for: .seconds(1)) // VLCs Uhr rückt vor
        rig.engine.runTick(for: runID)
        #expect(rig.engine.run.confirmedSeconds == seconds, "bestätigte Sekunden im Halt geschrieben")
        #expect(rig.engine.run.confirmedFraction == fraction, "bestätigter Anteil im Halt geschrieben")
        #expect(rig.engine.run.rawPosition == position, "Position im Halt geschrieben")
        #expect(rig.engine.run.clock.lastCredibleTime == credible, "Uhr im Halt geschrieben")
        #expect(rig.engine.gate.budget.furthest == furthest, "Fortschritt im Halt geschrieben")
    }

    /// Die Stelle eines früheren Halts (Epoche) gilt im nächsten Halt nicht; das Sprungziel ebenso nicht.
    @MainActor
    @Test func aStaleHeldSnapshotIsReplacedByTheNextHalt() async throws {
        let file = try await ArchiveTestMovie.make(name: "h7-alt", seconds: 12)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing })
        let stale = rig.engine.gate.haltEpoch - 1
        rig.engine.heldSnapshot = HeldSnapshot(
            snapshot: RestartPoint.Snapshot(confirmedSeconds: 99), nothingPlayed: false, isFirstRun: true,
            runAge: 1, rawClockSeconds: nil, haltEpoch: stale
        )
        rig.engine.noteSeekDuringHold(to: .seconds(5))
        #expect(rig.engine.heldSeekTarget?.haltEpoch == nil, "Ein Sprung gehört nie zu einem veralteten Halt")
        rig.engine.execute([.captureHeldLocation])
        let fresh = try #require(rig.engine.heldSnapshot)
        #expect(fresh.haltEpoch == rig.engine.gate.haltEpoch, "Das Einfrieren übernahm die veraltete Stelle")
        #expect(fresh.snapshot.confirmedSeconds != 99)
    }
}
