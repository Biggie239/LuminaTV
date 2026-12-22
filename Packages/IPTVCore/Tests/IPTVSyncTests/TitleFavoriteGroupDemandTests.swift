#if DEBUG
import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 G1b, Plan §30.r.11 (GV9 bis GV12): Bedarfsgerechte Ausgabe, Plätze, Hülle und Jugendschutz der Gruppenlesung. Alle Fixtures sind
/// erfunden.
@MainActor
struct TitleFavoriteGroupDemandTests {
    fileprivate let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    private func manyTitles() { world.seedManyTitles() }

    private func titles(of entries: [TitleFavoriteListing.Entry]) -> Set<GridFormIdentity> {
        var result = Set<GridFormIdentity>()
        for entry in entries {
            guard let identity = entry.identity else { continue }
            for form in entry.origins.keys { result.insert(GridFormIdentity(identity: identity, form: form)) }
        }
        return result
    }

    // MARK: - GV9, GV12

    /// GV9: Die Ordnung ist für jeden Bedarf dieselbe: Tab (alle), Startseite (`limit: 40`), Zähler und Raster. `S` steht auf dem letzten
    /// Platz und bekommt bei `limit: 40` keinen Schnappschuss. Rot, wenn das Datum je Form **vor** dem Beweis der entfernten Fassung
    /// gerechnet wird (dann stünde `S` auf Platz 1 und käme in die ersten 40).
    @Test func gv9PlaetzeSindFuerJedenBedarfGleich() async throws {
        manyTitles()
        let all = try await world.group(kind: .series, demand: .cards(limit: nil))
        let limited = try await world.group(kind: .series, demand: .cards(limit: 40))
        let counted = try await world.group(kind: .series, demand: .count)
        #expect(all.listing.entries.count == 45)
        #expect(limited.listing.entries == all.listing.entries && counted.listing.entries == all.listing.entries)
        let last = try #require(all.listing.entries.last)
        #expect(last.representative == .stream("sx") && last.sortDate == Date(timeIntervalSince1970: 1))
        #expect(all.listing.entries[1].representative == .stream("n1"), "nur entfernt: der Vertreter ist die erste freie Fassung")
        #expect(all.listing.channels.map(\.streamID).contains("sx") && !limited.listing.channels.map(\.streamID).contains("sx"))
        #expect(limited.listing.channels.map(\.streamID).contains("n1"), "Platz 2 bekommt seine Karte")
    }

    /// GV12: `count`, `titles` und Plätze gleichen sich für `.count`, `.titles` und `.cards`; Schnappschüsse gibt es nur bei `.cards`, bei
    /// `limit: 40` genau für die 40 ersten Plätze, die Vertreterzeilen nur für Titel „nur entfernt“ darunter.
    @Test func gv12BedarfGleichesErgebnisAndereAusgabe() async throws {
        manyTitles()
        let all = try await world.group(kind: .series, demand: .cards(limit: nil))
        let limited = try await world.group(kind: .series, demand: .cards(limit: 40))
        let counted = try await world.group(kind: .series, demand: .count)
        let wanted = try await world.group(kind: .series, demand: .titles)
        #expect(counted.count == 45 && wanted.count == 45 && all.count == 45 && limited.count == 45)
        #expect(wanted.titles == titles(of: all.listing.entries) && !wanted.titles.isEmpty)
        #expect(all.titles.isEmpty && counted.titles.isEmpty, "Titelmarken nur bei `.titles`")
        #expect(counted.listing.channels.isEmpty && counted.listing.series.isEmpty && counted.representatives.isEmpty)
        #expect(wanted.listing.channels.isEmpty && wanted.listing.series.isEmpty)
        #expect(limited.listing.channels.count + limited.listing.series.count == 40, "ein Schnappschuss je Platz unter 40")
        #expect(all.listing.channels.count + all.listing.series.count == 46, "alle: 45 Stream-Karten und die Verzeichnis-Fassung")
        #expect(all.representatives.keys.sorted() == ["t:N"], "nur der Titel „nur entfernt“")
        #expect(limited.representatives.keys.sorted() == ["t:N"])
        #expect(counted.gone == .included && wanted.gone == .included && limited.gone == .included)
    }

