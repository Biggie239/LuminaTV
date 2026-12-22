import Foundation
import Testing
import IPTVModels
@testable import IPTVPlayback

/// Wie lokale Download-Dateien auf die Wiedergabe-Engines verteilt werden (B-624, PR 4).
///
/// **Keine Produktionsänderung — ein Beleg.** Die Einordnung nach Pfad-Endung funktioniert für
/// `file:`-Adressen bereits, und genau das ist die Voraussetzung dafür, dass der Offline-Weg
/// ohne eigene Sonderbehandlung auskommt. Ohne diese Tests könnte eine spätere Änderung an
/// `StreamType.classify` die Offline-Wiedergabe still umrouten: Ein mkv bei AVKit spielt nicht,
/// und der Fehler wäre erst am Gerät sichtbar.
///
/// Der zweite Grund für diese Datei ist subtiler: `classify` durchsucht bei den späteren
/// Heuristiken den **gesamten** Adresstext. Bei einer lokalen Datei enthält der auch den
/// Verzeichnispfad — die Tests halten fest, dass unsere Ablage dort nichts auslöst.
@Suite struct EngineRouterLocalFileTests {

    /// B-672: Die Formatzuordnung gibt es nur noch MIT gesetztem Schalter. Ohne ihn spielt VLC
    /// alles — **auch heruntergeladene Dateien** (`theDefaultKeepsEvenLocalFilesOnVLC`). Das ist
    /// die Konsequenz daraus, dass der Schalter global gilt: Eine unsichtbare Ausnahme für
    /// Offline-Dateien wäre nicht erklärbar, obwohl dort kein Anbieter mehr dazwischensteht.
    private let router = EngineRouter(prefersNativePlayer: true)

    private func localFile(_ name: String) -> URL {
        URL(filePath: "/var/mobile/Containers/Data/Application/ABC/Library/Application Support/Downloads/Files/\(name)")
    }

    private func kind(_ name: String) -> EngineRouter.EngineKind {
        let url = localFile(name)
        return router.preferredEngineKind(
            for: MediaItem(id: "x", title: "t", url: url, streamType: router.streamType(for: url), kind: .onDemand)
        )
    }

    /// Ohne Schalter bleibt auch die lokale MP4 bei VLC — mit dem bewussten Preis, dass
    /// Bild-im-Bild und AirPlay dort entfallen, obwohl es hier kein Netzrisiko gibt.
    @Test func theDefaultKeepsEvenLocalFilesOnVLC() {
        let plain = EngineRouter()
        let url = localFile("A1B2.mp4")
        let media = MediaItem(id: "x", title: "t", url: url, streamType: plain.streamType(for: url), kind: .onDemand)
        #expect(media.streamType == .nativeFile)
        #expect(plain.preferredEngineKind(for: media) == .vlc)
    }

    @Test func nativeContainersGoToAVKitWhenNativeIsPreferred() {
        // Die drei, die AVKit nativ beherrscht — inklusive System-Bild-im-Bild.
        #expect(router.streamType(for: localFile("A1B2.mp4")) == .nativeFile)
        #expect(router.streamType(for: localFile("A1B2.m4v")) == .nativeFile)
        #expect(router.streamType(for: localFile("A1B2.mov")) == .nativeFile)
        #expect(kind("A1B2.mp4") == .avkit)
    }

    @Test func everythingElseGoesToVLC() {
        // Der häufigste echte Fall bei Anbietern: mkv und avi. AVKit spielt sie nicht.
        #expect(kind("A1B2.mkv") == .vlc)
        #expect(kind("A1B2.avi") == .vlc)
        // Ohne Endung ist keine Aussage möglich — VLC ist die verträglichere Wahl.
        #expect(kind("A1B2") == .vlc)
    }

    @Test func aTransportStreamStaysATransportStream() {
        #expect(router.streamType(for: localFile("A1B2.ts")) == .ts)
        #expect(kind("A1B2.ts") == .vlc)
    }

    @Test func theStoragePathItselfNeverDecidesTheEngine() {
        // `classify` durchsucht für die HLS-/DASH-Heuristiken den gesamten Adresstext. Läge unsere
        // Ablage unter einem Pfad mit `/hls/` oder `.mpd` im Namen, würde jede Datei darin falsch
        // einsortiert. Der Test hält fest, dass die Endung der Datei entscheidet — und ist
        // zugleich die Warnung an jeden, der das Ablageverzeichnis umbenennen will.
        let inHLSLikeFolder = URL(filePath: "/private/var/hls/Downloads/Files/A1B2.mp4")
        #expect(router.streamType(for: inHLSLikeFolder) == .nativeFile)

        // Gegenprobe, damit der Test nicht versehentlich trivial wird: Ohne native Endung schlägt
        // die Verzeichnis-Heuristik sehr wohl durch — deshalb steht die Endungsprüfung in
        // `classify` bewusst VOR ihr.
        let mkvInHLSLikeFolder = URL(filePath: "/private/var/hls/Downloads/Files/A1B2.mkv")
        #expect(router.streamType(for: mkvInHLSLikeFolder) == .hls)
    }
}
