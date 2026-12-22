import Foundation
import IPTVModels
import Testing
@testable import IPTVPlayback

// Das `kind: .onDemand` in diesen Tests ist **bedeutungslos** und bleibt es: Die Engine-Wahl liest
// die Inhaltsart nicht, sie entscheidet allein an Adresse und Übertragungsart. Der Wert steht nur
// da, weil `MediaItem` ihn seit B-674 verlangt — bewusst ohne Vorgabewert, damit ein echter
// Wiedergabeweg die Frage nicht stillschweigend falsch beantworten kann.

// MARK: - Werkseinstellung (B-672): VLC spielt alles

/// **Der Kern des Produktentscheids vom 2026-08-07.** Ohne gesetzten Schalter geht jeder Titel
/// über VLC — auch die Formate, die AVKit nativ beherrscht, und auch Live.
@Test(arguments: [
    "http://host/live/1.m3u8", "http://host/movie/12345.mp4", "http://host/live/1.ts",
    "http://host/movie/12345.mkv", "rtsp://host/stream.mp4",
])
func everythingRoutesToVLCByDefault(urlString: String) {
    let router = EngineRouter()
    let url = URL(string: urlString)!
    let media = MediaItem(id: "1", title: "Test", url: url, streamType: router.streamType(for: url), kind: .onDemand)
    #expect(router.preferredEngineKind(for: media) == .vlc)
}

/// Die Vorgabe ist Teil der Zusage, nicht nur ein Startwert — ein `EngineRouter()` ohne Argument
/// darf nie den Systemweg wählen.
@Test func theDefaultRouterDoesNotPreferTheNativePlayer() {
    #expect(EngineRouter().prefersNativePlayer == false)
}

// MARK: - Mit Systemplayer-Wunsch: die Formatregeln entscheiden

@Test func hlsRoutesToAVKitWhenNativeIsPreferred() {
    let router = EngineRouter(prefersNativePlayer: true)
    let url = URL(string: "http://host/live/1.m3u8")!
    let media = MediaItem(id: "1", title: "Test", url: url, streamType: router.streamType(for: url), kind: .onDemand)
    #expect(router.preferredEngineKind(for: media) == .avkit)
}

/// TS bleibt bei VLC, **auch mit gesetztem Schalter** — AVKit spielt rohe Transportströme nicht
/// zuverlässig. Der Schalter holt nur zurück, was der Systemplayer wirklich kann.
@Test func tsStaysOnVLCEvenWhenNativeIsPreferred() {
    let router = EngineRouter(prefersNativePlayer: true)
    let url = URL(string: "http://host/live/1.ts")!
    let media = MediaItem(id: "1", title: "Test", url: url, streamType: router.streamType(for: url), kind: .onDemand)
    #expect(router.preferredEngineKind(for: media) == .vlc)
}

@Test func unknownStaysOnVLCEvenWhenNativeIsPreferred() {
    let router = EngineRouter(prefersNativePlayer: true)
    let url = URL(string: "http://host/stream/unrecognized")!
    let media = MediaItem(id: "1", title: "Test", url: url, streamType: router.streamType(for: url), kind: .onDemand)
    #expect(media.streamType == .unknown)
    #expect(router.preferredEngineKind(for: media) == .vlc)
}

// B-422: progressive mp4/m4v/mov-Dateien gehören zum nativen Player (inkl. PiP), nicht zu VLC.
@Test(arguments: ["mp4", "m4v", "mov"])
func nativeFileRoutesToAVKitWhenNativeIsPreferred(ext: String) {
    let router = EngineRouter(prefersNativePlayer: true)
    let url = URL(string: "http://host/movie/user/pass/12345.\(ext)")!
    let media = MediaItem(id: "1", title: "Test", url: url, streamType: router.streamType(for: url), kind: .onDemand)
    #expect(media.streamType == .nativeFile)
    #expect(router.preferredEngineKind(for: media) == .avkit)
}

// MKV bleibt bewusst bei VLC — AVKit spielt den Container nicht.
@Test func mkvStaysOnVLCEvenWhenNativeIsPreferred() {
    let router = EngineRouter(prefersNativePlayer: true)
    let url = URL(string: "http://host/movie/12345.mkv")!
    let media = MediaItem(id: "1", title: "Test", url: url, streamType: router.streamType(for: url), kind: .onDemand)
    #expect(media.streamType == .unknown)
    #expect(router.preferredEngineKind(for: media) == .vlc)
}

// MARK: - Typerkennung (unabhängig vom Schalter)

