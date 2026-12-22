import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-903: die Live-Seite in den drei Ordnungen — Anbieter-Reihenfolge, A–Z, Z–A — und die ★-Favoriten
/// einer Gruppe, die derselben Ordnung folgen.
struct LiveOrderFixture {
    let container: ModelContainer
    let repo: ChannelCacheRepository
    let sourceID: UUID

    static func make() throws -> LiveOrderFixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .m3uURL, in: container)
        return LiveOrderFixture(
            container: container, repo: ChannelCacheRepository.make(modelContainer: container), sourceID: sourceID
        )
    }
}

func liveDTO(_ id: String, _ name: String, _ number: Int? = nil, group: String? = "G") -> CachedChannelDTO {
    CachedChannelDTO(streamID: id, name: name, groupTitle: group, kind: .live, channelNumber: number)
}

@Suite struct LiveChannelPageOrderTests {
    private typealias Fixture = LiveOrderFixture

    private func makeFixture() throws -> Fixture { try Fixture.make() }

    private func live(_ id: String, _ name: String, _ number: Int? = nil, group: String? = "G") -> CachedChannelDTO {
        liveDTO(id, name, number, group: group)
    }

    private func page(
        _ fixture: Fixture, _ order: LiveChannelSortOrder, group: String? = "G", limit: Int = 100,
        offset: Int = 0
    ) async throws -> [CachedChannelSnapshot] {
        try await fixture.repo.liveChannelPage(
            sourceID: fixture.sourceID, groupTitle: group, order: order, limit: limit, offset: offset
        )
    }

    private func names(
        _ fixture: Fixture, _ order: LiveChannelSortOrder, group: String? = "G"
    ) async throws -> [String] {
        try await page(fixture, order, group: group).map(\.name)
    }

    // MARK: Reihenfolgen

