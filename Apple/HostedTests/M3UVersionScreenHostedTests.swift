import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Die gehostete M3U-Serienseite mit Fassungswahl, Teil 1** (B-908 P4c-2, Plan §26.8, sinngemäß HS1 bis HS10, HS15): die
/// echte Hülle (`M3USeriesDetailEntry`) mit der echten Seite; Deck-Leser, Folgenliste und Fortschritt sind Nähte. Das Menü
/// ist nicht antippbar: Die Seite meldet Darstellung samt Tipp-Weg und ihre sichtbaren Tatsachen an die Prüfnaht.
@Suite(.serialized) @MainActor struct M3UVersionScreenHostedTests: M3UVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func script(sameAddresses: Bool = false) -> M3ULoadScript {
        let script = M3ULoadScript()
        script.set(episodes("a", seasons: [1: 2, 2: 3], sharedAddresses: sameAddresses), for: dirRef("a"))
        script.set(episodes("b", seasons: [1: 2, 2: 3], sharedAddresses: sameAddresses), for: dirRef("b"))
        script.set(episodes("c", seasons: [1: 2]), for: dirRef("c"))
        return script
    }

    private func opened(
        _ keys: [String] = ["a", "b"], entry: String = "a", script: M3ULoadScript? = nil, model: ParentalControlModel? = nil,
        override: ParentalGateResolveOverride? = nil, access: SeriesAccessCounter? = nil,
        seed: @escaping (ModelContainer) throws -> Void = { _ in }
    // swiftlint:disable:next large_tuple
    ) async throws -> (M3UHosted, DirectoryDeckReader, M3ULoadScript) {
        let reader = DirectoryDeckReader()
        provideDirectory(reader, keys: keys)
        let script = script ?? self.script()
        let hosted = try hostM3U(entry: entry, reader: reader, script: script, model: model, override: override, access: access, seed: seed)
        hosted.probe.recordsOnly = true
        await settle { shownM3U(hosted) == menuID(entry) && page(hosted)?.phase == .loaded }
        return (hosted, reader, script)
    }

    // MARK: - HS1, HS2

    @Test func hs1ToorZuKeinLeserKeinKnopfDieSeiteStehtWieHeute() async throws {
        try await withDebugGate(false) {
            let reader = DirectoryDeckReader()
            provideDirectory(reader, keys: ["a", "b"])
            let hosted = try hostM3U(reader: reader, script: script())
            await settle { page(hosted)?.phase == .loaded }
            #expect(reader.calls.isEmpty, "Tor zu: null Leseraufrufe")
            #expect(page(hosted)?.versionMenuShown == false && page(hosted)?.phase == .loaded, "Die Seite lädt, ohne Knopf")
            await hosted.close()
        }
    }

    @Test func hs2KnopfEtikettenKommenAusDemDeckMitVollerVerzeichnisidentitaet() async throws {
        try await withDebugGate(true) {
            let (hosted, reader, _) = try await opened()
            let presentation = try #require(hosted.probe.frames.last?.presentation)
            #expect(presentation.options.map(\.id) == [menuID("a"), menuID("b")])
            #expect(Set(presentation.options.compactMap(\.subtitle)) == ["DE | Serien", "EN | Serien b"], "Kategorie darunter")
            #expect(reader.calls == ["a"] && page(hosted)?.versionMenuShown == true)
            await hosted.close()
        }
    }

    // MARK: - HS3, HS15

    @Test func hs3NachWahlVonBTragenAlleZieleB() async throws {
        try await withDebugGate(true) {
            let (hosted, reader, script) = try await opened(["a", "b", "c"])
            try pick(hosted, "b")()
            await settle { shownM3U(hosted) == menuID("b") && page(hosted)?.phase == .loaded }
            let facts = try #require(page(hosted))
            #expect(facts.series == dirRef("b"))
            #expect(facts.seedGroupTitle == "EN | Serien b", "Download-Seed: Kategorie von B")
            #expect(facts.favoriteSeriesKey == "b" && facts.favoriteGroupTitle == "EN | Serien b", "Stern")
            #expect(script.calls == ["a", "b"] && reader.calls == ["a", "b"])
            await hosted.close()
        }
    }

    @Test func hs15DieGewechselteSeiteGleichtDerDirektGeoeffnetenSeiteB() async throws {
        try await withDebugGate(true) {
            let (switched, _, _) = try await opened()
            try pick(switched, "b")()
            await settle { shownM3U(switched) == menuID("b") && page(switched)?.phase == .loaded }
            let (direct, _, _) = try await opened(entry: "b")
            #expect(page(switched)?.series == page(direct)?.series)
            #expect(page(switched)?.visibleEpisodes == page(direct)?.visibleEpisodes)
            #expect(page(switched)?.buttonEpisode == page(direct)?.buttonEpisode)
            await switched.close()
            await direct.close()
        }
    }

    // MARK: - HS4: Fortschritt je Stream-Adresse

    @Test(arguments: [false, true])
    func hs4BZeigtNurEigenenFortschrittBeiVerschiedenenUndIdentischenAdressen(shared: Bool) async throws {
        try await withDebugGate(true) {
            let reader = DirectoryDeckReader()
            provideDirectory(reader, keys: ["a", "b"])
            let hosted = try hostM3U(reader: reader, script: script(sameAddresses: shared), seed: { container in
                // Teilstand der Folge 1 der Staffel 2 von A (bei gleichen Adressen dieselbe Adresse in B).
                try progressRow(container, address: shared ? "s2e1" : "a-2-1")
            })
            hosted.probe.recordsOnly = true
            await settle { shownM3U(hosted) == menuID("a") && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.buttonAction == .resume, "A fortsetzt seine eigene Folge")
            try pick(hosted, "b")()
            await settle { shownM3U(hosted) == menuID("b") && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.buttonAction == (shared ? .resume : .play), "Fortschritt hängt an der Stream-Adresse")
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
            let reader = DirectoryDeckReader()
            provideDirectory(reader, keys: ["a", "b"])
            reader.holdNext(1)
            let hosted = try hostM3U(reader: reader, script: script(), model: model)
            await settle { reader.calls.count == 1 }
            provideDirectory(reader, keys: ["a", "c"])
            model.noteCatalogChanged()
            await settle { hosted.probe.frames.last?.presentation?.options.map(\.id) == [menuID("a"), menuID("c")] }
            reader.release()
            await settle()
            #expect(hosted.probe.frames.last?.presentation?.options.map(\.id) == [menuID("a"), menuID("c")])
            await hosted.close()
        }
    }

    @Test func hs8UndHs9LeserWirftOderEinstiegAusgeschlossenKeinKnopf() async throws {
        try await withDebugGate(true) {
            let failing = DirectoryDeckReader()
            provideDirectory(failing, keys: ["a", "b"])
            failing.fail(true)
            let one = try hostM3U(reader: failing, script: script())
            await settle { page(one)?.phase == .loaded }
            await settle()
            #expect(page(one)?.versionMenuShown != true && page(one)?.phase == .loaded)
            await one.close()
            for result in [SeriesDirectoryDeckResult.entryExcluded, .ungrouped] {
                let reader = DirectoryDeckReader()
                reader.set(result, for: dirRef("a"))
                let hosted = try hostM3U(reader: reader, script: script())
                await settle { page(hosted)?.phase == .loaded }
                await settle()
                #expect(page(hosted)?.versionMenuShown != true)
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
            #expect(shownKey(hosted) == "a", "Das alte Menü wechselt nicht")
            reader.release()
            await hosted.close()
        }
    }
}
#endif
