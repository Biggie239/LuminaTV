import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// Container-Endung beim M3U-Import (B-583) — aus `ImportMappingTests.swift` herausgelöst, weil
/// diese sonst die SwiftLint-Grenzen für Datei- und Typlänge gerissen hätte. Eigene Datei, eigene
/// Verantwortung (dieselbe Regel wie bei `ChannelGroupSortTests`).
@Suite struct ImportMappingExtensionTests {
    /// B-583: Die Endung kommt aus dem Adresspfad und wird AUCH dann gespeichert, wenn die
    /// Adresse wegen Zugangsdaten verworfen wird — sonst hätten Auflösung und Downloads bei einer
    /// Provider-Playlist nie eine Endung.
    @Test func m3uItemKeepsPathExtensionEvenWhenURLIsSanitized() {
        let credentialBearing = ParsedM3UItem(
            name: "Film", url: "http://host/movie/user123/pass456/9999.mkv"
        )
        let dto = ImportMapping.m3uItem(credentialBearing)

        #expect(dto.streamURL == nil, "Adresse mit Zugangsdaten darf nicht gecacht werden")
        #expect(dto.containerExtension == "mkv", "Endung ist kein Geheimnis und muss erhalten bleiben")
    }

    /// Ohne Endung im Pfad bleibt das Feld leer — geraten wird nicht.
    @Test func m3uItemLeavesExtensionNilWithoutPathExtension() {
        #expect(ImportMapping.m3uItem(ParsedM3UItem(name: "Live", url: "http://host/live/12345"))
            .containerExtension == nil)
    }

    /// B-583: Bei rtsp/rtmp entscheidet das Protokoll, nicht die Endung. Eine
    /// gespeicherte „mp4" würde AVKit behaupten, während die Wiedergabe VLC nimmt — also gar
    /// keine Endung speichern.
    @Test func m3uItemIgnoresExtensionForProtocolStreams() {
        for url in ["rtsp://user:pass@host/camera.mp4", "rtmp://host/live/stream.mp4"] {
            #expect(ImportMapping.m3uItem(ParsedM3UItem(name: "X", url: url))
                .containerExtension == nil, "Protokoll-Stream darf keine Endung tragen: \(url)")
        }
    }

    /// Query-Teile dürfen die Endung nicht verfälschen.
    @Test func m3uItemIgnoresQueryWhenDerivingExtension() {
        #expect(ImportMapping.m3uItem(ParsedM3UItem(name: "Film", url: "http://host/a/b.ts?sig=x.mp4"))
            .containerExtension == "ts")
    }

    /// B-583: Der Teil hinter dem letzten Punkt ist nicht zwingend
    /// eine Endung. Ohne Allowlist landete ein Zugriffstoken als „Container-Endung" in der
    /// Datenbank — genau das, was ADR 0002 verhindern soll.
    @Test func m3uItemDropsSuffixesThatAreNotKnownContainers() {
        let dto = ImportMapping.m3uItem(ParsedM3UItem(
            name: "Film", url: "http://user:pass@host/video/session.s3cr3t-access-token"
        ))

        #expect(dto.streamURL == nil)
        #expect(dto.containerExtension == nil, "Unbekanntes Suffix darf nicht gespeichert werden")
    }

    /// B-583: Die Einordnung nimmt die GANZE Adresse. Ein
    /// `/hls/`-Segment schickt die Wiedergabe zu AVKit, obwohl die Datei auf `.ts` endet — die
    /// nackte Endung hätte VLC behauptet, während die Wiedergabe AVKit nimmt.
    @Test func m3uItemCanonicalizesHLSPathsRegardlessOfFileExtension() {
        #expect(ImportMapping.m3uItem(ParsedM3UItem(name: "Film", url: "http://user:pass@host/hls/stream.ts"))
            .containerExtension == "m3u8", "HLS-Pfad muss als HLS gespeichert werden")
    }

    /// Gegenprobe: dieselbe Datei OHNE HLS-Signal bleibt „ts" (und damit VLC).
    @Test func m3uItemKeepsTransportStreamWithoutHLSSignal() {
        #expect(ImportMapping.m3uItem(ParsedM3UItem(name: "Film", url: "http://host/vod/stream.ts"))
            .containerExtension == "ts")
    }
}
