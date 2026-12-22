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

// MARK: - B-891 PR 3c: echter Lebenslauf von B

/// Erzeugt zur Laufzeit eine kleine, gültige MP4-Datei (H.264-Graubild + AAC-Stille) im
/// temporären Verzeichnis — keine Projektressource, kein Netz.
enum ArchiveTestMovie {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private static let fps: Int32 = 25
    private static let audioChunk = 1_024

    /// Schreiber mit einer H.264- und einer AAC-Spur (320 × 240, Mono 44,1 kHz).
    private struct Tracks {
        let writer: AVAssetWriter
        /// `nil` bei einem Medium ohne Videospur (HR4).
        let video: AVAssetWriterInput?
        let adaptor: AVAssetWriterInputPixelBufferAdaptor?
        /// Sekunden, um die das erste Bild später beginnt als der Ton (HR1: spät einsetzendes Bild).
        let videoStartsAt: Double
        let audio: AVAssetWriterInput
        /// B-930 D1 (H4): zweite Tonspur, nur auf Wunsch.
        let extraAudio: AVAssetWriterInput?
        let format: CMAudioFormatDescription
    }

    /// - Parameters:
    ///   - networkOptimized: Metadaten am Dateianfang (B-930 D1, H3): Nur so lässt sich eine nach
    ///     einem Teil abgerissene Datei überhaupt noch abspielen.
    ///   - secondAudioTrack: eine zweite Tonspur (B-930 D1, H4): erste „eng", zweite „deu".
    static func make(
        name: String, seconds: Int, networkOptimized: Bool = false, secondAudioTrack: Bool = false,
        withVideo: Bool = true, videoStartsAt: Double = 0
    ) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("b891-\(name)-\(UUID().uuidString).mp4")
        let tracks = try makeTracks(
            url: url, networkOptimized: networkOptimized, secondAudioTrack: secondAudioTrack, withVideo: withVideo,
            videoStartsAt: videoStartsAt
        )
        let frameCount = withVideo ? Int(fps) * seconds : 0
        let audioChunks = 44_100 * seconds / audioChunk
        var frame = 0
        var chunk = 0
        var extraChunk = 0
        let deadline = ContinuousClock.now + .seconds(40)
        while frame < frameCount || chunk < audioChunks {
            guard ContinuousClock.now < deadline else {
                throw Failure(description: "Frist: Bild \(frame), Ton \(chunk), \(String(describing: tracks.writer.error))")
            }
            let wroteFrame = try appendFrameIfReady(tracks, frame: &frame, of: frameCount)
            let wroteAudio = try appendAudioIfReady(tracks, chunk: &chunk, of: audioChunks)
            var wroteExtra = false
            if let extra = tracks.extraAudio {
                wroteExtra = try appendAudioIfReady(tracks, input: extra, chunk: &extraChunk, of: audioChunks)
            }
            if !wroteFrame, !wroteAudio, !wroteExtra { try await Task.sleep(for: .milliseconds(5)) }
        }
        await tracks.writer.finishWriting()
        guard tracks.writer.status == .completed else {
            throw Failure(description: "finish: \(String(describing: tracks.writer.error))")
        }
        return url
    }

    private static func makeTracks(
        url: URL, networkOptimized: Bool, secondAudioTrack: Bool, withVideo: Bool, videoStartsAt: Double
    ) throws -> Tracks {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = networkOptimized
        var video: AVAssetWriterInput?
        var adaptor: AVAssetWriterInputPixelBufferAdaptor?
        if withVideo {
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240
            ])
            input.expectsMediaDataInRealTime = false
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240
            ])
            video = input
        }
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000
        ])
        audio.expectsMediaDataInRealTime = false
        if let video { writer.add(video) }
        writer.add(audio)
        var extraAudio: AVAssetWriterInput?
        if secondAudioTrack {
            audio.languageCode = "eng"
            let second = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000
            ])
            second.expectsMediaDataInRealTime = false
            second.languageCode = "deu"
            writer.add(second)
            extraAudio = second
        }
        guard writer.startWriting() else { throw Failure(description: "startWriting: \(String(describing: writer.error))") }
        writer.startSession(atSourceTime: .zero)
        return Tracks(
            writer: writer, video: video, adaptor: adaptor, videoStartsAt: videoStartsAt, audio: audio,
            extraAudio: extraAudio, format: try silentAudioFormat()
        )
    }

    /// Fertige Spuren sofort abschließen: Sonst wartet der Schreiber beim Verschachteln auf die
    /// andere Spur, und die letzten Bilder kommen nie an die Reihe.
    private static func appendFrameIfReady(_ tracks: Tracks, frame: inout Int, of count: Int) throws -> Bool {
        guard frame < count, let video = tracks.video, let adaptor = tracks.adaptor, video.isReadyForMoreMediaData,
              let pool = adaptor.pixelBufferPool else { return false }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { throw Failure(description: "kein Pixelpuffer") }
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer), Int32(64 + frame % 128), CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let presentation = CMTimeAdd(CMTime(value: CMTimeValue(frame), timescale: fps), CMTime(seconds: tracks.videoStartsAt, preferredTimescale: 600))
        guard adaptor.append(buffer, withPresentationTime: presentation) else {
            throw Failure(description: "Bild \(frame): \(String(describing: tracks.writer.error))")
        }
        frame += 1
        if frame == count { video.markAsFinished() }
        return true
    }

    private static func appendAudioIfReady(_ tracks: Tracks, chunk: inout Int, of count: Int) throws -> Bool {
        try appendAudioIfReady(tracks, input: tracks.audio, chunk: &chunk, of: count)
    }

    private static func appendAudioIfReady(
        _ tracks: Tracks, input: AVAssetWriterInput, chunk: inout Int, of count: Int
    ) throws -> Bool {
        guard chunk < count, input.isReadyForMoreMediaData else { return false }
        let sample = try silentAudio(format: tracks.format, frames: audioChunk, start: chunk * audioChunk)
        guard input.append(sample) else {
            throw Failure(description: "Ton \(chunk): \(String(describing: tracks.writer.error))")
        }
        chunk += 1
        if chunk == count { input.markAsFinished() }
        return true
    }

    private static func silentAudioFormat() throws -> CMAudioFormatDescription {
        var description = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
            mBitsPerChannel: 16, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0,
            magicCookie: nil, extensions: nil, formatDescriptionOut: &format
        )
        guard let format else { throw Failure(description: "kein Tonformat") }
        return format
    }

    private static func silentAudio(format: CMAudioFormatDescription, frames: Int, start: Int) throws -> CMSampleBuffer {
        let length = frames * 2
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        guard let block else { throw Failure(description: "kein Tonblock") }
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
            presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: 44_100),
            packetDescriptions: nil, sampleBufferOut: &sample
        )
        guard let sample else { throw Failure(description: "kein Tonmuster") }
        return sample
    }
}

