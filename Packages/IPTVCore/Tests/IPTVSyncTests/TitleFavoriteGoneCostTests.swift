#if DEBUG
import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 G1a, Plan §30.r.11 GV7 und GV7b am **echten Leser**: Die Kosten der Gone-Lesung stehen als Zählwerte der Prüfnaht, nicht als
/// Zeiten. Der Fall: 500 entfernte Favoriten, davon 39 mit freier Fassung und 461 ohne eine Zeile im Katalog.
/// Budgetformel je Klammerversuch (Plan §30.r.3, nach Messung G1a): Blockabrufe der Filme `ceil(K/50) · (1 + 4) + 20`, der Verzeichnisform
/// `D + ceil(K/50)` (die Anker je Verzeichnisanker: der Blockabruf über `seriesKey` hat keinen Index).
@MainActor
struct TitleFavoriteGoneCostTests {
    fileprivate let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    fileprivate func count(_ log: FavoriteTestLog, _ step: String) -> Int { log.all.filter { $0 == step }.count }

    /// GV7 (Filme): 500 Kandidaten, 39 gültige (jede dritte mit uneindeutiger erster Fassung, also zwei Runden), 461 tote Kennungen.
    @Test func gv7FilmeInBloeckenUndRunden() async throws {
        for index in 0..<39 {
            if index.isMultiple(of: 3) {
                world.row("amb\(index)", group: "G", key: "t:\(index)", order: index * 3)
                world.row("amb\(index)", group: "G2", key: "t:amb\(index)", order: index * 3 + 1)
            }
            world.row("v\(index)", group: "G", key: "t:\(index)", order: index * 3 + 2)
        }
        for index in 0..<500 { world.star("x\(index)", at: TimeInterval(1_000 + index), storedKey: "t:\(index)") }
        let log = FavoriteTestLog()
        let reading = try await world.goneListing(goneProbe: world.stepLog(log))
        #expect(reading.entries.count == 39, "nur die Kennungen mit freier Fassung haben einen Eintrag (L-35)")
        let candidates = 500
        let blocks = (candidates + 49) / 50
        #expect(count(log, "streamBlock") == blocks && count(log, "versionBlock") == blocks)
        #expect(count(log, "anchorRound") == 2, "meist entscheidet Runde 1; hier die uneindeutigen in Runde 2")
        #expect(count(log, "singlePath") == 0)
        let fetches = ["streamBlock", "versionBlock", "anchorRound", "singlePath"].reduce(0) { $0 + count(log, $1) }
        #expect(fetches <= blocks * (1 + 4) + 20, "Budgetformel Blockweg: \(fetches) Abrufe")
        #expect(fetches <= TitleGoneBudget.limit)
    }

    /// GV7 (Verzeichnis): 500 entfernte Verzeichnis-Anker, 39 gültige Kennungen: ein Fassungsblock je 50 Kennungen, die Anker je Anker.
    @Test func gv7VerzeichnisInBloecken() async throws {
        world.stampDerivation()
        for index in 0..<39 { world.dir("d\(index)", group: "G", key: "t:\(index)", order: index) }
        for index in 0..<500 {
            world.star("", kind: .series, at: TimeInterval(1_000 + index), storedKey: "t:\(index)", seriesKey: "x\(index)", group: "G")
        }
        let log = FavoriteTestLog()
        let reading = try await world.goneListing(kind: .series, goneProbe: world.stepLog(log))
        #expect(reading.entries.count == 39)
        #expect(count(log, "versionBlock") == 10, "500 Kennungen in Blöcken zu 50")
        #expect(count(log, "directoryLookup") == 500 && count(log, "singlePath") == 0)
        #expect(count(log, "directoryLookup") + count(log, "versionBlock") <= TitleGoneBudget.limit)
    }

    /// GV7b: Über dem Deckel wirft der Leser, statt ein Teilergebnis zu liefern (Verzeichnisanker: einer je Abruf, 601 sind zu viele).
    @Test func gv7bUeberDemDeckelWirftDerLeser() throws {
        try world.save()
        let context = ModelContext(world.container)
        let refs = (0..<(TitleGoneBudget.limit + 1)).map { SeriesDirectoryRef(sourceID: world.source, groupTitle: "G", seriesKey: "x\($0)") }
        let scope = ChannelFetch.Scope(sourceID: world.source, kind: .series, activeGeneration: world.generation)
        #expect(throws: TitleGoneBudget.Exceeded.self) { _ = try TitleFavoriteGoneRead.goneDirectories(refs, scope: scope, in: context) }
        var budget = TitleGoneBudget()
        let gone = try TitleFavoriteGoneRead.goneDirectories(Array(refs.prefix(TitleGoneBudget.limit)), scope: scope, budget: &budget, in: context)
        #expect(gone.count == TitleGoneBudget.limit && budget.spent == TitleGoneBudget.limit, "genau am Deckel läuft er noch")
    }
}
#endif
