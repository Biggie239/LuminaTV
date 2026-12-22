#if DEBUG
import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 G1a: Ein Abruf ist nur erlaubt, wenn seine Buchung **vor** dem Fetch liegt, und ein abgeschnittener Block
/// beweist „nicht vorhanden“ nie, auch nicht bei voller Fassungsliste oder in der Verzeichnisform (Plan §30.r.3 Regel 3). Alle
/// Fixtures sind erfunden; gezählt wird an den Prüfnähten (`FavoriteTestLog`), nicht mit Zeiten.
/// Verbrauchtes Budget eines Laufs, auch wenn er wirft.
final class SpentBox { var value = 0 }

@MainActor
struct TitleFreeVersionScanTruncationTests {
    fileprivate let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    fileprivate func count(_ log: FavoriteTestLog, _ step: String) -> Int { log.all.filter { $0 == step }.count }

    fileprivate func scan(
        _ keys: [String], rowLimit: Int, capacity: Int = TitleGoneBudget.limit, log: FavoriteTestLog
    ) throws -> [String: TitleKeyProof] {
        try world.save()
        let context = ModelContext(world.container)
        let read = LockedRead(sourceID: world.source, kind: .vod, locks: .off)
        let probe = TitleFavoriteGoneRead.Probe(read: { log.add("\($0)") })
        return try TitleFavoriteGoneRead.Probe.$current.withValue(probe) {
            try read.run(in: context) { generation, filter in
                let hidden = try ChannelCacheRepository.hiddenKeys(sourceID: world.source, kind: .vod, context: context)
                var budget = TitleGoneBudget(capacity: capacity)
                return try TitleFreeVersionScan.scan(
                    keys: keys, scope: .init(sourceID: world.source, kind: .vod, activeGeneration: generation),
                    filter: filter, hiddenKeys: hidden, budget: &budget, rowLimit: rowLimit, in: context
                )
            }
        }
    }

    /// Die Verzeichnisform; liefert Ergebnis und verbrauchtes Budget (auch wenn der Lauf wirft, über `spent`).
    fileprivate func scanDirectories(
        _ keys: [String], rowLimit: Int, capacity: Int = TitleGoneBudget.limit, log: FavoriteTestLog, spent: SpentBox
    ) throws -> [String: CachedSeriesSnapshot] {
        try world.save()
        let context = ModelContext(world.container)
        let read = LockedRead(sourceID: world.source, kind: .series, locks: .off)
        let probe = TitleFavoriteGoneRead.Probe(read: { log.add("\($0)") })
        var budget = TitleGoneBudget(capacity: capacity)
        defer { spent.value = budget.spent }
        return try TitleFavoriteGoneRead.Probe.$current.withValue(probe) {
            try read.run(in: context) { generation, filter in
                let hidden = try ChannelCacheRepository.hiddenKeys(sourceID: world.source, kind: .series, context: context)
                return try TitleFreeVersionScan.scanDirectories(
                    keys: keys, scope: .init(sourceID: world.source, activeGeneration: generation), filter: filter,
                    hiddenKeys: hidden, budget: &budget, rowLimit: rowLimit, in: context
                )
            }
        }
    }

    // MARK: - Buchung vor jedem Abruf

    /// Der Verzeichnis-Einzelweg bucht **jede Seite** vor ihrem Abruf: Die erste Seite ist voll mit ausgeblendeten Zeilen, die freie
    /// Zeile steht auf Seite zwei. Mit Budget für genau eine Seite läuft Seite zwei nicht (Fehler, ein Seitenabruf); mit Budget für zwei
    /// Seiten läuft sie, und jede Seite steht einzeln in der Prüfnaht.
    @Test func verzeichnisEinzelwegBuchtJedeSeiteVorDemAbruf() throws {
        for index in 0..<TitleVersionLookup.pageSize { world.dir("h\(index)", title: "Haufen", group: "H", key: "t:X", order: index) }
        world.dir("frei", title: "Frei", group: "G", key: "t:X", order: 500)
        world.hide("H", kind: .series)

        let tight = FavoriteTestLog()
        let spent = SpentBox()
        #expect(throws: TitleGoneBudget.Exceeded.self) {
            _ = try scanDirectories(["t:X"], rowLimit: 3, capacity: 2, log: tight, spent: spent)
        }
        #expect(spent.value == 2, "Fassungsblock und erste Seite, die zweite Seite ist nicht mehr gebucht")
        #expect(count(tight, "singlePath") == 1, "genau ein Seitenabruf, der zweite lief nicht")

