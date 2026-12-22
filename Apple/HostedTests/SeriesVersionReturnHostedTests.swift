import Foundation
import SwiftUI
import Testing
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Player-Rückkehr der Xtream-Serienseite gegen Neuladen und Wechsel** (B-908 P4c-1): Reservierung der
/// Fortschrittsanforderung beim Auslöser und Besuchsprüfung am Rückkehr-Task. Ausgelagert aus
/// `SeriesVersionStateHostedTests` (Längengrenze); deren Helfer sind dafür nicht mehr `private`.
extension SeriesVersionStateHostedTests {
    /// Die Anforderungsnummer wird beim Auslöser reserviert. Der Task der Rückkehr wird an seinem Anfang
    /// angehalten, das Neuladen kommt bis zu seinem Fortschrittsabruf, dann läuft der alte Task an; der Ladezustand endet,
    /// und der neue Stand (Folge 112 angefangen, Liste mit nur einer Staffel) gilt.
    @Test func p2aRueckkehrVorDerReservierungEntwertetDenNeuenLadelaufNicht() async throws {
        try await withDebugGate(true) {
            let script = script()
            let generation = DetailCatalogGeneration()
            let (hosted, _) = try await open(script, generation: generation)
            let dismissed = try #require(hosted.probe.playerDismissed)
            let reload = try #require(hosted.probe.reload)
            hosted.probe.holdsReturnTask = true
            dismissed()
            await settle { hosted.probe.heldReturnTaskCount == 1 }
            #expect(hosted.probe.heldReturnTaskCount == 1, "der Task der Rückkehr ist angehalten, bevor er etwas tut")
            script.set(seriesInfo(base: 100, seasons: [1: 2]), for: "a")
            try progressRow(hosted.container, stream: 112, position: 900)
            generation.bump(sourceID: sourceSnapshot.id)
            script.holdProgress(true)
            reload()
            await settle { script.heldProgressCount >= 1 }
            #expect(script.heldProgressCount >= 1, "der neue Lauf hängt nachweislich an seinem Fortschrittsabruf")
            hosted.probe.releaseReturnTasks()
            await settle { hosted.probe.returnTaskEnds >= 1 }
            #expect(hosted.probe.returnTaskEnds >= 1, "der alte Task ist abgeschlossen, bevor der neue Abruf freigegeben wird")
            script.releaseProgress()
            await settle { page(hosted)?.phase == .loaded && page(hosted)?.buttonEpisode == "112" }
            #expect(page(hosted)?.phase == .loaded, "der Ladezustand endet")
            #expect(page(hosted)?.visibleEpisodes == ["111", "112"])
            #expect(page(hosted)?.buttonEpisode == "112" && page(hosted)?.buttonAction == .resume, "der neue Stand gilt")
            await hosted.close()
        }
    }

    /// **Besuchsprüfung am Rückkehr-Task:** Ein für A eingeplanter Task, der erst nach dem Wechsel auf B
    /// anläuft, liest nicht mehr für A.
    @Test func rueckkehrVonANachDemWechselAufBLiestNichtMehr() async throws {
        try await withDebugGate(true) {
            let script = script()
            let (hosted, _) = try await open(script)
            let dismissed = try #require(hosted.probe.playerDismissed)
            hosted.probe.holdsReturnTask = true
            dismissed()
            await settle { hosted.probe.heldReturnTaskCount == 1 }
            #expect(hosted.probe.heldReturnTaskCount == 1, "der Task von A ist angehalten, bevor er etwas tut")
            try pick(hosted, "b")()
            await settle { page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .loaded }
            let readsBefore = script.progressCallCount
            let endsBefore = hosted.probe.returnTaskEnds
            hosted.probe.releaseReturnTasks()
            await settle { hosted.probe.returnTaskEnds > endsBefore }
            #expect(hosted.probe.returnTaskEnds > endsBefore, "der Task von A ist abgeschlossen")
            #expect(script.progressCallCount == readsBefore, "für A wurde nicht mehr gelesen")
            await hosted.close()
        }
    }
}
#endif
