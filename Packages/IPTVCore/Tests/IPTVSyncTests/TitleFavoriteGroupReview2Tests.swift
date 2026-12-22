#if DEBUG
import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 G1b: Basis-Rückfall mit der einen Erfassung, Einzelweg ohne Karten im Beweis, Kartenstempel im Zusatzabruf.
@MainActor
struct TitleFavoriteGroupReview2Tests {
    fileprivate let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    // MARK: - Basis-Rückfall nutzt dieselbe Erfassung

    /// Auch der Basis-Rückfall (Gruppierung aus, ungültiger Stempel, jeweils Stream und Verzeichnis, und unter Sperre) liest die
    /// Favoriten-Tabelle nicht noch einmal: Ersetzt ein Sync nach der Erfassung Favorit `A` durch `B`, bleibt der erfasste Stand
    /// (keine Karte ohne Zeile, keine Zeile ohne Karte). Rot, wenn die Basisleser ihre Schlüssel erneut aus der Tabelle lesen.
    @Test(arguments: 0..<5) func basisRueckfallLiestDieTabelleNichtNochEinmal(case index: Int) async throws {
        let directory = index == 2 || index == 3
        let kind: ChannelKind = directory ? .series : .vod
        var star = TitleListWorld.star()
        var locks = ContentLockSnapshot.off
        if directory {
            world.dir("d1", group: "G", key: "t:1", order: 1)
            world.dir("d2", group: "G", key: "t:2", order: 2)
            world.dir("d3", group: "G", key: "t:3", order: 3)
            world.star("", kind: .series, at: 200, seriesKey: "d1", group: "G")
            world.star("", kind: .series, at: 100, seriesKey: "d2", group: "G")
        } else {
            world.row("a", key: "t:1", order: 1)
            world.row("b", group: "Gesperrt", key: "t:2", order: 2)
            world.row("n", key: "t:3", order: 3)
            world.star("a", at: 200)
            world.star("b", at: 100)
        }
        switch index {
        case 0: star = TitleStarMode(mode: TitleListWorld.ungrouped, writeGate: TitleListWorld.writeGate(open: true))
        case 1: try world.setStamp(0, kind: .vod)
        case 2: star = TitleStarMode(mode: TitleListWorld.ungrouped, writeGate: TitleListWorld.writeGate(open: true))
        case 3: TitleListWorld.setDirectoryStamp(0, container: world.container)
        default:
            star = TitleStarMode(mode: TitleListWorld.ungrouped, writeGate: TitleListWorld.writeGate(open: true))
            locks = world.locked(["Gesperrt"])
        }
        let control = try await world.group(kind: kind, locks: locks, star: star)
        #expect(control.stand == nil && control.gone == .notRead, "Fall \(index) ist der Basis-Rückfall")
        let container = world.container
        let source = world.source
        var seams = ChannelCacheRepository.FavoriteListingSeams()
        seams.afterCapture = {
            let context = ModelContext(container)
            let first = directory ? "" : "a"
            ((try? context.fetch(FetchDescriptor<FavoriteChannel>())) ?? [])
                .filter { directory ? $0.seriesKey == "d1" : $0.channelStreamID == first }.forEach(context.delete)
            let added = directory
                ? FavoriteChannel(channelStreamID: "", sourceID: source, kind: .series, seriesKey: "d3", seriesGroupTitle: "G")
                : FavoriteChannel(channelStreamID: "n", sourceID: source, kind: .vod)
            added.addedAt = Date(timeIntervalSince1970: 300)
            context.insert(added)
            try? context.save()
        }
        let reading = try await world.group(kind: kind, locks: locks, star: star, seams: seams)
        #expect(reading.listing == control.listing, "der erfasste Stand, nicht die geänderte Tabelle")
        #expect(reading.stand == nil)
    }

    // MARK: - Verzeichnis-Einzelweg baut im Beweis keine Karten

    /// Ein erzwungener Einzelweg (Block abgeschnitten, vor dem Horizont nur ausgeblendete Zeilen) mit mehreren sichtbaren Fassungen baut
    /// im Beweis **keine** Karte; gezählt an den tatsächlichen Erzeugungsstellen: 0 bei `.count`, `.titles` und `limit: 0`, genau eine
    /// (der Vertreter) bei `.cards(nil)`. Der Einzelweg läuft (Zählnaht), die Fassung ist bewiesen. Rot, wenn der Beweis Karten baut.
    @Test func verzeichnisEinzelwegBautImBeweisKeineKarten() async throws {
        world.stampDerivation()
        world.hide("H", kind: .series)
        world.dir("h1", group: "H", key: "t:T", order: 1)
        world.dir("h2", group: "H", key: "t:T", order: 2)
        world.dir("v1", group: "G", key: "t:T", order: 3)
        world.dir("v2", group: "G", key: "t:T", order: 4)
        world.star("", kind: .series, at: 100, storedKey: "t:T", seriesKey: "dx", group: "G")
        struct Run {
            let built: Int
            let singlePathSteps: Int
            let reading: TitleFavoriteGroupReading
        }
        func run(_ demand: TitleFavoriteGroupDemand) async throws -> Run {
            let counter = TitleListCounter()
            let log = FavoriteTestLog()
            let reading = try await TitleFreeVersionScan.$rowLimitOverride.withValue(2) {
                try await CardBuildProbe.$current.withValue(CardBuildProbe(built: { counter.hit() })) {
                    try await world.group(kind: .series, demand: demand, goneProbe: world.stepLog(log))
                }
            }
            return Run(built: counter.value, singlePathSteps: log.all.filter { $0 == "singlePath" }.count, reading: reading)
        }
        let counted = try await run(.count)
        let wanted = try await run(.titles)
        let none = try await run(.cards(limit: 0))
        let all = try await run(.cards(limit: nil))
        #expect(counted.singlePathSteps > 0, "der Einzelweg läuft")
        #expect(counted.built == 0 && wanted.built == 0 && none.built == 0)
        #expect(all.built == 1 && all.reading.listing.series.map(\.seriesKey) == ["v1"], "nur der Vertreter bekommt eine Karte")
        #expect(counted.reading.count == 1 && counted.reading.gone == .included)
        #expect(all.reading.listing.entries == counted.reading.listing.entries)
    }