        let roomy = FavoriteTestLog()
        let found = try scanDirectories(["t:X"], rowLimit: 3, capacity: 3, log: roomy, spent: spent)
        #expect(found["t:X"]?.seriesKey == "frei" && spent.value == 3)
        #expect(count(roomy, "singlePath") == 2, "je Seite eine Buchung samt Prüfschritt vor dem Abruf")
    }

    // MARK: - Abgeschnitten heißt nie „nicht vorhanden“

    /// Kanalweg, `scanCap`: 1.000 ausgeblendete Zeilen füllen die Fassungsliste der Kennung X **innerhalb** eines abgeschnittenen Blocks.
    /// Das beweist nichts: X geht auf den Einzelweg (der hier ebenfalls „keine Fassung“ findet). Z liegt vor dem Horizont und bleibt im Block.
    @Test func kanalwegVolleScanCapListeImAbgeschnittenenBlockGehtAufDenEinzelweg() throws {
        world.row("z1", group: "G", key: "t:Z", order: 0)
        for index in 0..<TitleVersionLookup.scanCap { world.row("x\(index)", group: "H", key: "t:X", order: 1 + index) }
        world.hide("H")
        let log = FavoriteTestLog()
        let proofs = try scan(["t:Z", "t:X"], rowLimit: TitleVersionLookup.scanCap + 1, log: log)
        guard case .present = try #require(proofs["t:Z"]) else { Issue.record("Z liegt vor dem Horizont"); return }
        #expect(proofs["t:X"] == .absent)
        #expect(count(log, "singlePath") > 0, "X wird auf dem Einzelweg entschieden, nicht aus dem abgeschnittenen Block")

        let whole = FavoriteTestLog()
        #expect(try scan(["t:Z", "t:X"], rowLimit: TitleFreeVersionScan.blockRowLimit * 2, log: whole)["t:X"] == .absent)
        #expect(count(whole, "singlePath") == 0, "ohne Abschneiden entscheidet der Block")
    }

    /// Kanalweg, `versionCap`: 24 uneindeutige Fassungen füllen die Liste im abgeschnittenen Block; die freie 25. liegt dahinter.
    @Test func kanalwegVolleVersionCapListeImAbgeschnittenenBlockGehtAufDenEinzelweg() throws {
        world.row("z1", group: "G", key: "t:Z", order: 0)
        for index in 0..<TitleVersionLookup.versionCap {
            world.row("v\(index)", group: "G", key: "t:X", order: 1 + index)
            world.row("v\(index)", group: "G2", key: "t:Y\(index)", order: 200 + index)
        }
        world.row("v\(TitleVersionLookup.versionCap)", group: "G", key: "t:X", order: 100)
        let log = FavoriteTestLog()
        let rowLimit = 2 + TitleVersionLookup.versionCap
        let proofs = try scan(["t:Z", "t:X"], rowLimit: rowLimit, log: log)
        #expect(proofs["t:X"] == .absent)
        #expect(count(log, "singlePath") == 1, "X geht auf den Einzelweg; Z liegt vor dem Horizont")
    }

    /// Der Deckel gilt auch hier: 20 unbewiesene Kennungen plus die volle Liste im abgeschnittenen Block sind 21 Einzelwege.
    @Test func volleListeImAbgeschnittenenBlockZaehltAufDenEinzelwegDeckel() throws {
        for index in 0..<TitleVersionLookup.scanCap { world.row("x\(index)", group: "H", key: "t:X", order: index) }
        world.hide("H")
        var keys = ["t:X"]
        for index in 0..<TitleGoneBudget.singlePathCap {
            world.row("k\(index)", group: "G", key: "t:K\(index)", order: 5_000 + index)
            keys.append("t:K\(index)")
        }
        #expect(throws: TitleGoneBudget.Exceeded.self) {
            _ = try scan(keys, rowLimit: TitleVersionLookup.scanCap, log: FavoriteTestLog())
        }
    }

    /// Verzeichnisform: 1.000 ausgeblendete Zeilen der Kennung im abgeschnittenen Block beweisen kein „nicht vorhanden“; der Einzelweg liest
    /// die Seiten der Kennung (zehn mal 100) und findet dasselbe.
    @Test func verzeichnisAbgeschnittenerBlockMitScanCapZeilenGehtAufDenEinzelweg() throws {
        for index in 0..<TitleVersionLookup.scanCap { world.dir("h\(index)", title: "Haufen", group: "H", key: "t:X", order: index) }
        world.hide("H", kind: .series)
        let log = FavoriteTestLog()
        let spent = SpentBox()
        let found = try scanDirectories(["t:X"], rowLimit: TitleVersionLookup.scanCap, log: log, spent: spent)
        #expect(found.isEmpty)
        #expect(count(log, "singlePath") == TitleVersionLookup.scanCap / TitleVersionLookup.pageSize, "zehn Seiten auf dem Einzelweg")
        #expect(spent.value == 1 + TitleVersionLookup.scanCap / TitleVersionLookup.pageSize)
    }

    // MARK: - Horizont folgt der Store-Ordnung

    /// Kanalweg: Dieselbe freie Stream-Kennung steht an gleicher Position in den Gruppen A und Z (Z zuerst eingefügt); der abgeschnittene
    /// Block endet auf Z. A liegt in Store-Ordnung (Position, Kennung, Gruppe) **strikt vor** Z und ist bewiesen; die 20 Kennungen ohne
    /// Blocktreffer verbrauchen genau das Einzelweg-Kontingent, kein Gruppenfehler.
    @Test func kanalwegGruppeVorDerLetztenZeileBeweistTrotzGleichstandVonPositionUndKennung() throws {
        world.row("x1", name: "Zeile Z", group: "Z", key: "t:X", order: 5)
        world.row("x1", name: "Zeile A", group: "A", key: "t:X", order: 5)
        var keys = ["t:X"]
        for index in 0..<TitleGoneBudget.singlePathCap {
            world.row("k\(index)", group: "G", key: "t:K\(index)", order: 100 + index)
            keys.append("t:K\(index)")
        }
        let log = FavoriteTestLog()
        let proofs = try scan(keys, rowLimit: 2, log: log)
        guard case .present(let row, let snapshot) = try #require(proofs["t:X"]) else { Issue.record("A ist bewiesen"); return }
        #expect(row.groupTitle == "A" && snapshot.name == "Zeile A")
        #expect(count(log, "singlePath") == TitleGoneBudget.singlePathCap, "genau die 20 Kennungen ohne Blocktreffer")
        #expect(proofs.count == keys.count)
    }

    /// Verzeichnisform, derselbe Fall.
    @Test func verzeichnisGruppeVorDerLetztenZeileBeweistTrotzGleichstandVonPositionUndSerienschluessel() throws {
        world.dir("d1", title: "Zeile Z", group: "Z", key: "t:X", order: 5)
        world.dir("d1", title: "Zeile A", group: "A", key: "t:X", order: 5)
        var keys = ["t:X"]
        for index in 0..<TitleGoneBudget.singlePathCap {
            world.dir("k\(index)", group: "G", key: "t:K\(index)", order: 100 + index)
            keys.append("t:K\(index)")
        }
        let log = FavoriteTestLog()
        let spent = SpentBox()
        let found = try scanDirectories(keys, rowLimit: 2, log: log, spent: spent)
        #expect(found["t:X"]?.groupTitle == "A" && found.count == keys.count)
        #expect(count(log, "singlePath") == TitleGoneBudget.singlePathCap, "ein Seitenabruf je Kennung ohne Blocktreffer")
    }

    /// Eine erst an der **letzten** Zeile freie Fassung bleibt unbewiesen (Einzelweg), Verzeichnisform.
    @Test func verzeichnisLetzteZeileSelbstBeweistNichts() throws {
        world.dir("d1", group: "G", key: "t:X", order: 5)
        let log = FavoriteTestLog()
        let spent = SpentBox()
        let found = try scanDirectories(["t:X"], rowLimit: 1, log: log, spent: spent)
        #expect(found["t:X"]?.seriesKey == "d1" && count(log, "singlePath") == 1)
    }
}
#endif