/// Antworten der Tonprüfung der Sitzung, der Reihe nach; danach immer die letzte.
@MainActor
final class AudioGateScript {
    private var answers: [Bool]
    private(set) var calls = 0

    init(_ answers: [Bool]) { self.answers = answers }

    func ask() -> Bool {
        calls += 1
        return answers.count > 1 ? answers.removeFirst() : (answers.first ?? false)
    }
}

/// Der echte Lebenslauf von B mit der echten `VLCPlaybackEngine` und zwei lokalen Dateien:
/// Vorbereiten (stumm, pausiert, unsichtbar, kein Bild und kein Tonpuffer),
/// Verwerfen während der Vorbereitung, Übernahme mit abgelehnter Tonprüfung beim ersten Bild,
/// zweite Übergabe mit Freigabe der alten Player und Bibliotheken, und ein Sprung bei bekannter
/// Länge entwertet die Übertragungsfreigabe.
///
/// Die Übertragungsfreigabe selbst wird gesetzt, nicht gemessen: Lokale Dateien laufen ohne
/// `prefetch` (VLC kann darin schnell spulen), die drei Zeichen kommen hier also nie zusammen.
/// Ihren Meldungsteil belegt `VLCArchiveTransferContractHostedTests`, die Regel `ArchiveTransferWatch` die Pakettests.
@Suite(.serialized) struct VLCArchiveStandbyLifecycleHostedTests {
    @MainActor
    func waitUntil(_ seconds: Int, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    /// Zustand für Fehlermeldungen — Zähler und Zustände, keine Adressen.
    @MainActor
    private static func describe(_ engine: VLCPlaybackEngine) -> String {
        let stats = engine.player?.media?.statistics
        return """
        state=\(engine.state) raw=\(engine.player.map { String(describing: $0.state) } ?? "nil") \
        videoOut=\(engine.player?.hasVideoOut ?? false) decodedVideo=\(stats.map { Int($0.decodedVideo) } ?? -1) \
        pictures=\(stats.map { Int($0.displayedPictures) } ?? -1) audio=\(stats.map { Int($0.playedAudioBuffers) } ?? -1) \
        read=\(stats.map { Int($0.readBytes) } ?? -1) length=\(engine.player?.media?.length.intValue ?? -1) \
        sameMedia=\(engine.player?.media === engine.activeVLCMedia) activeNil=\(engine.activeVLCMedia == nil)
        """
    }

    func item(_ url: URL) -> MediaItem {
        MediaItem(id: "b891-datei", title: "Archiv", url: url, streamType: .unknown, kind: .live, archiveSegmentDuration: 60)
    }

    /// Alle Bedingungen von `isArchiveTransferComplete` einzeln — für Fehlermeldungen.
    @MainActor
    private static func transferDiagnosis(_ engine: VLCPlaybackEngine) -> String {
        let signal = engine.archiveStandby.activeSignal.generation
        let pictures = engine.activeVLCMedia.map { Int($0.statistics.displayedPictures) } ?? -1
        return """
        state=\(engine.state) pendingSeek=\(engine.pendingSeek != nil) seamlessWindow=\(engine.seamlessSwitch != nil) \
        retiree=\(engine.archiveStandby.retiree != nil) held=\(engine.pauseWished) \
        position=\(engine.player?.position ?? -1) completeGen=\(String(describing: engine.archiveStandby.transferCompleteGeneration)) \
        signalGen=\(signal) pictures=\(pictures)
        """
    }

    /// Steht für die drei Zeichen (siehe Typ-Doku).
    @MainActor
    func markTransferComplete(_ engine: VLCPlaybackEngine) {
        engine.archiveStandby.transferCompleteGeneration = engine.archiveStandby.activeSignal.generation
    }

    @MainActor
    // Zeitgrenzen großzügig: Der CI-Mac baut zeitweise ein zweites Projekt parallel (Last ~11,
    // B-891 PR 6) — „bereit“ dauerte dann über 5 s. Die Regeln selbst prüfen die Paket-Tests.
    @Test func bLaeuftEchtDurchVorbereitenVerwerfenUndUebergabe() async throws {
        let fileA = try await ArchiveTestMovie.make(name: "a", seconds: 12)
        let fileB = try await ArchiveTestMovie.make(name: "b", seconds: 12)
        defer {
            try? FileManager.default.removeItem(at: fileA)
            try? FileManager.default.removeItem(at: fileB)
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        let canvas = UIView(frame: host.view.bounds)
        host.view.addSubview(canvas)
        let engine = VLCPlaybackEngine()
        defer { engine.teardown() }
        engine.attach(drawable: canvas)

        try await startA(engine, file: fileA)
        await discardDuringPreparation(engine, file: fileB)
        try await prepareSilentStandby(engine, file: fileB)
        await takeOverWithDeniedAudio(engine, canvas: canvas)
        await secondHandover(engine, file: fileA, canvas: canvas)
        await trackChangesDiscardAnOpenStandby(engine, file: fileB)
        await seekWithKnownLengthInvalidates(engine, file: fileB)
    }

    /// B-912: Ist der Hauptthread beim Vorbereiten besetzt (CI unter Last), stauen sich Bs
    /// Zustandsmeldungen. „Bereit“ darf dann nicht verloren gehen, nur weil VLC beim späteren
    /// Auswerten schon von `paused` weiter nach `buffering` gezogen ist.
    @MainActor
    @Test func bWirdAuchBeiBesetztemHauptthreadBereit() async throws {
        let fileA = try await ArchiveTestMovie.make(name: "a-last", seconds: 12)
        let fileB = try await ArchiveTestMovie.make(name: "b-last", seconds: 12)
        defer {
            try? FileManager.default.removeItem(at: fileA)
            try? FileManager.default.removeItem(at: fileB)
        }
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 240)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        let canvas = UIView(frame: host.view.bounds)
        host.view.addSubview(canvas)
        let engine = VLCPlaybackEngine()
        defer { engine.teardown() }
        engine.attach(drawable: canvas)

        try await startA(engine, file: fileA)
        markTransferComplete(engine)
        #expect(engine.prepareArchiveStandby(item(fileB), generation: 1))
        let standby = try #require(engine.archiveStandby.standby)
        // Hauptthread besetzt halten, während B öffnet — so, wie es ein ausgelasteter CI-Mac tut.
        Self.blockMainThread(seconds: 2)
        #expect(await waitUntil(20) { engine.archiveStandbyStatus == .ready(generation: 1) },
                "B wird nach besetztem Hauptthread nicht bereit: status=\(engine.archiveStandbyStatus) raw=\(standby.player.state.rawValue)")
        #expect(standby.media.statistics.displayedPictures == 0)
        #expect(standby.media.statistics.playedAudioBuffers == 0)
        #expect(!standby.player.isPlaying)
    }

