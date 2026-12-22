import Foundation
import Network
import os
import Testing
import UIKit
import IPTVModels
import IPTVPlayback
import VLCKit
@testable import IPTVPlayer_iOS

// MARK: - B-891 PR 3c: Vertrag „end of stream" und Trägeransicht (Plan 11.2, 11.3, 12.1)

/// Der Meldungstext „end of stream" des Moduls `prefetch` ist kein API-Vertrag (Plan 11.2): Die
/// Fassung ist auf VLCKit 3.7.4 festgenagelt. Dieser Test belegt ohne Anbieter und ohne
/// Projektressource — der lokale Server oben liefert eine kleine synthetische TS-Datei über
/// HTTP —, dass die eigene Archiv-Bibliothek der echten Engine die Meldung bekommt. Bleibt sie nach
/// einem VLCKit-Wechsel aus, schlägt dieser Test fehl; die App selbst fällt dann still auf den
/// Anschluss am Dateiende (K4b) zurück, weil das dritte Zeichen fehlt. Liegt in dieser Datei, weil
/// der Server `private` ist und eine neue Testdatei die Projektdatei ändern müsste.
@Suite(.serialized) struct VLCArchiveTransferContractHostedTests {
    @MainActor
    private func archiveItem(on server: HeaderRecordingServer, path: String) throws -> MediaItem {
        MediaItem(
            id: "b891-\(path)", title: "Archiv",
            url: try #require(URL(string: "http://127.0.0.1:\(server.port)/b891/\(path).ts")),
            streamType: .ts, kind: .live, archiveSegmentDuration: 60
        )
    }

    @MainActor
    @Test func dieEigeneArchivBibliothekMeldetDasUebertragungsende() async throws {
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let engine = VLCPlaybackEngine()
        defer { engine.teardown() }

        engine.load(try archiveItem(on: server, path: "ende"))
        engine.play()
        let signal = engine.archiveStandby.activeSignal
        // Plan 12.1: eigene Bibliothek je Player, nicht die gemeinsame.
        let library = try #require(engine.archiveStandby.activeLibrary)
        #expect(library !== VLCLibrary.shared())
        #expect(engine.player?.libraryInstance === library)

        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline, !signal.hasEndOfStreamForCurrentGeneration {
            try? await Task.sleep(for: .milliseconds(100))
        }
        #expect(signal.hasEndOfStreamForCurrentGeneration, "keine „end of stream“-Meldung: \(server.requests.map(\.path))")
        #expect(server.requests.contains { $0.path == "/b891/ende.ts" })
    }

    /// Trägeransicht in der einen Zeichenfläche: nicht bedienbar, nicht fokussierbar, für VoiceOver
    /// unsichtbar, gleich groß wie die Fläche; ohne fertige Übertragung öffnet die Engine kein B, und
    /// der Abbau nimmt die Trägeransicht wieder heraus.
    @MainActor
    @Test func dieTraegeransichtLiegtInDerFlaecheUndOhneUebertragungsendeGibtEsKeinB() async throws {
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let engine = VLCPlaybackEngine()
        let canvas = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))

        engine.load(try archiveItem(on: server, path: "traeger"))
        engine.attach(drawable: canvas)
        let carrier = try #require(engine.archiveStandby.activeCarrier)
        #expect(carrier.superview === canvas)
        #expect(carrier.frame == canvas.bounds)
        #expect(!carrier.isUserInteractionEnabled)
        #expect(carrier.accessibilityElementsHidden)
        #expect((engine.player?.drawable as? UIView) === carrier)

        #expect(!engine.isArchiveTransferComplete)
        #expect(!engine.prepareArchiveStandby(try archiveItem(on: server, path: "b"), generation: 1))
        #expect(engine.archiveStandbyStatus == .none)
        engine.discardArchiveStandby()

        engine.teardown()
        #expect(carrier.superview == nil)
        #expect(engine.archiveStandby.activeCarrier == nil)
    }
}
