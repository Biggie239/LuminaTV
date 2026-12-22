import Foundation
import SwiftUI
import Testing
import UIKit
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Der Fassungsknopf in der Werkzeugleiste** (B-908, Nutzerentscheid 2026-12-01): auf Film- und Serienseite ein runder
/// Symbol-Knopf ganz links in der Knopfgruppe (B-972), mindestens 44 × 44, bei Standardschrift und AX3 an derselben Stelle; fehlt bei
/// einer Fassung, geschlossenem Tor und ausgeschalteter Plattform-Naht. „Abspielen“ steht wieder allein in der Knopfreihe.
@Suite(.serialized) @MainActor struct DetailVersionBarHostedTests: SeriesVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .xtream, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    /// `awaitsChoice`: nur wenn eine Fassungswahl erscheinen soll, wird auf ihre Darstellung gewartet. In den Fällen ohne
    /// Wahl (Tor zu, Plattform-Naht aus) kam sie nie, und jeder Aufruf lief in den Deckel von 3 s; dort gilt wie in den
    /// Film-Fällen unten das Ruhefenster von `settle()` (0,8 s), bevor geprüft wird, dass nichts erschienen ist.
    private func series(
        size: DynamicTypeSize = .large, ids: [String] = ["a", "b"], mode: DetailVersionVisit? = nil, awaitsChoice: Bool = true
    ) async throws -> SeriesHosted {
        let reader = DetailVersionDeckReader()
        provideSeries(reader, ids: ids)
        let script = SeriesLoadScript()
        script.set(seriesInfo(base: 100, seasons: [1: 2]), for: "a")
        let hosted = try hostSeries(reader: reader, script: script, mode: mode, size: size)
        await settle { page(hosted)?.phase == .loaded }
        if awaitsChoice && ids.count >= 2 { await settle { hosted.probe.frames.last?.presentation != nil } }
        await settle()
        return hosted
    }

    private func expectHitAreas(_ window: UIWindow, _ label: String) {
        let heights = DetailBar.glassHeights(in: window)
        #expect(!heights.isEmpty && heights.allSatisfy { $0 >= 44 - 0.5 }, "\(label): Trefferflächen \(heights)")
    }

    /// Rechts der Stern, ganz links der Fassungsknopf, direkt neben seinem Nachbarn (Film: Download): alle rund (44 × 44), nebeneinander, auf einer Höhe.
    private func expectLeadingVersion(_ buttons: [CGRect], count: Int, _ label: String) {
        guard buttons.count == count, count >= 2 else {
            Issue.record("\(label): erwartet \(count) Leistenknöpfe: \(buttons)")
            return
        }
        let star = buttons[buttons.count - 1]
        let version = buttons[0]
        let neighbor = buttons[1]
        // Rund und so hoch wie der Stern. Die Breite wird nicht mit dem Stern verglichen: Beim Film teilt er sich die Kapsel mit
        // dem Download-Knopf, und das System gibt den Plätzen einer Kapsel bei großer Schrift mehr Breite.
        #expect(abs(version.height - star.height) < 0.5 && abs(version.width - version.height) <= 8, "\(label): Größe \(version.size) gegen Stern \(star.size)")
        #expect(abs(version.minY - star.minY) < 0.5, "\(label): gleiche Höhe")
        #expect(version.maxX <= neighbor.minX + 0.5, "\(label): keine Überlappung")
        #expect(neighbor.minX - version.maxX < 24, "\(label): direkt daneben (Abstand \(neighbor.minX - version.maxX))")
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility3])
    func serieDerKnopfStehtLinksVomSternUndAbspielenStehtAllein(size: DynamicTypeSize) async throws {
        try await withDebugGate(true) {
            let hosted = try await series(size: size)
            #expect(versionShown(hosted), "\(size): zwei Knöpfe in der Leiste")
            expectLeadingVersion(DetailBar.buttons(in: hosted.window), count: 2, "Serie \(size)")
            expectHitAreas(hosted.window, "Serie \(size)")
            let actions = hosted.sink.frames["detail.actions"]
            let main = hosted.sink.frames["cta.main"] ?? hosted.sink.frames["cta.single"]
            if let actions, let main {
                #expect(main.minX >= actions.minX - 0.5 && main.maxX <= actions.maxX + 0.5, "\(size): Abspielen füllt die Reihe allein")
            } else {
                Issue.record("\(size): Messmarken fehlen: \(hosted.sink.frames.keys.sorted())")
            }
            await hosted.close()
        }
    }

    /// Jede Schriftstufe: „Abspielen“ steht allein in der Knopfreihe und füllt sie (nichts rutscht darunter).
    @Test(arguments: [
        DynamicTypeSize.xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge,
        .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5
    ])
    func serieAbspielenFuelltDieReiheBeiJederSchriftgroesse(size: DynamicTypeSize) async throws {
        try await withDebugGate(true) {
            let hosted = try await series(size: size)
            let frames = hosted.sink.frames
            guard let actions = frames["detail.actions"], let main = frames["cta.main"] ?? frames["cta.single"] else {
                Issue.record("\(size): Messmarken fehlen: \(frames.keys.sorted())")
                return
            }
            #expect(main.minX >= actions.minX - 0.5 && main.maxX <= actions.maxX + 0.5 && main.minY >= actions.minY - 0.5, "\(size)")
            await hosted.close()
        }
    }

    @Test func serieOhneWahlTorZuUndPlattformNahtAusZeigenNurDenStern() async throws {
        try await withDebugGate(false) {
            let closed = try await series(awaitsChoice: false)
            #expect(DetailBar.buttons(in: closed.window).count == 1, "Tor zu")
            await closed.close()
        }
        try await withDebugGate(true) {
            let single = try await series(ids: ["a"])
            #expect(DetailBar.buttons(in: single.window).count == 1, "eine Fassung")
            await single.close()
            let tv = try await series(
                mode: DetailVersionVisit.series(gateOpen: true, userEnabled: true, isXtream: true, platformAllows: false),
                awaitsChoice: false
            )
            #expect(DetailBar.buttons(in: tv.window).count == 1, "Plattform-Naht aus: Betriebsart aus")
            await tv.close()
        }
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility3])
    func filmDerKnopfStehtGanzLinksUndFehltOhneWahl(size: DynamicTypeSize) async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader, typeSize: size)
            await settle { hosted.probe.frames.last?.presentation != nil }
            await settle()
            #expect(versionShown(hosted), "\(size): Fassung, Herunterladen, Stern")
            expectLeadingVersion(DetailBar.buttons(in: hosted.window), count: 3, "Film \(size)")
            expectHitAreas(hosted.window, "Film \(size)")
            await hosted.close()
            let single = DetailVersionDeckReader()
            provide(single, ids: ["a"])
            let alone = try host(reader: single, typeSize: size)
            await settle()
            #expect(DetailBar.buttons(in: alone.window).count == 2, "eine Fassung: nur Herunterladen und Stern")
            await alone.close()
        }
        try await withDebugGate(false) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let closed = try host(reader: reader, typeSize: size)
            await settle()
            #expect(DetailBar.buttons(in: closed.window).count == 2, "Tor zu: kein Fassungsknopf")
            await closed.close()
        }
    }
}
#endif
