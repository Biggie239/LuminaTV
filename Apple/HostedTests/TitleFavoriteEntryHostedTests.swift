import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Der Einstieg einer Filmseite wird ersetzt** (B-908 P5b-3b, Plan §29.24 D2, Nachzug für den Film): Eine Stern-Aktion der
/// **ersetzten** Hülle (anderer Einstieg über `.id`) eröffnet keine Runde; ein vorher erteilter Tipp schließt nach E2 ab.
@Suite(.serialized) @MainActor struct TitleFavoriteEntryHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    @Test func tfH4dErsetzteHuelleEroeffnetKeineRunde() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader)
            await settle { hosted.probe.favoriteFrames.last != nil }
            let staleA = hosted.probe.favoriteFrames.count - 1
            let before = hosted.probe.favoriteFrames.count
            hosted.navigator.snapshot = row("b")
            await settle { shownID(hosted) == "b" }
            await settle { hosted.probe.favoriteFrames.count > before }
            favTap(hosted, index: staleA)
            await settle()
            #expect(hosted.probe.favoriteTaps == [false], "die ersetzte Hülle eröffnet keine Runde")
            #expect(hosted.probe.favoriteOutcomes.isEmpty)
            #expect(try favRows(container).isEmpty, "keine Zeile")
            favTap(hosted)
            await settle { hosted.probe.favoriteOutcomes.count >= 1 }
            #expect(hosted.probe.favoriteOutcomes == [.applied], "der neue Einstieg arbeitet weiter")
            #expect(try favRows(container) == ["b"])
            await hosted.close()
        }
    }

    /// A→B→A über den Einstieg: Die Aktion der **ersten** A-Hülle lebt nicht wieder auf, obwohl der Einstieg wieder A heißt.
    @Test func tfH4fRueckkehrZumAltenEinstiegBelebtDieAlteAktionNicht() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader)
            await settle { hosted.probe.favoriteFrames.last != nil }
            let staleA = hosted.probe.favoriteFrames.count - 1
            var before = hosted.probe.favoriteFrames.count
            hosted.navigator.snapshot = row("b")
            await settle { shownID(hosted) == "b" }
            await settle { hosted.probe.favoriteFrames.count > before }
            before = hosted.probe.favoriteFrames.count
            hosted.navigator.snapshot = row("a")
            await settle { shownID(hosted) == "a" }
            await settle { hosted.probe.favoriteFrames.count > before }
            favTap(hosted, index: staleA)
            await settle()
            #expect(hosted.probe.favoriteTaps == [false], "die erste A-Hülle eröffnet keine Runde")
            #expect(hosted.probe.favoriteOutcomes.isEmpty)
            #expect(try favRows(container).isEmpty, "keine Zeile")
            favTap(hosted)
            await settle { hosted.probe.favoriteOutcomes.count >= 1 }
            #expect(hosted.probe.favoriteOutcomes == [.applied], "die lebende A-Hülle arbeitet")
            #expect(try favRows(container) == ["a"])
            await hosted.close()
        }
    }

    @Test func tfH4eErteilterTippSchliesstNachEinstiegswechselAb() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader)
            await settle { hosted.probe.favoriteFrames.last != nil }
            let holder = TitleFavoriteGateHolder(source: sourceSnapshot.id)
            await favWaitHolder(holder)
            favTap(hosted)
            await favWaitQueued(source: sourceSnapshot.id)
            hosted.navigator.snapshot = row("b")
            await settle { shownID(hosted) == "b" }
            await holder.finish()
            await settle { hosted.probe.favoriteOutcomes.count >= 1 }
            #expect(hosted.probe.favoriteOutcomes == [.applied], "kein Fassungswechsel: die Runde bleibt gültig (E2)")
            #expect(try favRows(container) == ["a"])
            await hosted.close()
        }
    }

    /// **Klasse „ersetzte Hülle“:** Tipp auf A hinter dem Tor, die Fassungsaktion A→C der ersten Hülle ist
    /// aufbewahrt, der Einstieg wird durch B ersetzt (kein interner Wechsel). Die alte Aktion wechselt nichts und zieht die Runde
    /// des nach E2 gültigen Tipps nicht zurück.
    @Test func tfH4gAlteFassungsaktionNachEinstiegswechselLaesstDenTippUnberuehrt() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b", "c"])
            let (hosted, container) = try favHost(ids: ["a", "b", "c"], reader: reader)
            await settle { hosted.probe.favoriteFrames.last != nil }
            let target = try #require(hosted.probe.frames.last(where: { $0.presentation != nil }))
            let token = try #require(target.presentation?.token)
            let holder = TitleFavoriteGateHolder(source: sourceSnapshot.id)
            await favWaitHolder(holder)
            favTap(hosted)
            await favWaitQueued(source: sourceSnapshot.id)
            hosted.navigator.snapshot = row("b")
            await settle { shownID(hosted) == "b" }
            target.choose(DetailVersionChoice(streamID: "c", token: token))
            await settle()
            #expect(shownID(hosted) == "b", "die alte Fassungsaktion wechselt nichts")
            await holder.finish()
            await settle { hosted.probe.favoriteOutcomes.count >= 1 }
            #expect(hosted.probe.favoriteOutcomes == [.applied], "die Runde des erteilten Tipps bleibt gültig (E2)")
            #expect(try favRows(container) == ["a"])
            await hosted.close()
        }
    }

    /// **Dieselbe Klasse, Merken:** Der Beginn-Rückruf der ersetzten Hülle merkt keine Fassung mehr (Kontrollstart davor: ein Merken).
    @Test func tfH4hAlterBeginnNachEinstiegswechselMerktNichts() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, _) = try favHost(ids: ["a", "b"], reader: reader)
            let caught = PlaybackMemoHostedTests.Catch()
            hosted.probe.remember = caught.seam
            hosted.probe.recordsOnly = true
            await settle { hosted.probe.play != nil }
            let press = try #require(hosted.probe.play)
            press(.automatic)
            let first = try #require(hosted.probe.began)
            first(nil)
            #expect(caught.calls.count == 1, "Kontrolle: Der erste Beginn merkt die Fassung")
            let pressAgain = try #require(hosted.probe.play)
            pressAgain(.automatic)
            let stale = try #require(hosted.probe.began)
            hosted.navigator.snapshot = row("b")
            await settle { shownID(hosted) == "b" }
            stale(nil)
            #expect(caught.calls.count == 1, "die ersetzte Hülle merkt nichts mehr")
            await hosted.close()
        }
    }
}
#endif
