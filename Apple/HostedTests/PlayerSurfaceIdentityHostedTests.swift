import AVFoundation
import AVKit
import CoreMedia
import Foundation
import SwiftData
import SwiftUI
import UIKit
import Testing
@testable import IPTVPlayer_iOS
import IPTVPlayback
import IPTVModels
import IPTVSync
import VLCKit

/// B-815: Surface-Identität bleibt an die Engine gebunden — Size-Class-Wechsel dürfen keine
/// neue Representable-Identität erzwingen.
@Suite struct PlayerSurfaceIdentityHostedTests {
    @MainActor
    @Test func theSameEngineKeepsTheSameSurfaceIdentity() {
        let engine = IdentityProbeEngine()
        let first = PlayerPlaybackSurface.stableSurfaceID(for: engine)
        let second = PlayerPlaybackSurface.stableSurfaceID(for: engine)
        #expect(first == second)
    }

    @MainActor
    @Test func aDifferentEngineGetsADifferentSurfaceIdentity() {
        let left = IdentityProbeEngine()
        let right = IdentityProbeEngine()
        #expect(
            PlayerPlaybackSurface.stableSurfaceID(for: left)
                != PlayerPlaybackSurface.stableSurfaceID(for: right)
        )
    }

    /// B-815: Schaltet die Duo-Falte die Anordnung um, baut SwiftUI die Videofläche neu. VLC
    /// zeichnet aber weiter in die View, an die es beim Start gehängt wurde — die Zeichenfläche
    /// muss deshalb in den neuen Rahmen wandern, statt durch eine leere ersetzt zu werden.
    @MainActor
    @Test func aRebuiltSurfaceMovesTheSameCanvasIntoTheNewFrame() throws {
        let engine = VLCPlaybackEngine()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let first = UIHostingController(rootView: VLCVideoSurface(engine: engine))
        window.rootViewController = first
        window.makeKeyAndVisible()
        first.view.layoutIfNeeded()
        let canvas = try #require(engine.surfaceCanvas)
        #expect(canvas.isDescendant(of: first.view))

        let second = UIHostingController(rootView: VLCVideoSurface(engine: engine))
        window.rootViewController = second
        second.view.layoutIfNeeded()

        #expect(engine.surfaceCanvas === canvas)
        #expect(canvas.isDescendant(of: second.view))
        #expect(!canvas.isDescendant(of: first.view))
    }

    /// B-815: VLCs Bildebene setzt ihren Rahmen nur einmal. Wächst die Zeichenfläche beim Falten,
    /// muss die Ebene mitwachsen — sonst baut VLC seinen Puffer nie für die neue Größe auf.
    @MainActor
    @Test func theVideoLayerFollowsTheCanvasSize() throws {
        let engine = VLCPlaybackEngine()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let host = UIHostingController(rootView: VLCVideoSurface(engine: engine))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        let canvas = try #require(engine.surfaceCanvas)
        let videoLayer = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        canvas.addSubview(videoLayer)
        #expect(videoLayer.frame == canvas.bounds)

        canvas.frame = CGRect(x: 0, y: 0, width: 600, height: 420)
        #expect(videoLayer.frame == canvas.bounds)
    }
}

/// Minimale Engine nur für Identitätsvergleiche — kein Playback.
@MainActor
private final class IdentityProbeEngine: PlaybackEngine {
    private(set) var state: PlaybackState = .idle
    private(set) var statePublisher: AsyncStream<PlaybackState>
    private let continuation: AsyncStream<PlaybackState>.Continuation
    var playbackTime: PlaybackTime?
    let allowsPiP = false
    let engineKind = EngineRouter.EngineKind.vlc
    private(set) var videoGravity: VideoGravity = .fit

    init() {
        let (stream, continuation) = AsyncStream<PlaybackState>.makeStream()
        self.statePublisher = stream
        self.continuation = continuation
    }

    func load(_ media: MediaItem) {}
    func play() {}
    func pause() {}
    func seek(to seconds: TimeInterval) {}
    func setAudioTrack(_ id: AudioTrackID) {}
    func setSubtitleTrack(_ id: SubtitleTrackID?) {}
    func setVideoGravity(_ gravity: VideoGravity) { videoGravity = gravity }
    func teardown() { continuation.finish() }
}

