import Foundation
import Testing
import UIKit
import IPTVModels
import IPTVPlayback
import VLCKit
@testable import IPTVPlayer_iOS

/// B-930 D2-3b (G4): **Startlatenz, getrennt gemessen** — rohes `Playing`, erster Beleg (Bild oder Ton), Veröffentlichung
/// von `.playing`. Dieselbe Datei läuft vor (Basis `feat/b930-d2-3b-gate`) und nach dem Umbau; sie nutzt nur die
/// Oberfläche, die in beiden Ständen gilt. Die Zeilen landen in einer Datei außerhalb des Repos.
@Suite(.serialized) struct VLCStartLatencyHostedTests {
    private static let output = FileManager.default.temporaryDirectory.appendingPathComponent("vlc-latency.txt")

    private static func append(_ line: String) {
        let data = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: output) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: output)
        }
    }

    private struct Sample {
        var rawMs: Int?
        var evidenceMs: Int?
        var publishMs: Int?
    }

    @MainActor
    private func measure(_ rig: EngineRig, _ media: MediaItem) async -> Sample {
        let start = ContinuousClock.now
        let statesBefore = rig.log.states.count
        var sample = Sample()
        func ms() -> Int {
            let d = ContinuousClock.now - start
            return Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
        }
        rig.engine.load(media)
        rig.engine.play()
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline, sample.publishMs == nil || sample.evidenceMs == nil {
            // Das rohe `Playing` ist das Ereignis, das die Engine zuletzt protokollierte (nicht `player.state`, das
            // unter 4.x schon beim Öffnen „spielt" meldet).
            if sample.rawMs == nil, rig.engine.lastLoggedRawEvent == .playing { sample.rawMs = ms() }
            let stats = rig.engine.currentStatistics()
            // `load` ersetzt das Medienobjekt synchron: Die Zähler gehören ab hier dem neuen Titel.
            if sample.evidenceMs == nil, stats.displayedPictures > 0 || stats.playedAudioBuffers > 0 { sample.evidenceMs = ms() }
            if sample.publishMs == nil, rig.log.states.dropFirst(statesBefore).contains(.playing) { sample.publishMs = ms() }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return sample
    }

    @MainActor
    @Test(arguments: ["film", "zappen"]) func startLatency(_ label: String) async throws {
        let file = try await ArchiveTestMovie.make(name: "latenz-\(label)", seconds: 8)
        let other = try await ArchiveTestMovie.make(name: "latenz-\(label)-b", seconds: 8)
        defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: other) }
        let kind: MediaKind = label == "film" ? .onDemand : .live
        for run in 1...5 {
            let rig = EngineRig()
            defer { rig.stop() }
            if label == "zappen" {
                // Erster Sender läuft; gemessen wird der Wechsel auf derselben Engine (so zappt die App).
                rig.engine.load(MediaItem(id: "z-a", title: "A", url: file, streamType: .unknown, kind: kind))
                rig.engine.play()
                #expect(await rig.waitUntil(20) { rig.engine.state == .playing })
            }
            let media = MediaItem(id: "latenz-\(label)-\(run)", title: "T", url: label == "zappen" ? other : file, streamType: .unknown, kind: kind)
            let sample = await measure(rig, media)
            let raw = sample.rawMs.map(String.init) ?? "-"
            let evidence = sample.evidenceMs.map(String.init) ?? "-"
            let published = sample.publishMs.map(String.init) ?? "-"
            Self.append("case=\(label) run=\(run) rawPlayingMs=\(raw) firstEvidenceMs=\(evidence) publishedPlayingMs=\(published)")
            #expect(sample.publishMs != nil, "Nie .playing: \(rig.log.states)")
        }
    }
}
