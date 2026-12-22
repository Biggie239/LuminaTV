import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P4e-2 (Plan §28.8 HE9, §28.17 A5 und A6): „Andere Fassung wählen“ aus der Fehleransicht der Xtream-Serienseite.
/// Nur der Wechsel, kein Start (N5, K7); die Übernahme zielt auf die gescheiterte Folge, die der Player beim Druck sichert —
/// nicht auf die gestartete (Autoplay).
@Suite(.serialized) @MainActor struct OtherVersionSeriesHostedTests: SeriesVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .xtream, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func script(bSeasons: [Int: Int] = [1: 2, 2: 3]) -> SeriesLoadScript {
        let script = SeriesLoadScript()
        script.set(seriesInfo(base: 100, seasons: [1: 2, 2: 3]), for: "a")
        script.set(seriesInfo(base: 200, seasons: bSeasons), for: "b")
        script.set(seriesInfo(base: 300, seasons: [1: 2, 2: 3]), for: "c")
        return script
    }

    private func open(
        ids: [String] = ["a", "b"], script: SeriesLoadScript? = nil, model: ParentalControlModel? = nil
    ) async throws -> (SeriesHosted, DetailVersionDeckReader) {
        let reader = DetailVersionDeckReader()
        provideSeries(reader, ids: ids)
        let hosted = try hostSeries(reader: reader, script: script ?? self.script(), model: model)
        hosted.probe.recordsOnly = true
        await settle { page(hosted)?.phase == .loaded && (ids.count < 2 || shownSeries(hosted) == "a") }
        return (hosted, reader)
    }

    /// Startet eine Folge, drückt in der Fehleransicht (mit der gescheiterten Folge) und ruft `onDismiss`.
    private func fail(_ hosted: SeriesHosted, started: String, failed: EpisodeNumbering?) async throws {
        let play = try #require(hosted.probe.playEpisode)
        play(started, .automatic)
        let offer = try #require(hosted.probe.otherVersion.offer?())
        offer.choose(.init(episode: failed))
        let id = try #require(hosted.probe.otherVersion.closedByPress)
        let dismiss = try #require(hosted.probe.otherVersion.dismissed)
        dismiss()
        let disappeared = try #require(hosted.probe.otherVersion.disappeared)
        disappeared(id)
    }

    @Test func he9EineWeitereFassungWechseltDirektNurWechselZielIstDieGescheiterteFolge() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open()
            try await fail(hosted, started: "111", failed: EpisodeNumbering(season: 1, episode: 2)) // Autoplay: Folge 2 scheiterte
            await settle { page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.seriesStreamID == "b")
            #expect(page(hosted)?.buttonEpisode == "212", "Ziel ist die gescheiterte Folge 2, nicht die gestartete Folge 1")
            #expect(hosted.probe.opened.count == 1, "nur der Wechsel, kein Start der neuen Seite")
            await hosted.close()
        }
    }

    @Test func zielfolgeFehltInDerZielfassungDannGiltDieNormaleRegel() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open(script: script(bSeasons: [1: 2]))
            try await fail(hosted, started: "111", failed: EpisodeNumbering(season: 2, episode: 2))
            await settle { page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.buttonEpisode == "211", "Staffel 2 gibt es in B nicht: Regel der Zielfassung")
            await hosted.close()
        }
    }

    @Test func filmOhneNummernUebernimmtNichtsUndWechseltTrotzdem() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open()
            try await fail(hosted, started: "111", failed: nil)
            await settle { page(hosted)?.seriesStreamID == "b" && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.seriesStreamID == "b" && page(hosted)?.buttonEpisode != nil)
            await hosted.close()
        }
    }

    @Test func dialogMitMehrerenFassungenNenntNurWeitereUndWechseltAufDieGewaehlte() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open(ids: ["a", "b", "c"])
            try await fail(hosted, started: "111", failed: EpisodeNumbering(season: 2, episode: 3))
            await settle { hosted.probe.otherVersion.dialogs.last?.entries != nil }
            #expect(hosted.probe.otherVersion.dialogs.last?.entries?.map(\.id) == ["b", "c"])
            #expect(shownSeries(hosted) == "a", "noch kein Wechsel")
            let frame = try #require(hosted.probe.otherVersion.dialogs.last)
            frame.choose("c")
            await settle { page(hosted)?.seriesStreamID == "c" && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.buttonEpisode == "323", "auch der Dialogweg trägt die gescheiterte Folge")
            #expect(hosted.probe.opened.count == 1)
            await hosted.close()
        }
    }

    @Test func a5DialogSchliesstBeiKatalogwechsel() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let (hosted, reader) = try await open(ids: ["a", "b", "c"], model: model)
            try await fail(hosted, started: "111", failed: nil)
            await settle { hosted.probe.otherVersion.dialogs.last?.entries != nil }
            let stale = try #require(hosted.probe.otherVersion.dialogs.last)
            let before = hosted.probe.otherVersion.dialogs.count
            provideSeries(reader, ids: ["a", "b"])
            model.noteCatalogChanged()
            await settle()
            #expect(hosted.probe.otherVersion.dialogs.last?.entries == nil)
            #expect(hosted.probe.otherVersion.dialogs.dropFirst(before).allSatisfy { $0.entries == nil })
            stale.choose("c")
            await settle()
            #expect(shownSeries(hosted) == "a", "der alte Knopf wechselt nichts")
            await hosted.close()
        }
    }

    @Test func eineFassungKeinAngebotUndKnopfNimmtBeiSperreAb() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let (hosted, reader) = try await open(model: model)
            let play = try #require(hosted.probe.playEpisode)
            play("111", .automatic)
            #expect(hosted.probe.otherVersion.offer?() != nil)
            provideSeries(reader, ids: ["a"])
            model.noteCatalogChanged()
            await settle { hosted.probe.otherVersion.offer?() == nil }
            #expect(hosted.probe.otherVersion.offer?() == nil, "Alternative gesperrt: Knopf weg")
            await hosted.close()
        }
    }
}
#endif