    // MARK: - Sortierschlüssel der entfernten Serienfassung

    /// Die Karte des Vertreters einer entfernten Verzeichnisfassung trägt den **gespeicherten** Sortierschlüssel, nicht den
    /// Anzeigetitel — wie die Fassungsliste. Rot, wenn die Ausgabe die Karte des Basislesers (ohne `sortKey`) baut.
    @Test func entfernteSerienfassungBehaeltIhrenSortierschluessel() async throws {
        world.stampDerivation()
        world.dir("v1", title: "Serie", group: "G", key: "t:T", order: 1)
        let row = try #require(try world.container.mainContext.fetch(FetchDescriptor<CachedSeries>()).first { $0.seriesKey == "v1" })
        row.sortTitle = "Serie HD"
        try world.container.mainContext.save()
        world.star("", kind: .series, at: 100, storedKey: "t:T", seriesKey: "dx", group: "G")
        let reading = try await world.group(kind: .series, demand: .cards(limit: nil))
        #expect(reading.gone == .included)
        let card = try #require(reading.listing.series.first { $0.seriesKey == "v1" })
        #expect(card.displayTitle == "Serie")
        #expect(card.sortKey == "Serie HD", "gespeicherter Sortierschlüssel, nicht der Anzeigetitel")
    }

    // MARK: - Kartenstempel kippt während des Zusatzabrufs

    /// Kippt der Stempel der nur für Karten angefragten Form **während** deren Abruf, werden genau deren Kennungen geleert; der
    /// Favoritenstand bleibt. Rot, wenn die zweite Prüfung entfällt.
    @Test(arguments: [false, true]) func kartenStempelKipptWaehrendDesZusatzabrufs(directoryCards: Bool) async throws {
        world.stampDerivation()
        world.row("y", name: "Testserie", key: "t:7", kind: .series, order: 1)
        world.dir("d1", group: "G", key: "t:7", order: 1)
        if directoryCards {
            world.row("c1", key: "t:C", kind: .series, order: 2)
            world.star("c1", kind: .series, at: 100)
        } else {
            world.star("", kind: .series, at: 100, seriesKey: "d1", group: "G")
        }
        let ref = SeriesDirectoryRef(sourceID: world.source, groupTitle: "G", seriesKey: "d1")
        let cards = directoryCards
            ? TitleListAnchors.CardRequest(streams: [], directories: [ref])
            : TitleListAnchors.CardRequest(streams: [.stored("y", "t:7")], directories: [])
        let control = try await world.group(kind: .series, demand: .titles, cards: cards)
        let controlCards = try #require(control.cardIdentities)
        #expect(directoryCards ? !controlCards.byDirectory.isEmpty : !controlCards.byStream.isEmpty, "Kontrolle: Kennungen ohne Kippen")
        let container = world.container
        let hits = TitleListCounter()
        // Zählfolge: Stream-Karten fragen nach den Favoriten-Verzeichnissen (Treffer 1) und lösen dann ihre Anker (Treffer 2); bei
        // Verzeichnis-Karten kommen zuerst die Favoriten-Streams (Treffer 1 und 2), dann der Verzeichnis-Block (Treffer 3).
        let flipAt = directoryCards ? 3 : 2
        let probe = TitleListAnchors.Probe(read: {
            hits.hit()
            guard hits.value == flipAt else { return }
            if directoryCards { TitleListWorld.setDirectoryStamp(0, container: container) } else {
                TitleListWorld.setStamp(0, kind: .series, container: container)
            }
        })
        let flipped = try await world.group(kind: .series, demand: .titles, cards: cards, probe: probe)
        let after = try #require(flipped.cardIdentities)
        #expect(flipped.stand != nil && flipped.gone == .included, "die Favoriten bleiben")
        #expect(flipped.listing.entries == control.listing.entries)
        #expect(after.byStream.isEmpty && after.byDirectory.isEmpty, "die Kennungen der gekippten Kartenform sind weg")
    }
}
#endif