    /// Synchron, ohne Unterbrechung: Nichts anderes kommt auf dem Hauptthread dazwischen.
    @MainActor
    private static func blockMainThread(seconds: TimeInterval) {
        usleep(useconds_t(seconds * 1_000_000))
    }

    /// A spielt mit Bild.
    @MainActor
    func startA(_ engine: VLCPlaybackEngine, file: URL) async throws {
        let seen = StateLog()
        let observer = Task { @MainActor in for await state in engine.statePublisher { seen.states.append(state) } }
        defer { observer.cancel() }
        engine.load(item(file))
        engine.play()
        var snapshot = ""
        #expect(await waitUntil(10) {
            if engine.state == .playing, snapshot.isEmpty { snapshot = Self.describe(engine) }
            return engine.state == .playing && engine.hasDisplayedPictureOfCurrentMedia
        }, "A kommt nicht ins Bild: \(snapshot) jetzt \(Self.describe(engine)) Zustände: \(seen.states)")
    }

    /// Verwerfen während der Vorbereitung: B ist sofort weg und wird freigegeben.
    @MainActor
    private func discardDuringPreparation(_ engine: VLCPlaybackEngine, file: URL) async {
        markTransferComplete(engine)
        let prepared = engine.prepareArchiveStandby(item(file), generation: 1)
        #expect(prepared)
        weak var discarded = engine.archiveStandby.standby?.player
        weak var discardedLibrary = engine.archiveStandby.standby?.library
        engine.discardArchiveStandby()
        #expect(engine.archiveStandbyStatus == .none)
        #expect(engine.archiveStandby.standby == nil)
        #expect(await waitUntil(15) { discarded == nil && discardedLibrary == nil }, "verworfenes B wird nicht freigegeben")
    }

    /// Vorbereiten: stumm, versteckt, pausiert bereit; weder Bild noch Ton von B.
    @MainActor
    func prepareSilentStandby(_ engine: VLCPlaybackEngine, file: URL) async throws {
        markTransferComplete(engine)
        let prepared = engine.prepareArchiveStandby(item(file), generation: 2)
        #expect(prepared)
        let standby = try #require(engine.archiveStandby.standby)
        #expect(standby.carrier.isHidden)
        #expect(standby.player.audio?.isMuted == true)
        #expect(standby.player.libraryInstance !== engine.player?.libraryInstance)
        #expect(await waitUntil(20) { engine.archiveStandbyStatus == .ready(generation: 2) }, "B wird nicht bereit")
        try? await Task.sleep(for: .milliseconds(500))
        #expect(standby.media.statistics.displayedPictures == 0)
        #expect(standby.media.statistics.playedAudioBuffers == 0)
        // VLC meldet im pausierten Start zuletzt oft `buffering` (Füllstand), nie `playing`.
        #expect(!standby.player.isPlaying)
        #expect(standby.player.state != .playing)
    }

    /// Übernahme am Ende von A; die Tonprüfung beim ersten Bild lehnt ab — B bleibt stumm und
    /// pausiert, A und seine Bibliothek werden freigegeben; erst `play()` gibt den Ton frei.
    @MainActor
    private func takeOverWithDeniedAudio(_ engine: VLCPlaybackEngine, canvas: UIView) async {
        #expect(await waitUntil(30) { engine.state == .ended }, "A endet nicht")
        weak var previous = engine.player
        weak var previousLibrary = engine.archiveStandby.activeLibrary
        // Takeover und erstes Bild: Ja, Nein. Danach fragt jedes Play neu (Entscheid 3): erst Nein, dann Ja.
        let gate = AudioGateScript([true, false, false, true])
        let tookOver = engine.takeOverArchiveStandby(generation: 2, mayStartAudio: gate.ask, declined: {})
        #expect(tookOver == .taken)
        #expect(engine.state == .buffering)
        #expect(await waitUntil(10) { gate.calls >= 2 }, "kein erstes Bild von B")
        #expect(gate.calls == 2)
        #expect(engine.player?.audio?.isMuted == true)
        #expect(engine.gate.audioHeld)
        #expect(engine.pauseWished)
        #expect(await waitUntil(3) { engine.player?.state == .paused }, "B bleibt nicht pausiert")
        #expect(engine.archiveStandby.activeCarrier?.isHidden == false)
        #expect(engine.archiveStandby.activeCarrier?.superview === canvas)
        #expect(await waitUntil(15) { previous == nil && previousLibrary == nil }, "A wird nicht freigegeben")
        // Erstes Play: Die Sitzung fragt neu und lehnt ab — alles bleibt stumm und angehalten.
        engine.play()
        #expect(gate.calls == 3)
        try? await Task.sleep(for: .milliseconds(500))
        #expect(engine.player?.audio?.isMuted == true, "Play gibt den Ton nach einem Nein nicht von selbst frei")
        #expect(engine.state != .playing)
        #expect(engine.wallClockAnchor == nil)
        // Zweites Play: Ja — jetzt wird der Ton frei und „spielt“ gemeldet.
        engine.play()
        #expect(gate.calls == 4)
        #expect(await waitUntil(2) { engine.player?.audio?.isMuted == false }, "Ton bleibt nach dem Ja stumm")
        #expect(await waitUntil(5) { engine.state == .playing })
    }

    /// Zweite Übergabe: C übernimmt, die Prüfung erlaubt den Ton, B wird freigegeben.
    @MainActor
    private func secondHandover(_ engine: VLCPlaybackEngine, file: URL, canvas: UIView) async {
        markTransferComplete(engine)
        let prepared = engine.prepareArchiveStandby(item(file), generation: 3)
        #expect(prepared)
        #expect(await waitUntil(20) { engine.archiveStandbyStatus == .ready(generation: 3) })
        #expect(await waitUntil(30) { engine.state == .ended }, "B endet nicht")
        weak var previous = engine.player
        weak var previousLibrary = engine.archiveStandby.activeLibrary
        let tookOver = engine.takeOverArchiveStandby(generation: 3, mayStartAudio: { true }, declined: {})
        #expect(tookOver == .taken)
        #expect(await waitUntil(10) { engine.gate.handoff == .none && engine.state == .playing })
        #expect(await waitUntil(2) { engine.player?.audio?.isMuted == false }, "Ton bleibt nach der Übergabe stumm")
        #expect(!engine.pauseWished)
        #expect(await waitUntil(15) { previous == nil && previousLibrary == nil }, "B wird nicht freigegeben")
        #expect(canvas.subviews.filter { $0 is VLCArchiveCarrierView }.count == 1)
    }

    /// Ein Spurwechsel (Untertitel „Aus“ und Tonspur) verwirft ein schon
    /// geöffnetes B samt Verbindung, bevor A mutiert — nicht nur die Freigabe.
    @MainActor
    private func trackChangesDiscardAnOpenStandby(_ engine: VLCPlaybackEngine, file: URL) async {
        let changes: [(generation: Int, change: () -> Void)] = [
            (4, { engine.setSubtitleTrack(nil) }),
            (5, { engine.setAudioTrack(engine.currentAudioSelection.trackID ?? "-1") })
        ]
        for step in changes {
            markTransferComplete(engine)
            #expect(engine.prepareArchiveStandby(item(file), generation: step.generation),
                    "Vorbereiten abgelehnt: \(Self.transferDiagnosis(engine))")
            weak var opened = engine.archiveStandby.standby?.player
            weak var openedLibrary = engine.archiveStandby.standby?.library
            step.change()
            #expect(engine.archiveStandbyStatus == .none)
            #expect(engine.archiveStandby.standby == nil)
            #expect(!engine.isArchiveTransferComplete)
            #expect(await waitUntil(15) { opened == nil && openedLibrary == nil }, "B wird nach dem Spurwechsel nicht freigegeben")
        }
    }

    /// Bekannte Länge → normaler Sprungweg; die Freigabe fällt trotzdem sofort.
    @MainActor
    private func seekWithKnownLengthInvalidates(_ engine: VLCPlaybackEngine, file: URL) async {
        #expect(await waitUntil(5) { (engine.player?.media?.length.intValue ?? 0) > 0 }, "VLC kennt keine Länge")
        markTransferComplete(engine)
        #expect(engine.isArchiveTransferComplete, "\(Self.transferDiagnosis(engine))")
        let generation = engine.archiveStandby.activeSignal.generation
        engine.seek(to: 0.5)
        #expect(engine.archiveStandby.activeSignal.generation == generation + 1)
        #expect(engine.archiveStandby.transferCompleteGeneration == nil)
        #expect(!engine.isArchiveTransferComplete)
        let prepared = engine.prepareArchiveStandby(item(file), generation: 6)
        #expect(!prepared)
    }
}

