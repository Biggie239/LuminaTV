import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P4e-1 (Plan §28.8 HM1, HM2, HM6): „Merken bei Wahl“ (S-M1). Die Naht `VersionRemember` fängt den Aufruf ab; der
/// Schreiber selbst ist in den Paket-Tests belegt (M1 bis M3, A4).
@Suite(.serialized) @MainActor struct VersionRememberingHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    /// Hält die abgefangenen Aufrufe (Scope, Anker).
    @MainActor final class Catch {
        struct Call {
            let scope: TitleVersionLookup.Scope
            let anchor: FavoriteAnchor
            let gate: TitleGroupingReadGate.Snapshot
        }
        var calls: [Call] = []
        var seam: VersionRemember {
            { [self] _, scope, anchor, _, gate in calls.append(Call(scope: scope, anchor: anchor, gate: gate)) }
        }
    }

    @Test func hm1WahlMerktScopeUndAnkerGenauEinmal() async throws {
        try await withDebugGate(true) {
            let caught = Catch()
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader, remember: caught.seam)
            await settle { shownID(hosted) == "a" }
            let (pick, menu) = try #require(choice(hosted, "b"))
            menu(pick)
            await settle { shownID(hosted) == "b" }
            #expect(caught.calls.count == 1)
            let call = try #require(caught.calls.first)
            #expect(call.scope == TitleVersionLookup.Scope(sourceID: sourceSnapshot.id, kind: .vod, titleKey: "t:1"))
            #expect(call.anchor == .stream("b") && call.gate.isOpen)
            await hosted.close()
        }
    }

    @Test func hm2VeralteterTippMerktNichts() async throws {
        try await withDebugGate(true) {
            let caught = Catch()
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            let hosted = try host(reader: reader, model: model, remember: caught.seam)
            await settle { shownID(hosted) == "a" }
            let (pick, stale) = try #require(choice(hosted, "b"))
            model.noteCatalogChanged() // Stempel ändert sich vor dem Tipp; die Ersatz-Task läuft noch nicht
            stale(pick)
            await settle()
            #expect(caught.calls.isEmpty, "der abgelehnte Tipp (S2) merkt nichts")
            #expect(shownID(hosted) == "a")
            await hosted.close()
        }
    }

    @Test func hm6EineFassungOderToreZuMerktNichts() async throws {
        let caught = Catch()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        func deck(_ ids: [String]) -> TitleVersionDeck {
            TitleVersionDeck(
                entry: .film(sourceID: sourceSnapshot.id, streamID: ids[0]),
                scope: .init(sourceID: sourceSnapshot.id, kind: .vod, titleKey: "t:1"), generation: nil,
                versions: ids.map(row)
            )
        }
        try await withDebugGate(true) {
            VersionRemembering.afterChoice(caught.seam, container: container, deck: deck(["a"]), chosen: row("a"))
            #expect(caught.calls.isEmpty, "M4: nur mit mehr als einer freien Fassung")
            VersionRemembering.afterChoice(caught.seam, container: container, deck: deck(["a", "b"]), chosen: row("b"))
            #expect(caught.calls.count == 1)
        }
        try await withDebugGate(false) {
            VersionRemembering.afterChoice(caught.seam, container: container, deck: deck(["a", "b"]), chosen: row("b"))
            #expect(caught.calls.count == 1, "Tor zu: kein Aufruf")
        }
    }
}
#endif
