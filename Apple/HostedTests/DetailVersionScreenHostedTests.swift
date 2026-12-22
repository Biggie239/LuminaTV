import Foundation
import SwiftUI
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Die gehostete Filmseite mit Fassungswahl, Teil 1** (B-908 P4a-2, Plan §24.5): H1 bis H9. Die echte Hülle (`MovieDetailEntry`) mit der echten Seite; der Deck-Leser ist eine Naht. Das Lese-Tor öffnet hier nur der Debug-Öffner (die gehostete Ansicht erbt keinen `@TaskLocal`). Das Menü ist nicht antippbar: Die Seite meldet ihre Darstellungen samt Tipp-Weg an die Prüfnaht (`DetailVersionProbe`).
@Suite(.serialized) @MainActor struct DetailVersionScreenHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    // MARK: - H1, H2: Tor, Knopf, Etiketten

    @Test func h1ToorZuKeinLeserNullAufrufeKeinKnopf() async throws {
        try await withDebugGate(false) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            // Betriebsart an erzwungen, Tor zu: `begin` läuft, gelesen wird nie.
            let hosted = try host(reader: reader)
            await settle()
            #expect(reader.calls.isEmpty, "Gate zu ergibt null Leseraufrufe")
            #expect(!versionShown(hosted))
            #expect(hosted.sink.frames["detail.actions"] != nil, "Die Seite steht wie heute")
            await hosted.close()
        }
    }

    @Test func h2KnopfEtikettenUndAnsageKommenAusDemDeck() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader)
            await settle { versionShown(hosted) }
            #expect(versionShown(hosted), "Der Menüknopf steht im Kopf")
            let presentation = try #require(hosted.probe.frames.last?.presentation)
            #expect(presentation.options.count == 2)
            #expect(!presentation.activeTitle.isEmpty)
            #expect(presentation.options.first?.id == "a", "Der Einstieg steht zuerst")
            #expect(reader.calls == ["a"])
            await hosted.close()
        }
    }

    // MARK: - H3, H4, H15: Wahl ersetzt die Seite

    @Test func h3NachWahlVonBTraegtDieSeiteB() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b", "c"])
            let hosted = try host(reader: reader)
            await settle { shownID(hosted) == "a" }
            let (pick, choose) = try #require(choice(hosted, "b"))
            choose(pick)
            await settle { shownID(hosted) == "b" }
            #expect(reader.calls == ["a", "b"], "Die neue Seite liest das Deck ihres eigenen Ziels")
            let presentation = try #require(hosted.probe.frames.last?.presentation)
            #expect(presentation.options.map(\.id) == ["a", "b", "c"], "Reihenfolge bleibt über den Wechsel stabil")
            // H4: frischer Zustand — die Seite B ist neu aufgebaut (Fach beginnt bei Lauf 1, Besuch 1).
            #expect(presentation.token.run == 1 && presentation.token.visit == 1)
            await hosted.close()
        }
    }

    @Test func h15DieGewechselteSeiteGleichtDerDirektGeoeffnetenSeiteB() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let switched = try host(reader: reader)
            await settle { shownID(switched) == "a" }
            let (pick, choose) = try #require(choice(switched, "b"))
            choose(pick)
            await settle { shownID(switched) == "b" }
            let direct = try host(reader: reader, entry: "b")
            await settle { shownID(direct) == "b" }
            #expect(shownID(direct) == shownID(switched))
            #expect(direct.probe.frames.last?.presentation?.token.run == switched.probe.frames.last?.presentation?.token.run)
            await switched.close()
            await direct.close()
        }
    }

    // MARK: - H5, H6, H7: Stempel, Katalog, vertauschte Antworten

    @Test func h5SperrzaehlerSteigtBeiAngehaltenemLeserKnopfIstSofortWeg() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true)
            await model.load()
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader, model: model)
            await settle { versionShown(hosted) }
            #expect(versionShown(hosted))
            // Alle folgenden Läufe bleiben angehalten (die PIN-Einrichtung hebt den Zähler mehrfach).
            reader.holdNext(10)
            let before = model.revision
            _ = await model.setUpPINForVersionTests("1234")
            #expect(model.revision > before, "Der Sperrzähler steigt")
            await settle { hosted.probe.frames.last?.presentation == nil }
            #expect(hosted.probe.frames.last?.presentation == nil, "Das alte Deck gilt unter dem neuen Stempel nicht")
            #expect(reader.calls.count >= 2, "Neuer Lauf durch den Zähler im Stempel")
            reader.release()
            await hosted.close()
        }
    }

    @Test func h6KatalogzaehlerOhneSperreStartetEinenNeuenLauf() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false)
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader, model: model)
            await settle { shownID(hosted) == "a" }
            model.noteCatalogChanged()
            await settle { reader.calls.count >= 2 }
            #expect(reader.calls == ["a", "a"], "auch ohne greifende Sperre")
            await settle { shownID(hosted) == "a" && hosted.probe.frames.last?.presentation?.token.run == 2 }
            #expect(hosted.probe.frames.last?.presentation?.token.run == 2)
            await hosted.close()
        }
    }

    @Test func h7VertauschteAntwortenDerAelterenLaufUeberschreibtNichts() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false)
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            reader.holdNext(1)
            let hosted = try host(reader: reader, model: model)
            await settle { reader.calls.count == 1 }
            provide(reader, ids: ["a", "c"])
            model.noteCatalogChanged()
            await settle { hosted.probe.frames.last?.presentation?.options.map(\.id) == ["a", "c"] }
            #expect(hosted.probe.frames.last?.presentation?.options.map(\.id) == ["a", "c"])
            reader.release()
            await settle()
            #expect(hosted.probe.frames.last?.presentation?.options.map(\.id) == ["a", "c"], "der ältere Erfolg wird verworfen")
            await hosted.close()
        }
    }

    // MARK: - H8, H9: kein Deck

    @Test func h8LeserWirftKeinKnopf() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            reader.fail(true)
            let hosted = try host(reader: reader)
            await settle { !reader.calls.isEmpty }
            await settle()
            #expect(!reader.calls.isEmpty)
            #expect(!versionShown(hosted))
            #expect(hosted.sink.frames["detail.actions"] != nil)
            await hosted.close()
        }
    }

    @Test func h9EntryExcludedUndUngroupedGebenKeinenKnopf() async throws {
        try await withDebugGate(true) {
            for result in [TitleVersionDeckResult.entryExcluded, .ungrouped] {
                let reader = DetailVersionDeckReader()
                reader.set(result, for: "a")
                let hosted = try host(reader: reader)
                await settle { !reader.calls.isEmpty }
                await settle()
                #expect(!versionShown(hosted))
                #expect(hosted.sink.frames["detail.actions"] != nil)
                await hosted.close()
            }
        }
    }
}
#endif