    @Test func anbieterReihenfolgeFolgtDerPlaylistNichtDemAlphabet() async throws {
        let fixture = try makeFixture()
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, [
            live("1", "Zeta"), live("2", "Alpha"), live("3", "Mitte")
        ])
        #expect(try await names(fixture, .playlist) == ["Zeta", "Alpha", "Mitte"])
    }

    /// Gleiche Namen bei gleicher Position (Altbestand) dürfen nicht je Fenster
    /// anders stehen — der Zap-Controller ordnet den Sender allein über den Versatz zu. Jede Ordnung
    /// endet deshalb auf `importOrder` und `streamID`; Fenster jeder Länge und jedes Versatzes
    /// ergeben dieselbe Kennungsfolge, und Z–A ist exakt die Umkehrung von A–Z.
    @Test func gleicheNamenSindInJederOrdnungUndJedemFensterEindeutig() async throws {
        let fixture = try makeFixture()
        let context = ModelContext(fixture.container)
        let zeilen: [(String, String)] = [
            ("s4", "Sport"), ("a1", "Arte"), ("s2", "Sport"), ("s9", "Sport"), ("z1", "Zeta"), ("s1", "Sport")
        ]
        for (id, name) in zeilen {
            context.insert(CachedChannel(
                streamID: id, name: name, groupTitle: "G", kind: .live, sourceID: fixture.sourceID, importOrder: 0
            ))
        }
        try context.save()
        var folgen: [LiveChannelSortOrder: [String]] = [:]
        for order in LiveChannelSortOrder.allCases {
            let ganz = try await page(fixture, order).map(\.streamID)
            #expect(ganz.count == zeilen.count)
            for laenge in [1, 2, 4] {
                var stueckweise: [String] = []
                var versatz = 0
                while versatz < zeilen.count {
                    stueckweise += try await page(fixture, order, limit: laenge, offset: versatz).map(\.streamID)
                    versatz += laenge
                }
                #expect(stueckweise == ganz, "\(order), Fenster \(laenge)")
            }
            // Ein Zap-artiges Fenster mitten in der Gruppe trifft genau dieselben Kennungen.
            #expect(try await page(fixture, order, limit: 3, offset: 2).map(\.streamID) == Array(ganz[2..<5]))
            folgen[order] = ganz
        }
        #expect(folgen[.nameAsc] == ["a1", "s1", "s2", "s4", "s9", "z1"])
        #expect(folgen[.nameDesc] == folgen[.nameAsc].map { Array($0.reversed()) })
    }

    /// Altbestand vor `importOrder` trägt überall 0. SQLite ordnet solche Gleichstände NICHT in
    /// Einfügereihenfolge, sondern je Fenster beliebig (gemessen B-903: Zeta, Alpha, Mitte, Beta,
    /// Omega kam in 2er-Seiten als Omega, Mitte, Zeta, Alpha, Beta zurück). Der Name als zweiter
    /// Schlüssel macht den Altbestand alphabetisch und für jedes Fenster gleich — Liste und
    /// Zap-Fenster laufen damit nicht auseinander.
    @Test func anbieterReihenfolgeBeiAltbestandOhneImportOrderIstFensterstabil() async throws {
        let fixture = try makeFixture()
        let context = ModelContext(fixture.container)
        for (id, name) in [("1", "Zeta"), ("2", "Alpha"), ("3", "Mitte"), ("4", "Beta"), ("5", "Omega")] {
            context.insert(CachedChannel(
                streamID: id, name: name, groupTitle: "G", kind: .live, sourceID: fixture.sourceID,
                importOrder: 0
            ))
        }
        try context.save()
        let erwartet = ["Alpha", "Beta", "Mitte", "Omega", "Zeta"]
        #expect(try await names(fixture, .playlist) == erwartet)
        var seiten: [String] = []
        for offset in [0, 2, 4] {
            seiten += try await page(fixture, .playlist, limit: 2, offset: offset).map(\.name)
        }
        #expect(seiten == erwartet)
    }

    @Test func aBisZIstLocaleBewusst() async throws {
        let fixture = try makeFixture()
        let namen = ["Zeta", "BBC", "Ärzte TV", "arte", "Sender 10", "Sender 9", "bayern"]
        try await fixture.repo.replaceChannels(
            sourceID: fixture.sourceID, namen.enumerated().map { live("\($0.offset)", $0.element) }
        )
        let erwartet = namen.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let ergebnis = try await names(fixture, .nameAsc)
        #expect(ergebnis == erwartet)
        // Ärzte TV und arte stehen vor BBC, Groß/Klein ist egal, Zahlen sortieren natürlich.
        let position = { (name: String) in ergebnis.firstIndex(of: name) ?? -1 }
        #expect(position("Ärzte TV") < position("BBC") && position("arte") < position("BBC"))
        #expect(position("Sender 9") < position("Sender 10"))
    }

    @Test func zBisAIstExaktDieUmkehrungVonABisZ() async throws {
        let fixture = try makeFixture()
        let namen = ["Zeta", "BBC", "Ärzte TV", "arte", "Sender 10", "Sender 9", "bayern", "Mitte"]
        try await fixture.repo.replaceChannels(
            sourceID: fixture.sourceID, namen.enumerated().map { live("\($0.offset)", $0.element) }
        )
        let aufsteigend = try await names(fixture, .nameAsc)
        let absteigend = try await names(fixture, .nameDesc)
        #expect(absteigend == aufsteigend.reversed())
        #expect(Set(aufsteigend).count == namen.count)
    }

    @Test func seitenSindInAllenDreiOrdnungenStabil() async throws {
        let fixture = try makeFixture()
        // Eindeutige Namen, dazu Nummern, die die Anbieter-Reihenfolge durchmischen.
        let namen = (0..<23).map { "Sender \(($0 * 7) % 23)" }
        try await fixture.repo.replaceChannels(
            sourceID: fixture.sourceID, namen.enumerated().map { live("\($0.offset)", $0.element) }
        )
        for order in LiveChannelSortOrder.allCases {
            let ganz = try await page(fixture, order).map(\.streamID)
            var seiten: [String] = []
            for offset in stride(from: 0, to: 23, by: 5) {
                seiten += try await page(fixture, order, limit: 5, offset: offset).map(\.streamID)
            }
            #expect(seiten == ganz, "\(order)")
            #expect(Set(ganz).count == 23, "\(order)")
        }
    }

    @Test func nummernStehenNurInDerAnbieterReihenfolgeVorn() async throws {
        let fixture = try makeFixture()
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, [
            live("1", "Zeta"), live("2", "Zehn", 10), live("3", "Beta", 2),
            live("4", "Charlie"), live("5", "Alpha", 2), live("6", "Eins", 1)
        ])
        #expect(try await names(fixture, .playlist) == ["Eins", "Alpha", "Beta", "Zehn", "Charlie", "Zeta"])
        #expect(try await names(fixture, .nameAsc) == ["Alpha", "Beta", "Charlie", "Eins", "Zehn", "Zeta"])
        #expect(try await names(fixture, .nameDesc) == ["Zeta", "Zehn", "Eins", "Charlie", "Beta", "Alpha"])
    }

    @Test func ohneGruppeEimerFolgtDerOrdnung() async throws {
        let fixture = try makeFixture()
        let context = ModelContext(fixture.container)
        // „Ohne Gruppe" besteht aus `nil` und dem Alt-Titel `""`.
        for (id, name, group, order) in [
            ("1", "Zeta", String?.none, 0), ("2", "Alpha", "", 1), ("3", "Mitte", String?.none, 2)
        ] {
            context.insert(CachedChannel(
                streamID: id, name: name, groupTitle: group, kind: .live, sourceID: fixture.sourceID,
                importOrder: order
            ))
        }
        context.insert(CachedChannel(
            streamID: "9", name: "Andere", groupTitle: "G", kind: .live, sourceID: fixture.sourceID,
            importOrder: 3
        ))
        try context.save()
        #expect(try await names(fixture, .playlist, group: nil) == ["Zeta", "Alpha", "Mitte"])
        #expect(try await names(fixture, .nameAsc, group: nil) == ["Alpha", "Mitte", "Zeta"])
        #expect(try await names(fixture, .nameDesc, group: nil) == ["Zeta", "Mitte", "Alpha"])
    }

    @Test func fremdeGenerationBleibtUnsichtbar() async throws {
        let fixture = try makeFixture()
        let active = UUID()
        let context = ModelContext(fixture.container)
        let meta = CachedSourceMeta(sourceID: fixture.sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(active, for: .live)
        context.insert(meta)
        for (id, name, generation) in [
            ("1", "Aktiv", UUID?.some(active)), ("2", "Altbestand", nil), ("3", "Waise", UUID())
        ] {
            context.insert(CachedChannel(
                streamID: id, name: name, groupTitle: "G", kind: .live, sourceID: fixture.sourceID,
                importOrder: 0, generation: generation
            ))
        }
        try context.save()
        for order in LiveChannelSortOrder.allCases {
            #expect(try await names(fixture, order) == ["Aktiv"], "\(order)")
        }
    }

    @Test func gesperrteSenderFehlenAuchInDerSortiertenSeite() async throws {
        let fixture = try makeFixture()
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, [
            live("1", "Zeta"), live("2", "Alpha"), live("3", "Mitte")
        ])
        let key = LockedChannelKey(sourceID: fixture.sourceID, kind: .live, streamID: "3")
        let locks = ContentLockSnapshot.enforced(ContentLockList(lockedChannels: [key])!)
        for (order, erwartet) in [
            (LiveChannelSortOrder.playlist, ["Zeta", "Alpha"]), (.nameAsc, ["Alpha", "Zeta"]),
            (.nameDesc, ["Zeta", "Alpha"])
        ] {
            let seite = try await fixture.repo.liveChannelPage(
                sourceID: fixture.sourceID, groupTitle: "G", order: order, limit: 10, offset: 0, locks: locks
            )
            #expect(seite.map(\.name) == erwartet, "\(order)")
        }
        let alles = try await fixture.repo.liveChannelPage(
            sourceID: fixture.sourceID, groupTitle: "G", order: .nameAsc, limit: 10, offset: 0, locks: .off
        )
        #expect(alles.count == 3)
        let nichts = try await fixture.repo.liveChannelPage(
            sourceID: fixture.sourceID, groupTitle: "G", order: .nameAsc, limit: 10, offset: 0,
            locks: .lockEverything
        )
        #expect(nichts.isEmpty)
    }
}