    /// GV12 (Karten des Rasters): Die Kennungen der geladenen Karten stammen aus derselben Klammer wie die Favoriten-Titel und nur bei
    /// `.titles`; Stream-Zeilen und Verzeichnis-Refs bekommen je ihre Identität.
    @Test func gv12KartenKennungenAusDerselbenKlammer() async throws {
        world.stampDerivation()
        world.row("c1", name: "Karte", key: "t:C", kind: .series, order: 1)
        world.dir("m1", title: "Verzeichnis", group: "G", key: "t:M", order: 1)
        world.star("c1", kind: .series, at: 100)
        let ref = SeriesDirectoryRef(sourceID: world.source, groupTitle: "G", seriesKey: "m1")
        let cards = TitleListAnchors.CardRequest(streams: [.stored("c1", "t:C")], directories: [ref])
        let reading = try await world.group(kind: .series, demand: .titles, cards: cards)
        let identities = try #require(reading.cardIdentities)
        #expect(identities.byStream["c1"] == world.identity("t:C", kind: .series))
        #expect(identities.byDirectory[ref] == world.identity("t:M", kind: .series))
        #expect(reading.stand != nil)
        let other = try await world.group(kind: .series, demand: .cards(limit: nil), cards: cards)
        #expect(other.cardIdentities == nil, "Karten nur bei `.titles`")
    }

    // MARK: - GV10: Hülle

    /// GV10: Die Hülle `favoriteTitleListing` ist die Lesung mit Bedarf `.cards(limit: nil)`, über die Fälle der GL-Matrix.
    @Test(arguments: [0, 1, 2, 3]) func gv10HuelleGleichtDerGruppenlesung(case index: Int) async throws {
        var kind = ChannelKind.vod
        var locks = ContentLockSnapshot.off
        var mode = TitleListWorld.grouping
        switch index {
        case 0:
            world.row("a", key: "t:1", order: 1)
            world.row("b", key: "t:2", order: 2)
            world.star("a", at: 200)
            world.star("y", at: 100, storedKey: "t:2")
        case 1:
            kind = .series
            world.stampDerivation()
            world.row("y", name: "Testserie", key: "t:7", kind: .series, order: 1)
            world.dir("d1", group: "G", key: "t:7", order: 1)
            world.star("", kind: .series, at: 300, seriesKey: "d1", group: "G")
            world.star("x", kind: .series, at: 100, storedKey: "t:7")
        case 2:
            locks = world.locked(["Gesperrt"])
            world.row("b", group: "Frei", key: "t:1", order: 1)
            world.row("c", group: "Gesperrt", key: "t:3", order: 2)
            world.star("b", at: 200)
            world.star("c", at: 100)
        default:
            mode = TitleListWorld.ungrouped
            world.row("a", key: "t:1", order: 1)
            world.star("a", at: 200)
        }
        try world.save()
        let envelope = try await world.repository.favoriteTitleListing(
            kind: kind, sourceID: world.source, locks: locks, mode: mode, includeGone: true
        )
        let star = TitleStarMode(mode: mode, writeGate: TitleListWorld.writeGate(open: true))
        let group = try await world.group(kind: kind, locks: locks, star: star, demand: .cards(limit: nil))
        #expect(envelope == group.listing)
    }

    // MARK: - GV11: Jugendschutz

    /// GV11: Eine **vorhandene** ausgeblendete Fassung ist nie entfernt; die Lesung gleicht der ohne Schreib-Tor. Rot, wenn „nicht gezeigt“
    /// als „entfernt“ gewertet wird.
    @Test func gv11VorhandeneAusgeblendeteFassungIstNieEntfernt() async throws {
        world.row("h", group: "H", key: "t:1", order: 1)
        world.row("b", group: "G", key: "t:1", order: 2)
        world.hide("H")
        world.star("h", at: 100, storedKey: "t:1")
        let open = try await world.group()
        let closed = try await world.group(star: TitleListWorld.star(writeOpen: false))
        #expect(open.gone == .included)
        #expect(GroupOutputBox(open) == GroupOutputBox(closed), "die vorhandene, ausgeblendete Fassung ist kein Gone-Mitglied")
    }

