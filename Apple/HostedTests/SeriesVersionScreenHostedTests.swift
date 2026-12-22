import Foundation
import SwiftUI
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Die gehostete Xtream-Serienseite mit Fassungswahl, Teil 1** (B-908 P4c-1, Plan §26.8): HS1 bis HS10 und HS15. Die echte
/// Hülle (`SeriesDetailEntry`) mit der echten Seite; Deck-Leser, Folgenliste und Fortschritt sind Nähte. Das Menü ist nicht
/// antippbar: Die Seite meldet Darstellung samt Tipp-Weg und ihre sichtbaren Tatsachen an die Prüfnaht.
@Suite(.serialized) @MainActor struct SeriesVersionScreenHostedTests: SeriesVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .xtream, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func script(sameIDs: Bool = false) -> SeriesLoadScript {
        let script = SeriesLoadScript()
        script.set(seriesInfo(base: 100, seasons: [1: 2, 2: 3]), for: "a")
        script.set(seriesInfo(base: sameIDs ? 100 : 200, seasons: [1: 2, 2: 3]), for: "b")
        script.set(seriesInfo(base: 300, seasons: [1: 2]), for: "c")
        return script
    }

    private func opened(
        _ ids: [String] = ["a", "b"], entry: String = "a", script: SeriesLoadScript? = nil,
        model: ParentalControlModel? = nil, override: ParentalGateResolveOverride? = nil, preferred: String? = nil,
        access: SeriesAccessCounter? = nil, size: DynamicTypeSize = .large
    // swiftlint:disable:next large_tuple
    ) async throws -> (SeriesHosted, DetailVersionDeckReader, SeriesLoadScript) {
        let reader = DetailVersionDeckReader()
        provideSeries(reader, ids: ids)
        let script = script ?? self.script()
        let hosted = try hostSeries(
            entry: entry, reader: reader, script: script, model: model, override: override, preferred: preferred,
            access: access, size: size
        )
        probeRecords(hosted)
        await settle { shownSeries(hosted) == entry && page(hosted)?.phase == .loaded }
        return (hosted, reader, script)
    }

    private func probeRecords(_ hosted: SeriesHosted) { hosted.probe.recordsOnly = true }

    // MARK: - HS1, HS2

    @Test func hs1ToorZuKeinLeserKeinKnopfDieSeiteStehtWieHeute() async throws {
        try await withDebugGate(false) {
            let reader = DetailVersionDeckReader()
            provideSeries(reader, ids: ["a", "b"])
            let hosted = try hostSeries(reader: reader, script: script())
            await settle { page(hosted)?.phase == .loaded }
            #expect(reader.calls.isEmpty, "Tor zu: null Leseraufrufe")
            #expect(!versionShown(hosted))
            #expect(page(hosted)?.buttonEpisode != nil, "Die Seite lädt und zeigt ihre Folgen")
            await hosted.close()
        }
    }

    @Test func hs2KnopfEtikettenUndAnsageKommenAusDemDeck() async throws {
        try await withDebugGate(true) {
            let (hosted, reader, _) = try await opened()
            #expect(versionShown(hosted))
            let presentation = try #require(hosted.probe.frames.last?.presentation)
            #expect(presentation.options.map(\.id) == ["a", "b"])
            #expect(presentation.options.first?.subtitle == "DE | Serien" || presentation.options.first?.title.isEmpty == false)
            #expect(reader.calls == ["a"])
            await hosted.close()
        }
    }

    // MARK: - HS3, HS15

    @Test func hs3NachWahlVonBTragenAlleZieleB() async throws {
        try await withDebugGate(true) {
            let (hosted, reader, script) = try await opened(["a", "b", "c"])
            try pick(hosted, "b")()
            await settle { shownSeries(hosted) == "b" && page(hosted)?.phase == .loaded }
            let facts = try #require(page(hosted))
            #expect(facts.seriesStreamID == "b" && facts.groupTitle == "EN | Series b")
            #expect(facts.playParent == "b" && facts.autoplayParents == ["b"], "Elternserie von Abspielen und Autoplay")
            #expect(facts.seedParent == "b" && facts.seedGroupTitle == "EN | Series b", "Download-Seed: Elternserie, Kategorie")
            #expect(facts.favoriteStreamID == "b", "Stern")
            #expect(script.calls == ["a", "b"] && reader.calls == ["a", "b"])
            await hosted.close()
        }
    }

    @Test func hs15DieGewechselteSeiteGleichtDerDirektGeoeffnetenSeiteB() async throws {
        try await withDebugGate(true) {
            let (switched, _, _) = try await opened()
            try pick(switched, "b")()
            await settle { shownSeries(switched) == "b" && page(switched)?.phase == .loaded }
            let (direct, _, _) = try await opened(entry: "b")
            // Ohne Übernahme-Unterschied (A hatte keine Staffel gewählt, die der Knopf nicht ohnehin zeigt) gleiche Seite.
            #expect(page(switched)?.seriesStreamID == page(direct)?.seriesStreamID)
            #expect(page(switched)?.groupTitle == page(direct)?.groupTitle)
            #expect(page(switched)?.visibleEpisodes == page(direct)?.visibleEpisodes)
            #expect(page(switched)?.buttonEpisode == page(direct)?.buttonEpisode)
            await switched.close()
            await direct.close()
        }
    }

    // MARK: - HS4

    @Test(arguments: [false, true])
    func hs4BZeigtNurEigenenFortschrittBeiVerschiedenenUndIdentischenKennungen(sameIDs: Bool) async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provideSeries(reader, ids: ["a", "b"])
            let hosted = try hostSeries(reader: reader, script: script(sameIDs: sameIDs), seed: { container, _ in
                // Teilstand der Folge 121 (Staffel 2, Folge 1) der Fassung A.
                try progressRow(container, stream: 121)
            })
            hosted.probe.recordsOnly = true
            await settle { shownSeries(hosted) == "a" && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.buttonAction == .resume, "A fortsetzt seine eigene Folge")
            try pick(hosted, "b")()
            await settle { shownSeries(hosted) == "b" && page(hosted)?.phase == .loaded }
            if sameIDs {
                #expect(page(hosted)?.buttonAction == .resume, "gleiche Kennungen teilen den Fortschritt (Quelle, Art, Kennung)")
            } else {
                #expect(page(hosted)?.buttonAction == .play, "verschiedene Kennungen: kein Stand von A in B")
            }
            await hosted.close()
        }
    }

    // MARK: - HS5 bis HS10

    @Test func hs5SperrzaehlerSteigtBeiAngehaltenemLeserKnopfIstSofortWeg() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true)
            await model.load()
            let (hosted, reader, _) = try await opened(model: model)
            reader.holdNext(10)
            _ = await model.setUpPINForVersionTests("1234")
            await settle { hosted.probe.frames.last?.presentation == nil }
            #expect(hosted.probe.frames.last?.presentation == nil)
            reader.release()
            await hosted.close()
        }
    }

    @Test func hs6KatalogzaehlerOhneSperreStartetEinenNeuenLauf() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false)
            let (hosted, reader, _) = try await opened(model: model)
            model.noteCatalogChanged()
            await settle { reader.calls.count >= 2 }
            #expect(reader.calls == ["a", "a"])
            await hosted.close()
        }
    }

    @Test func hs7VertauschteAntwortenDerAelterenLaufUeberschreibtNichts() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false)
            let reader = DetailVersionDeckReader()
            provideSeries(reader, ids: ["a", "b"])
            reader.holdNext(1)
            let hosted = try hostSeries(reader: reader, script: script(), model: model)
            await settle { reader.calls.count == 1 }
            provideSeries(reader, ids: ["a", "c"])
            model.noteCatalogChanged()
            await settle { hosted.probe.frames.last?.presentation?.options.map(\.id) == ["a", "c"] }
            reader.release()
            await settle()
            #expect(hosted.probe.frames.last?.presentation?.options.map(\.id) == ["a", "c"])
            await hosted.close()
        }
    }

    @Test func hs8UndHs9LeserWirftOderEinstiegAusgeschlossenKeinKnopf() async throws {
        try await withDebugGate(true) {
            let failing = DetailVersionDeckReader()
            provideSeries(failing, ids: ["a", "b"])
            failing.fail(true)
            let one = try hostSeries(reader: failing, script: script())
            await settle { page(one)?.phase == .loaded }
            await settle()
            #expect(!versionShown(one) && page(one)?.phase == .loaded)
            await one.close()
            for result in [TitleVersionDeckResult.entryExcluded, .ungrouped] {
                let reader = DetailVersionDeckReader()
                reader.set(result, for: "a")
                let hosted = try hostSeries(reader: reader, script: script())
                await settle { page(hosted)?.phase == .loaded }
                await settle()
                #expect(!versionShown(hosted))
                await hosted.close()
            }
        }
    }

    @Test func hs10TippAusVeraltetemMenuNachKatalogwechselWechseltNicht() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false)
            let (hosted, reader, _) = try await opened(model: model)
            let stale = try pick(hosted, "b")
            model.noteCatalogChanged()
            reader.holdNext(1)
            await settle { reader.calls.count >= 2 }
            stale()
            await settle()
            #expect(shownSeries(hosted) != "b" && page(hosted)?.seriesStreamID == "a", "Das alte Menü wechselt nicht")
            reader.release()
            await hosted.close()
        }
    }
}
#endif