/// H6 (B-930 D1): B spielt nach dem Halten von vorn. Die Datei hat eine bekannte Länge;
/// gemessen wird die Zeit von der Übernahme bis `.ended` und die Stelle beim ersten `.playing`.
/// Spielte B nach 3 s Halten von der Mitte weiter, wäre die Zeit bis zum Ende um die Haltezeit zu kurz.
///
/// **Ohne Zeitmarke im Bild:** Ein Clip mit sichtbarer Marke bräuchte, um den ersten gezeigten Inhalt
/// zu prüfen, ein Auslesen von VLCs Bildebene (Metal/OpenGL). Dafür gibt es hier keinen belegten Weg
/// (siehe `captureArchiveFreezeFrame`: UIKit-Momentaufnahmen enthalten die Bildebene möglicherweise
/// nicht, Messpunkt M2). Der Nachweis über Zeit und Stelle ist der heute tragfähige; die Bildprüfung
/// bleibt Teil der Geräteabnahme in D2.
extension VLCArchiveStandbyLifecycleHostedTests {
    @MainActor
    @Test func bSpieltNachDemHaltenVonVorn() async throws {
        let seconds = 6
        let fileA = try await ArchiveTestMovie.make(name: "h6-a", seconds: seconds)
        let fileB = try await ArchiveTestMovie.make(name: "h6-b", seconds: seconds)
        defer {
            try? FileManager.default.removeItem(at: fileA)
            try? FileManager.default.removeItem(at: fileB)
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        let canvas = UIView(frame: host.view.bounds)
        host.view.addSubview(canvas)
        let engine = VLCPlaybackEngine()
        defer { engine.teardown() }
        engine.attach(drawable: canvas)

        try await startA(engine, file: fileA)
        markTransferComplete(engine)
        #expect(engine.prepareArchiveStandby(item(fileB), generation: 1))
        #expect(await waitUntil(20) { engine.archiveStandbyStatus == .ready(generation: 1) }, "B wird nicht bereit")
        // Halten: B steht bereit und pausiert, während A weiterspielt.
        try? await Task.sleep(for: .seconds(3))
        #expect(await waitUntil(30) { engine.state == .ended }, "A endet nicht")

        let start = ContinuousClock.now
        let tookOver = engine.takeOverArchiveStandby(generation: 1, mayStartAudio: { true }, declined: {})
        #expect(tookOver == .taken)
        #expect(await waitUntil(15) { engine.state == .playing }, "B spielt nach der Übernahme nicht")
        let untilPlaying = start.duration(to: .now)
        let positionAtPlaying = engine.playbackTime?.position
        #expect(await waitUntil(40) { engine.state == .ended }, "B endet nicht")
        let untilEnded = start.duration(to: .now)

        let ended = Double(untilEnded.components.seconds) + Double(untilEnded.components.attoseconds) / 1e18
        let playing = Double(untilPlaying.components.seconds) + Double(untilPlaying.components.attoseconds) / 1e18
        // Von vorn: nicht um die Haltezeit (3 s) verkürzt, und nicht Minuten länger als die Datei.
        #expect(ended >= Double(seconds) - 1.5, "B endet zu früh (Mitte statt Anfang?): \(ended) s bis Ende, \(playing) s bis Spielen")
        #expect(ended <= Double(seconds) + 10, "B endet zu spät: \(ended) s")
        #expect((positionAtPlaying ?? 0) < 2.5, "B beginnt nicht vorn: Stelle \(String(describing: positionAtPlaying))")
    }
}

// MARK: - Tonentscheidung beim Takeover

extension VLCArchiveStandbyLifecycleHostedTests {
    /// **Integration (G6, Weg 11):** B übernimmt, liefert sein erstes eigenes Bild, und die Tonprüfung der Sitzung
    /// entscheidet. Abgelehnt: B bleibt stumm und pausiert, der Zustandsstrom zeigt keinen Start, die Ersatzuhr steht.
    /// Erteilt: genau ein Start.
    @MainActor
    @Test(arguments: [false, true]) func takeoverAudioDecision(granted: Bool) async throws {
        let fileA = try await ArchiveTestMovie.make(name: "ton-a", seconds: 6)
        let fileB = try await ArchiveTestMovie.make(name: "ton-b", seconds: 12)
        defer {
            try? FileManager.default.removeItem(at: fileA)
            try? FileManager.default.removeItem(at: fileB)
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        let canvas = UIView(frame: host.view.bounds)
        host.view.addSubview(canvas)
        let engine = VLCPlaybackEngine()
        defer { engine.teardown() }
        engine.attach(drawable: canvas)
        // Der **gesamte** Zustandsstrom (jede Veröffentlichung, auch kurze) über `stateTap`, dazu die Ersatzuhr bei jeder.
        let log = StateLog()
        var anchoredWhilePublishing = 0
        engine.stateTap = { state in
            log.states.append(state)
            if engine.gate.handoff != .none, engine.wallClockAnchor != nil { anchoredWhilePublishing += 1 }
        }

        try await startA(engine, file: fileA)
        try await prepareSilentStandby(engine, file: fileB)
        #expect(await waitUntil(30) { engine.state == .ended }, "A endet nicht")
        let script = AudioGateScript([true, granted])
        let statesBefore = log.states.count
        #expect(engine.takeOverArchiveStandby(generation: 2, mayStartAudio: script.ask, declined: {}) == .taken)
        // Während die Entscheidung aussteht, ist die Ersatzuhr nie verankert und nie „spielt“ gemeldet.
        var anchoredBeforeDecision = 0
        let deadline = ContinuousClock.now + .seconds(10)
        while script.calls < 2, ContinuousClock.now < deadline {
            if engine.wallClockAnchor != nil { anchoredBeforeDecision += 1 }
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(script.calls == 2, "kein erstes Bild von B")
        #expect(anchoredBeforeDecision == 0, "Die Ersatzuhr war vor der Entscheidung verankert")
        #expect(anchoredWhilePublishing == 0, "Die Ersatzuhr war bei einer Veröffentlichung vor der Entscheidung verankert")
        try? await Task.sleep(for: .seconds(1.5))
        let afterTakeover = log.states.dropFirst(statesBefore)
        #expect(script.calls == 2)
        if granted {
            #expect(afterTakeover.filter { $0 == .playing }.count == 1, "Zustände: \(Array(afterTakeover))")
            #expect(engine.player?.audio?.isMuted == false)
            #expect(!engine.pauseWished)
        } else {
            #expect(!afterTakeover.contains(.playing), "Der Strom zeigte einen Start: \(Array(afterTakeover))")
            #expect(engine.state != .playing)
            #expect(engine.player?.audio?.isMuted == true)
            #expect(engine.pauseWished)
            #expect(engine.wallClockAnchor == nil, "Die Ersatzuhr läuft")
        }
    }
}