/// B-891 PR 3b: Das Standbild entsteht über UIKit und kann nicht abstürzen — auch
/// ohne Bildausgabe (kein Medium geladen) nicht. Gemessen wird hier nur die Absturzsicherheit und
/// die Schichtung, nicht, ob die Aufnahme VLCs Bildinhalt enthält (Geräteabnahme M2).
extension PlayerSurfaceIdentityHostedTests {
    @MainActor
    @Test func theFreezeFrameIsTakenWithoutVideoOutputAndStaysOnTop() throws {
        let engine = VLCPlaybackEngine()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        let host = UIHostingController(rootView: VLCVideoSurface(engine: engine))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        let canvas = try #require(engine.surfaceCanvas)

        // Ohne Medium und Bildausgabe: kein Absturz. Ob UIKit für eine nie gezeichnete Fläche
        // eine Aufnahme liefert, ist Sache von UIKit — Schichtung wird deshalb mit einem
        // eingesetzten Bild geprüft.
        engine.captureArchiveFreezeFrame()
        engine.archiveFreezeFrame.snapshot = UIView()
        engine.showArchiveFreezeFrame()

        let freeze = try #require(canvas.subviews.last as? VLCFreezeFrameView)
        #expect(!freeze.isUserInteractionEnabled)
        #expect(freeze.accessibilityElementsHidden)
        // Eine neue Bildebene (wie VLC sie beim Anschluss anlegt) landet unter dem Standbild.
        canvas.addSubview(UIView())
        #expect(canvas.subviews.last === freeze)

        engine.hideArchiveFreezeFrame()
        #expect(!canvas.subviews.contains { $0 is VLCFreezeFrameView })
    }

    @MainActor
    @Test func withoutACaptureNoFreezeFrameAppears() {
        let engine = VLCPlaybackEngine()
        let canvas = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        engine.attach(drawable: canvas)

        // Nicht in einem Fenster: keine Aufnahme, also auch kein Standbild.
        engine.captureArchiveFreezeFrame()
        engine.showArchiveFreezeFrame()

        #expect(canvas.subviews.isEmpty)
    }
}

/// H1 (B-930 D1): Die produktive Fabrik bekommt bei festgelegten Einstellungen für
/// einen TS-Titel ausdrücklich die VLC-Engine. **Unbedingt kompiliert, ohne `canImport`**: Die
/// Fabrik schaltet Erzeugung und Vorhersage gemeinsam um, ein Vergleich beider bliebe auch beim
/// stillen Rückfall auf AVKit grün — der Typname ist der Beleg.
@MainActor @Suite struct PlaybackEngineFactoryHostedTests {
    private func item(_ type: StreamType, kind: MediaKind = .onDemand) -> MediaItem {
        MediaItem(
            id: "b930-fabrik", title: "Titel", url: URL(string: "http://127.0.0.1:9/titel")!,
            streamType: type, kind: kind
        )
    }

    private func factory(prefersNative: Bool) -> AppPlaybackEngineFactory {
        AppPlaybackEngineFactory(router: EngineRouter(prefersNativePlayer: prefersNative))
    }

    private func typeName(_ engine: any PlaybackEngine) -> String {
        String(describing: type(of: engine))
    }

    @MainActor
    @Test func tsTitelBekommtDieVLCEngine() {
        // Auch mit dem Schalter „Nativen Player nutzen“: TS spielt AVKit nicht zuverlässig.
        for native in [false, true] {
            let engine = factory(prefersNative: native).makeEngine(for: item(.ts))
            defer { engine.teardown() }
            #expect(engine.engineKind == .vlc, "native=\(native)")
            #expect(typeName(engine) == "VLCPlaybackEngine", "native=\(native): \(typeName(engine))")
        }
    }

    @MainActor
    @Test func hlsOhneSchalterBekommtDieVLCEngine() {
        let engine = factory(prefersNative: false).makeEngine(for: item(.hls, kind: .live))
        defer { engine.teardown() }
        #expect(engine.engineKind == .vlc)
        #expect(typeName(engine) == "VLCPlaybackEngine", "\(typeName(engine))")
    }

    @MainActor
    @Test func hlsMitSchalterBekommtAVKit() {
        let engine = factory(prefersNative: true).makeEngine(for: item(.hls, kind: .live))
        defer { engine.teardown() }
        #expect(engine.engineKind == .avkit)
        #expect(typeName(engine) == "AVKitPlaybackEngine", "\(typeName(engine))")
    }

