import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-903: die ★-Favoriten einer Live-Gruppe folgen derselben Ordnung wie die Seite
/// (`liveGroupFavorites`).
@Suite struct LiveChannelFavoritesOrderTests {
    private typealias Fixture = LiveOrderFixture

    private func makeFixture() throws -> Fixture { try Fixture.make() }

    private func live(_ id: String, _ name: String, _ number: Int? = nil, group: String? = "G") -> CachedChannelDTO {
        liveDTO(id, name, number, group: group)
    }

    private func page(_ fixture: Fixture, _ order: LiveChannelSortOrder) async throws -> [CachedChannelSnapshot] {
        try await fixture.repo.liveChannelPage(
            sourceID: fixture.sourceID, groupTitle: "G", order: order, limit: 100, offset: 0
        )
    }

    private func favorite(_ fixture: Fixture, _ ids: [String]) throws {
        let context = ModelContext(fixture.container)
        for id in ids {
            context.insert(FavoriteChannel(channelStreamID: id, sourceID: fixture.sourceID, kind: .live))
        }
        try context.save()
    }

    @Test func liveFavoritenFolgenDerselbenOrdnungWieDieSeite() async throws {
        let fixture = try makeFixture()
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, [
            live("1", "Zeta"), live("2", "Alpha"), live("3", "Mitte"), live("4", "Beta"), live("5", "Omega")
        ])
        try favorite(fixture, ["5", "1", "3"])
        for order in LiveChannelSortOrder.allCases {
            let favoriten = try await fixture.repo.liveGroupFavorites(
                sourceID: fixture.sourceID, groupTitle: "G", order: order, locks: .off
            ).map(\.streamID)
            let seite = try await page(fixture, order).map(\.streamID).filter { ["5", "1", "3"].contains($0) }
            #expect(favoriten == seite, "\(order)")
            #expect(favoriten.count == 3)
        }
    }

    @Test func liveFavoritenFaltenLeerenGruppentitel() async throws {
        let fixture = try makeFixture()
        let context = ModelContext(fixture.container)
        for (id, name, group) in [("1", "Zeta", String?.none), ("2", "Alpha", ""), ("3", "Mitte", "G")] {
            context.insert(CachedChannel(
                streamID: id, name: name, groupTitle: group, kind: .live, sourceID: fixture.sourceID
            ))
        }
        try context.save()
        try favorite(fixture, ["1", "2", "3"])
        let ohneGruppe = try await fixture.repo.liveGroupFavorites(
            sourceID: fixture.sourceID, groupTitle: "", order: .nameAsc, locks: .off
        )
        #expect(ohneGruppe.map(\.name) == ["Alpha", "Zeta"])
        let nilTitel = try await fixture.repo.liveGroupFavorites(
            sourceID: fixture.sourceID, groupTitle: nil, order: .nameAsc, locks: .off
        )
        #expect(nilTitel.map(\.name) == ["Alpha", "Zeta"])
    }

    @Test func liveFavoritenAusAndererGruppeOderGenerationFehlen() async throws {
        let fixture = try makeFixture()
        let active = UUID()
        let context = ModelContext(fixture.container)
        let meta = CachedSourceMeta(sourceID: fixture.sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(active, for: .live)
        context.insert(meta)
        for (id, name, group, generation) in [
            ("1", "Hier", "G", UUID?.some(active)), ("2", "Andere Gruppe", "H", UUID?.some(active)),
            ("3", "Alte Generation", "G", UUID?.none)
        ] {
            context.insert(CachedChannel(
                streamID: id, name: name, groupTitle: group, kind: .live, sourceID: fixture.sourceID,
                generation: generation
            ))
        }
        try context.save()
        try favorite(fixture, ["1", "2", "3"])
        let favoriten = try await fixture.repo.liveGroupFavorites(
            sourceID: fixture.sourceID, groupTitle: "G", order: .playlist, locks: .off
        )
        #expect(favoriten.map(\.name) == ["Hier"])
    }

    @Test func gesperrteFavoritenFehlenAuchSortiert() async throws {
        let fixture = try makeFixture()
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, [
            live("1", "Zeta", group: "G"), live("2", "Alpha", group: "G"), live("3", "Mitte", group: "G"),
            // Dieselbe Kennung wie „Zeta" in einer gesperrten Gruppe: der Favorit fehlt insgesamt.
            live("1", "Zeta", group: "Privat")
        ])
        try favorite(fixture, ["1", "2", "3"])
        let privat = HiddenGroupKey(sourceID: fixture.sourceID, kind: .live, groupTitle: "Privat")
        let einzeln = LockedChannelKey(sourceID: fixture.sourceID, kind: .live, streamID: "3")
        let locks = ContentLockSnapshot.enforced(
            ContentLockList(lockedGroups: [privat], lockedChannels: [einzeln])!
        )
        for order in LiveChannelSortOrder.allCases {
            let favoriten = try await fixture.repo.liveGroupFavorites(
                sourceID: fixture.sourceID, groupTitle: "G", order: order, locks: locks
            )
            #expect(favoriten.map(\.name) == ["Alpha"], "\(order)")
        }
        let gesperrteGruppe = try await fixture.repo.liveGroupFavorites(
            sourceID: fixture.sourceID, groupTitle: "Privat", order: .nameAsc, locks: locks
        )
        #expect(gesperrteGruppe.isEmpty)
        let alles = try await fixture.repo.liveGroupFavorites(
            sourceID: fixture.sourceID, groupTitle: "G", order: .nameAsc, locks: .lockEverything
        )
        #expect(alles.isEmpty)
    }

    @Test func doppelteFavoritenZeilenInDerGruppeErscheinenEinmal() async throws {
        let fixture = try makeFixture()
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, [
            live("1", "Zeta"), live("1", "Zeta"), live("2", "Alpha")
        ])
        try favorite(fixture, ["1", "2"])
        let favoriten = try await fixture.repo.liveGroupFavorites(
            sourceID: fixture.sourceID, groupTitle: "G", order: .nameAsc, locks: .off
        )
        #expect(favoriten.map(\.name) == ["Alpha", "Zeta"])
    }

    /// Dubletten derselben Kennung zählen gegen das Lesefenster, dürfen aber keine
    /// eindeutige Kennung verdrängen. 500 verschiedene Favoriten plus eine früh einsortierte Dublette
    /// liefern alle 500 Kennungen — in jeder Ordnung.
    @Test func dublettenVerdraengenAmDeckelKeinenEindeutigenFavoriten() async throws {
        let fixture = try makeFixture()
        let ids = (0..<500).map { String(format: "f%03d", $0) }
        var rows = ids.map { live($0, "Sender \($0)") }
        rows.insert(live("f499", "AAA Dublette"), at: 0)
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, rows)
        try favorite(fixture, ids)
        for order in LiveChannelSortOrder.allCases {
            let favoriten = try await fixture.repo.liveGroupFavorites(
                sourceID: fixture.sourceID, groupTitle: "G", order: order, locks: .off
            ).map(\.streamID)
            #expect(favoriten.count == 500, "\(order)")
            #expect(Set(favoriten) == Set(ids), "\(order)")
        }
    }

    /// Viele Dubletten je Kennung (mehr als ein Lesefenster) ergeben je Kennung
    /// genau eine Zeile, und zwar die, die auch in der Seite vorn steht.
    @Test func vieleDublettenUeberMehrereFensterErgebenJeKennungDieBesteZeile() async throws {
        let fixture = try makeFixture()
        var rows: [CachedChannelDTO] = []
        for id in ["a", "b", "c"] {
            rows += (0..<300).map { live(id, "Sender \(id) \(String(format: "%03d", $0))") }
        }
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, rows)
        try favorite(fixture, ["a", "b", "c"])
        for order in LiveChannelSortOrder.allCases {
            let favoriten = try await fixture.repo.liveGroupFavorites(
                sourceID: fixture.sourceID, groupTitle: "G", order: order, locks: .off
            )
            var gesehen = Set<String>()
            let erwartet = try await fixture.repo.liveChannelPage(
                sourceID: fixture.sourceID, groupTitle: "G", order: order, limit: 1000, offset: 0
            ).filter { gesehen.insert($0.streamID).inserted }
            #expect(favoriten.map(\.streamID) == erwartet.map(\.streamID), "\(order)")
            #expect(favoriten.map(\.name) == erwartet.map(\.name), "\(order)")
        }
    }
}