// Provider-URLs tragen oft Query-Tokens hinter dem Dateinamen — die Endungs-Erkennung
// muss über den Pfad gehen, nicht über das URL-Ende.
@Test func nativeFileWithQueryTokenIsRecognized() {
    let router = EngineRouter(prefersNativePlayer: true)
    let url = URL(string: "http://host/movie/12345.mp4?token=abc.def")!
    let media = MediaItem(id: "1", title: "Test", url: url, streamType: router.streamType(for: url), kind: .onDemand)
    #expect(media.streamType == .nativeFile)
    #expect(router.preferredEngineKind(for: media) == .avkit)
}

// Query-Token, das wie eine andere Endung aussieht (`.mpd`/`mpegts`), darf eine mp4-Datei
// nicht zu VLC kippen — die Pfad-Endung entscheidet zuerst.
@Test func nativeFileBeatsQueryLookalikeExtensions() {
    let router = EngineRouter(prefersNativePlayer: true)
    let url = URL(string: "http://host/movie/12345.mp4?sig=abc.mpd&src=mpegts")!
    let media = MediaItem(id: "1", title: "Test", url: url, streamType: router.streamType(for: url), kind: .onDemand)
    #expect(media.streamType == .nativeFile)
    #expect(router.preferredEngineKind(for: media) == .avkit)
}

// Protokoll schlägt Endung: ein rtsp/rtmp-Stream mit .mp4-Pfad bleibt beim Protokoll-Typ
// (AVKit kann rtsp/rtmp nicht).
@Test(arguments: [("rtsp://host/stream.mp4", StreamType.rtsp), ("rtmp://host/live/movie.mp4", StreamType.rtmp)])
func schemeBeatsNativeFileExtension(urlString: String, expected: StreamType) {
    let router = EngineRouter(prefersNativePlayer: true)
    let url = URL(string: urlString)!
    let media = MediaItem(id: "1", title: "Test", url: url, streamType: router.streamType(for: url), kind: .onDemand)
    #expect(media.streamType == expected)
    #expect(router.preferredEngineKind(for: media) == .vlc)
}

// MARK: - Anfrage-Header (B-893): Header-Sender laufen immer über VLC

@Test(arguments: [
    "http://host/live/1.m3u8", "http://host/movie/12345.mp4", "http://host/live/1.ts",
])
func streamsWithRequestHintsAlwaysRouteToVLC(urlString: String) throws {
    let hints = try #require(StreamRequestHints(userAgent: "Agent", referer: nil))
    let url = URL(string: urlString)!
    for prefersNative in [false, true] {
        let router = EngineRouter(prefersNativePlayer: prefersNative)
        let media = MediaItem(
            id: "1", title: "Test", url: url, streamType: router.streamType(for: url),
            kind: .onDemand, requestHints: hints
        )
        #expect(router.preferredEngineKind(for: media) == .vlc)
    }
}

/// Gegenprobe: Dieselbe Adresse OHNE Header folgt weiter dem Schalter — der Header ist der
/// einzige Unterschied, und der entscheidet beim Zappen über den Engine-Wechsel.
@Test func theSameAddressWithoutHintsStillFollowsTheNativeSwitch() throws {
    let router = EngineRouter(prefersNativePlayer: true)
    let url = URL(string: "http://host/live/1.m3u8")!
    let plain = MediaItem(id: "1", title: "T", url: url, streamType: router.streamType(for: url), kind: .live)
    var hinted = plain
    hinted.requestHints = try #require(StreamRequestHints(userAgent: "Agent", referer: nil))
    #expect(router.preferredEngineKind(for: plain) == .avkit)
    #expect(router.preferredEngineKind(for: hinted) == .vlc)
    #expect(PlaybackOverlayClock.engineNeedsRebuild(
        current: router.preferredEngineKind(for: plain), next: router.preferredEngineKind(for: hinted)
    ))
}

// MARK: - Archiv-Abschnitt (B-891): Die Timeshift-Adresse endet auf `.ts` und bleibt bei VLC

/// Der `EngineRouter` bleibt unverändert (Plan 2.2): Die Archiv-Adresse hat dieselbe Form wie
/// `XtreamClient.archiveURL` sie baut, und `.ts` hält sie auch bei eingeschaltetem „Nativen
/// Player" auf VLC — nur VLC kann sie über die Position spulen.
@Test func archiveSegmentAddressRoutesToVLCEvenWithTheNativeSwitch() {
    let url = URL(string: "http://host:8080/timeshift/user/pass/28/2026-11-17:20-15/101.ts")!
    for prefersNative in [false, true] {
        let router = EngineRouter(prefersNativePlayer: prefersNative)
        let media = MediaItem(
            id: "101", title: "Das Erste", url: url, streamType: router.streamType(for: url),
            kind: .live, archiveSegmentDuration: 28 * 60
        )
        #expect(media.streamType == .ts)
        #expect(router.preferredEngineKind(for: media) == .vlc)
    }
}