    /// Die Vorhersage sagt dasselbe wie die Erzeugung — für jede Art und beide Schalterstellungen.
    @MainActor
    @Test func vorhersageGleichtErzeugung() {
        let arten: [StreamType] = [.hls, .ts, .rtsp, .rtmp, .srt, .dash, .nativeFile, .unknown]
        for native in [false, true] {
            let fabrik = factory(prefersNative: native)
            for art in arten {
                let titel = item(art)
                let engine = fabrik.makeEngine(for: titel)
                defer { engine.teardown() }
                #expect(fabrik.engineKind(for: titel) == engine.engineKind, "\(art) native=\(native)")
            }
        }
    }
}

#if DEBUG
/// B-908 P5a (Plan §29.7 PP1, PP2): Die **abgedockte** Bild-in-Bild-Sitzung schreibt „gesehen“ über den einen
/// Abschluss-Schreiber und stempelt dabei die eigene Zeile — am echten Auslöser: die Engine meldet `.ended`
/// (über die End-Benachrichtigung ihres Items, wie AVKit sie liefert), der Holder beobachtet seine Engine.
/// Alle Namen und Kennungen sind erfunden.
@Suite(.serialized) @MainActor struct PiPDetachedStampHostedTests {
    private let key = "t:603"

    @MainActor private struct Bed {
        let container: ModelContainer
        let source: SourceSnapshot
        let holder = PiPPlaybackHolder()
        let engine = AVKitPlaybackEngine()
        let item: PlayableItem
    }

    private func bed(titleKey: String?, film: Bool = false) throws -> Bed {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Testquelle", credentialRef: nil, createdAt: Date())
        let context = ModelContext(container)
        let row = Source(kind: .xtream, displayName: "Testquelle", credentialRef: nil)
        row.id = source.id
        context.insert(row)
        let generation = UUID()
        let meta = CachedSourceMeta(sourceID: source.id, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        for kind in [ChannelKind.vod, .series] { meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: kind) }
        context.insert(meta)
        context.insert(CachedChannel(
            streamID: "P1", name: "Testserie", groupTitle: "Frei", kind: .series, sourceID: source.id,
            generation: generation, titleKey: key
        ))
        try context.save()
        let item = film
            ? PlayableItem(streamID: "film-1", title: "Testfilm", kind: .vod, sourceID: source.id)
            : PlayableItem(
                streamID: "501", title: "Testserie — Folge", kind: .series, sourceID: source.id, seriesTitle: "Testserie",
                parentSeriesStreamID: "P1", episodeNumbering: EpisodeNumbering(season: 2, episode: 3), titleKey: titleKey
            )
        return Bed(container: container, source: source, item: item)
    }