    /// GV11: Eine **vorhandene** Fassung, die nur wegen des Deckels (`favoriteLookupCap`) nicht gezeigt wird, ist nie entfernt: Sie hat eine
    /// Katalogzeile (auch wenn ihre Kategorie ausgeblendet ist). Die Lesung gleicht der ohne Schreib-Tor. Rot, wenn „nicht gezeigt“ als „entfernt“
    /// gewertet wird.
    @Test(arguments: [false, true]) func gv11VorhandeneFassungUeberDemDeckelIstNieEntfernt(hidden: Bool) async throws {
        let cap = ChannelCacheRepository.favoriteLookupCap
        if hidden { world.hide("H") }
        for index in 0...cap {
            world.row("v\(index)", group: hidden && index == cap ? "H" : "G", key: "t:\(index)", order: index)
            world.star("v\(index)", at: TimeInterval(100_000 - index), storedKey: index == cap ? "t:\(index)" : nil)
        }
        let open = try await world.group()
        let closed = try await world.group(star: TitleListWorld.star(writeOpen: false))
        #expect(open.gone == .included && open.count == cap, "die Fassung über dem Deckel ist nicht gezeigt und nicht entfernt")
        #expect(GroupOutputBox(open) == GroupOutputBox(closed))
    }

    /// GV11: Unter greifender Sperre zählt keine entfernte Fassung, und es entsteht kein Vertreter aus einer gesperrten Gruppe; eine
    /// vorhandene gesperrte Fassung ist nicht entfernt. Rot, wenn die Sperre den Gone-Teil nicht ausschließt.
    @Test func gv11UnterSperreKeinEntferntKeinVertreterAusGesperrterGruppe() async throws {
        world.row("l", group: "Gesperrt", key: "t:1", order: 1)
        world.row("c", group: "Frei", key: "t:1", order: 2)
        world.row("m", group: "Gesperrt", key: "t:2", order: 3)
        world.star("l", at: 300, storedKey: "t:1")
        world.star("x", at: 200, storedKey: "t:1")
        world.star("y", at: 100, storedKey: "t:2")
        let locked = try await world.group(locks: world.locked(["Gesperrt"]))
        let closed = try await world.group(locks: world.locked(["Gesperrt"]), star: TitleListWorld.star(writeOpen: false))
        #expect(locked.gone == .notRead)
        #expect(GroupOutputBox(locked) == GroupOutputBox(closed))
        #expect(locked.listing.entries.isEmpty, "weder x noch y zählen, und nichts aus „Gesperrt“ wird gezeigt")
        let free = try await world.group()
        #expect(free.listing.entries.count == 2, "Kontrolle ohne Sperre: beide Titel zählen")
    }

    // MARK: - Hintergrund und Quelltext

    /// Die Lesung gibt nur `Sendable`-Werte über die Aktorgrenze: Sie lässt sich auf einem Hintergrund-Repository lesen und im
    /// Hauptakteur weiterreichen (der Compiler prüft die Bedingung, der Lauf belegt den Weg).
    @Test func lesungAufHintergrundRepositoryLiefertDenselbenWert() async throws {
        world.row("a", key: "t:1", order: 1)
        world.star("a", at: 200)
        try world.save()
        let background = await ChannelCacheRepository.makeBackground(modelContainer: world.container)
        let request = TitleFavoriteGroupRequest(
            sourceID: world.source, kind: .vod, locks: .off, star: TitleListWorld.star(), demand: .count
        )
        let fromBackground: TitleFavoriteGroupReading = try await background.titleFavoriteGroup(request)
        let fromMain = try await world.repository.titleFavoriteGroup(request)
        #expect(fromBackground == fromMain && fromBackground.count == 1)
    }
}

/// Dieselbe Ausgabe-Gleichheit wie in `TitleFavoriteGroupTests`, hier für die Jugendschutz-Fälle.
private struct GroupOutputBox: Equatable {
    let stand: TitleFavoriteStand?
    let listing: TitleFavoriteListing.Reading
    let rowIdentities: [UUID: TitleListIdentity]
    let count: Int

    init(_ reading: TitleFavoriteGroupReading) {
        stand = reading.stand
        listing = reading.listing
        rowIdentities = reading.rowIdentities
        count = reading.count
    }
}
#endif