    /// Eine winzige gültige Audiodatei (0,1 s Stille, WAV): Das Item lädt ohne Fehler, so dass kein `.failed` den Abschluss
    /// der abgedockten Sitzung vorwegnimmt.
    private func silentMedium() throws -> URL {
        let samples = 800
        var data = Data()
        func put(_ value: UInt32, bytes: Int) { for index in 0..<bytes { data.append(UInt8((value >> (8 * UInt32(index))) & 0xFF)) } }
        data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + samples * 2), bytes: 4)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put(16, bytes: 4); put(1, bytes: 2); put(1, bytes: 2)
        put(8_000, bytes: 4); put(16_000, bytes: 4); put(2, bytes: 2); put(16, bytes: 2)
        data.append(contentsOf: Array("data".utf8)); put(UInt32(samples * 2), bytes: 4)
        data.append(Data(count: samples * 2))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        try data.write(to: url)
        return url
    }

    /// Eine abgedockte Sitzung: echte AVKit-Engine mit geladenem Item, am Holder registriert und übergeben. Wie im
    /// Betrieb zählt der Player seit dem Beginn der Wiedergabe als präsent (`PlayerScreen+Gate`).
    private func detach(_ bed: Bed) throws {
        bed.engine.load(MediaItem(
            id: "501", title: "Testfolge", url: try silentMedium(), streamType: .nativeFile, kind: .onDemand
        ))
        PlayerPresenceTracker.shared.register()
        let representable = AVPlayerViewControllerRepresentable(
            engine: bed.engine, item: bed.item, source: bed.source, autoplayQueue: nil, downloadLease: nil,
            holder: bed.holder, existingController: nil, videoGravity: .fit, systemActions: nil,
            onPiPActiveChange: { _ in }, onFitFillToggle: {}, onSwipeDismiss: {}
        )
        let controller = AVPlayerViewController()
        controller.player = bed.engine.player
        bed.holder.register(PiPPlaybackHolder.Session(
            presentation: .avkit(AVKitPiPPresentation(
                engine: bed.engine, controller: controller,
                coordinator: AVPlayerViewControllerRepresentable.Coordinator(representable)
            )),
            item: bed.item, source: bed.source, autoplayQueue: nil, downloadLease: nil
        ))
        #expect(bed.holder.detachForPiP(engine: bed.engine, container: bed.container))
    }

    private func postEnd(_ engine: AVKitPlaybackEngine) throws {
        let item = try #require(engine.player.currentItem)
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: item)
    }

    private func rows(_ container: ModelContainer) throws -> [WatchProgress] {
        try ModelContext(container).fetch(FetchDescriptor<WatchProgress>())
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<2_000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("\(what) trat nicht ein")
    }

    @Test func pp1DieAbgedockteSitzungStempeltDasEnde() async throws {
        try await TitleGroupingReleaseGate.$testOverride.withValue(true) {
            let bed = try bed(titleKey: key)
            #expect(bed.item.titleKey == key)
            try detach(bed)
            try postEnd(bed.engine)
            await waitUntil("Abschluss geschrieben") { (try? rows(bed.container).first?.finished) == true }
            let row = try #require(try rows(bed.container).first)
            #expect(row.titleKey == key && row.seasonNumber == 2 && row.episodeNumber == 3 && row.parentSeriesStreamID == "P1")
            bed.holder.handlePiPStopped(engine: bed.engine)
        }
    }

    @Test func pp1bOhneBehauptungBleibtDieZeileUngestempelt() async throws {
        try await TitleGroupingReleaseGate.$testOverride.withValue(false) {
            let bed = try bed(titleKey: key)
            #expect(bed.item.titleKey == nil, "Gate zu: keine Behauptung")
            try detach(bed)
            try postEnd(bed.engine)
            await waitUntil("Abschluss geschrieben") { (try? rows(bed.container).first?.finished) == true }
            let row = try #require(try rows(bed.container).first)
            #expect(row.titleKey == nil && row.seasonNumber == nil && row.parentSeriesStreamID == nil)
            bed.holder.handlePiPStopped(engine: bed.engine)
        }
    }

    /// Klasse B: Replay schon im abgedockten Fenster hebt die Marke der eigenen Filmzeile auf; die fremde Zeile bleibt.
    @Test func pp3ReplayImAbgedocktenFensterHebtDieEigeneFilmMarkeAuf() async throws {
        try await TitleGroupingReleaseGate.$testOverride.withValue(true) {
            let bed = try bed(titleKey: nil, film: true)
            let context = ModelContext(bed.container)
            for id in ["film-1", "film-9"] {
                context.insert(WatchProgress(
                    streamID: id, sourceID: bed.source.id, kind: .vod, positionSeconds: 5_900, durationSeconds: 6_000, finished: true
                ))
            }
            try context.save()
            try detach(bed)
            try postEnd(bed.engine)
            await waitUntil("Ende verarbeitet") { bed.engine.state == .ended }
            bed.engine.play()
            await waitUntil("Marke aufgehoben") {
                (try? rows(bed.container).first { $0.streamID == "film-1" }?.finished) == false
            }
            #expect(try rows(bed.container).first { $0.streamID == "film-9" }?.finished == true)
            bed.holder.handlePiPStopped(engine: bed.engine)
        }
    }

    /// **Frühe Entwertung:** Der Restore kommt synchron, bevor der Holder das Ende verarbeitet; die Beobachtung ist dann schon
    /// abgebrochen. Die Nachprüfung nach dem Ticker-Warten (`handleDetachedPlaybackEnded`) belegt dieser Test nicht — das Warten
    /// auf den Ticker lässt sich ohne angehaltenen Ticker nicht deterministisch offenhalten.
    @Test func pp2FruheEntwertungRueckholenVorDerVerarbeitungSchreibtKeineMarke() async throws {
        try await TitleGroupingReleaseGate.$testOverride.withValue(true) {
            let bed = try bed(titleKey: key)
            try detach(bed)
            try postEnd(bed.engine)
            // Synchron zurückgeholt, bevor der Holder das Ende verarbeitet hat: Die Sitzung gehört wieder dem Screen.
            bed.holder.handleRestoreRequested(engine: bed.engine)
            #expect(!bed.holder.isDetached)
            try? await Task.sleep(for: .milliseconds(300))
            #expect(try rows(bed.container).isEmpty, "weder Marke noch Stempel")
            // Der wiederhergestellte Screen meldet den Player wieder ab.
            PlayerPresenceTracker.shared.unregister()
            bed.engine.teardown()
        }
    }
}
#endif
