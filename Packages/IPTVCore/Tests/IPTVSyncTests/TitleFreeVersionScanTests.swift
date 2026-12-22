#if DEBUG
import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 G1a, Plan §30.r.11 GV7b, GV8, GV13, GV14: Der Blockabruf mit Beweisstatus liefert je Kennung genau die Antwort des Einzelwegs
/// (`readDeck(…).versions.first`), beweist „nicht vorhanden“ nie aus einem abgeschnittenen Block, hält den Einzelweg bei 20 Kennungen und
/// wirft über dem Budget, statt ein Teilergebnis zu liefern. Alle Fixtures sind erfunden; Ordnung nur über Zähler und Nähte.
@MainActor
struct TitleFreeVersionScanTests {
    fileprivate let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    /// Ein Lauf von `scan` in der Klammer der Quelle; `log` zählt die Prüfschritte.
    fileprivate func scan(
        _ keys: [String], locks: ContentLockSnapshot = .off, rowLimit: Int = TitleFreeVersionScan.blockRowLimit,
        capacity: Int = TitleGoneBudget.limit, log: FavoriteTestLog? = nil
    ) throws -> [String: TitleKeyProof] {
        try world.save()
        let context = ModelContext(world.container)
        let read = LockedRead(sourceID: world.source, kind: .vod, locks: locks)
        let probe = TitleFavoriteGoneRead.Probe(read: { log?.add("\($0)") })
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

    fileprivate func count(_ log: FavoriteTestLog, _ step: String) -> Int { log.all.filter { $0 == step }.count }

    /// Die Streams, die ein Beweis nennt (`nil` = bewiesen nicht vorhanden).
    fileprivate func streams(_ proofs: [String: TitleKeyProof]) -> [String: String?] {
        proofs.mapValues { proof in
            if case .present(_, let snapshot) = proof { snapshot.streamID } else { nil }
        }
    }

    // MARK: - GV8: dieselbe Rechnung wie der Einzelweg

    /// Die Matrix von GL13 und darüber hinaus: ausgeblendet, gesperrte Zweitzeile, uneindeutige Kennung, Promo, 24. und 25. Fassung,
    /// die 1.000er-Grenze und ein Dublettenhaufen.
    private func fillMatrix() {
        world.row("a1", group: "H", key: "t:A", order: 1)
        world.row("a2", group: "G", key: "t:A", order: 2)
        world.row("b1", group: "L", key: "t:B", order: 3)
        world.row("b2", group: "G", key: "t:B", order: 4)
        world.row("c1", group: "G", key: "t:C", order: 5)
        world.row("c1", group: "G2", key: "t:Z", order: 6)
        for index in 0..<30 { world.row("d\(index)", group: "G", key: "t:D", order: 10 + index) }
        world.row("e1", group: "H", key: "t:E", order: 50)
        world.row("p1", name: "### Aktion ###", group: "G", key: "t:P", order: 51)
        world.row("p2", group: "G", key: "t:P", order: 52)
        // t:V: 24 uneindeutige Fassungen, die 25. ist frei und liegt hinter dem Deckel: keine Fassung.
        for index in 0..<24 {
            world.row("v\(index)", group: "G", key: "t:V", order: 100 + index)
            world.row("v\(index)", group: "G2", key: "t:Y\(index)", order: 200 + index)
        }
        world.row("v24", group: "G", key: "t:V", order: 130)
        // t:W: 23 uneindeutige, die 24. ist frei: noch innerhalb des Deckels.
        for index in 0..<23 {
            world.row("w\(index)", group: "G", key: "t:W", order: 300 + index)
            world.row("w\(index)", group: "G2", key: "t:X\(index)", order: 400 + index)
        }
        world.row("w23", group: "G", key: "t:W", order: 330)
        // t:S: 1.000 ausgeblendete Zeilen, die 1.001. ist frei, liegt aber hinter `scanCap`: keine Fassung.
        for index in 0..<TitleVersionLookup.scanCap { world.row("s\(index)", group: "H", key: "t:S", order: 1_000 + index) }
        world.row("s\(TitleVersionLookup.scanCap)", group: "G", key: "t:S", order: 3_000)
        // t:H: ein Dublettenhaufen: dieselbe Kennung in 300 Zeilen, die erste trägt.
        for index in 0..<300 { world.row("h\(index)", group: "G", key: "t:H", order: 4_000 + index) }
        // t:T: dieselbe Stream-Kennung und dieselbe Position in drei Gruppen (Altbestand, M3U-Dubletten); eingefügt in der
        // „falschen“ Reihenfolge: Die Ordnung muss die Gruppe entscheiden, nicht die Einfügereihenfolge.
        world.row("tie", name: "Tie Z", group: "Z", key: "t:T", order: 600)
        world.row("tie", name: "Tie Y", group: "Y", key: "t:T", order: 600)
        world.row("tie", name: "Tie X", group: "X", key: "t:T", order: 600)
        world.hide("H")
    }

    private let matrixKeys = ["t:A", "t:B", "t:C", "t:D", "t:E", "t:P", "t:V", "t:W", "t:S", "t:H", "t:T", "t:fehlt", ""]

    /// GV8: Für jede Kennung gleicht der Beweis dem ersten Eintrag des Decks, das `readDeck` liefert; wo er „nicht vorhanden“ sagt, liefert
    /// `readDeck` für keine Fassung der Kennung ein Deck. Dasselbe für jedes Zeilenlimit des Blocks (ein kleines erzwingt abgeschnittene
    /// Blöcke und damit den Einzelweg): Das Limit ändert die Kosten, nie die Antwort.
    @Test(arguments: [false, true], [TitleFreeVersionScan.blockRowLimit, 40, 3, 1])
    func gv8BeweisGleichtReadDeck(locked: Bool, rowLimit: Int) async throws {
        fillMatrix()
        let locks = locked ? world.locked(["L"]) : ContentLockSnapshot.off
        let proofs = try scan(matrixKeys, locks: locks, rowLimit: rowLimit)
        let repository = world.repository
        let source = world.source
        let context = ModelContext(world.container)
        for key in matrixKeys where !key.isEmpty {
            let all = try context.fetch(FetchDescriptor<CachedChannel>()).filter { $0.titleKey == key }.map(\.streamID)
            switch try #require(proofs[key], "Kennung \(key) hat eine Antwort") {
            case .present(let row, let snapshot):
                let deck = try await TitleGroupingReadGate.$testOverride.withValue(true) {
                    try await repository.titleVersionDeck(entry: .film(sourceID: source, streamID: snapshot.streamID), locks: locks, userEnabled: true)
                }
                #expect(deck.deck?.versions.first?.streamID == snapshot.streamID, "Kennung \(key)")
                #expect(deck.deck?.versions.first == snapshot, "Kennung \(key): derselbe Vertreter, nicht nur dieselbe Stream-Kennung")
                #expect(row.streamID == snapshot.streamID && row.titleKey == key && row.sourceID == source && row.kind == .vod)
            case .absent:
                // Bei großen Haufen genügen die ersten Zeilen und die freie Zeile hinter der Grenze.
                let sample = all.count <= 40 ? Set(all).sorted() : Array(Set(all).sorted().prefix(2)) + ["s\(TitleVersionLookup.scanCap)"]
                for streamID in sample {
                    let deck = try await TitleGroupingReadGate.$testOverride.withValue(true) {
                        try await repository.titleVersionDeck(entry: .film(sourceID: source, streamID: streamID), locks: locks, userEnabled: true)
                    }
                    #expect(deck.deck == nil, "Kennung \(key): kein Deck für \(streamID), also auch keine erste freie Fassung")
                }
            case .unproven:
                Issue.record("Kennung \(key): `scan` liefert nie `unproven`")
            }
        }
        let found = streams(proofs)
        #expect(found["t:A"] == "a2" && found["t:D"] == "d0" && found["t:H"] == "h0" && found["t:P"] == "p2" && found["t:W"] == "w23")
        #expect(found["t:B"] == (locked ? "b2" : "b1") && found["t:T"] == "tie")
        if case .present(let tie, let snapshot) = try #require(proofs["t:T"]) {
            #expect(tie.groupTitle == "X" && snapshot.groupTitle == "X" && snapshot.name == "Tie X", "kleinste Gruppe bei gleicher Position")
        }
        #expect(try #require(found["t:C"]) == nil && (try #require(found["t:E"])) == nil)
        #expect(try #require(found["t:V"]) == nil, "die freie Fassung ist die 25.: hinter dem Deckel")
        #expect(try #require(found["t:S"]) == nil, "die freie Fassung liegt hinter der 1.000er-Grenze")
        #expect(try #require(found["t:fehlt"]) == nil && found[""] == nil)
    }

    // MARK: - GV13: Beweisstatus

    /// GV13: Ein abgeschnittener Block beweist nie „nicht vorhanden“. A liegt vor dem Horizont (`present`, kein Einzelweg), X ist ein
    /// ausgeblendeter Haufen, der den Block füllt (unbewiesen, der Einzelweg findet nichts), B kommt im Block nicht mehr vor (unbewiesen,
    /// der Einzelweg findet es).
    @Test func gv13AbgeschnittenerBlockBeweistNurWasVorDemHorizontLiegt() throws {
        world.row("a1", group: "G", key: "t:A", order: 1)
        for index in 0..<6 { world.row("x\(index)", group: "H", key: "t:X", order: 2 + index) }
        world.row("b1", group: "G", key: "t:B", order: 20)
        world.hide("H")
        let log = FavoriteTestLog()
        let proofs = try scan(["t:A", "t:X", "t:B"], rowLimit: 4, log: log)
        #expect(streams(proofs)["t:A"] == "a1")
        #expect(try #require(streams(proofs)["t:X"]) == nil, "Einzelweg: keine sichtbare Fassung")
        #expect(streams(proofs)["t:B"] == "b1", "fehlt im Block, der Einzelweg findet die Fassung")
        #expect(count(log, "versionBlock") == 1)
        #expect(count(log, "singlePath") == 2, "genau X und B gehen auf den Einzelweg, A nicht")
    }

    /// GV13b: Ein nicht abgeschnittener Block entscheidet alles selbst: kein Einzelweg, auch für Kennungen ohne Zeile.
    @Test func gv13bVollstaendigerBlockBrauchtKeinenEinzelweg() throws {
        world.row("a1", group: "G", key: "t:A", order: 1)
        world.row("x1", group: "H", key: "t:X", order: 2)
        world.hide("H")
        let log = FavoriteTestLog()
        let proofs = try scan(["t:A", "t:X", "t:fehlt"], log: log)
        #expect(streams(proofs)["t:A"] == "a1" && streams(proofs)["t:X"] == .some(nil) && streams(proofs)["t:fehlt"] == .some(nil))
        #expect(count(log, "singlePath") == 0 && count(log, "versionBlock") == 1)
    }

    /// GV13c: Eine freie Fassung **auf** dem Horizont beweist nichts (Zeilen gleicher Stelle könnten fehlen): Sie geht auf den Einzelweg, die
    /// Antwort bleibt dieselbe.
    @Test func gv13cFreieFassungAmHorizontGehtAufDenEinzelweg() throws {
        world.row("a1", group: "G", key: "t:A", order: 1)
        let log = FavoriteTestLog()
        let proofs = try scan(["t:A"], rowLimit: 1, log: log)
        #expect(streams(proofs)["t:A"] == "a1" && count(log, "singlePath") == 1)
        let whole = FavoriteTestLog()
        #expect(streams(try scan(["t:A"], log: whole))["t:A"] == "a1" && count(whole, "singlePath") == 0)
    }

    /// Die Katalogzeile des Beweises ist **die** Zeile: Generation, Gruppe, Position und Kennung stehen im Wert.
    @Test func derBeweisNenntDieKatalogzeile() throws {
        world.row("a1", group: "G", key: "t:A", order: 7)
        let proofs = try scan(["t:A"])
        guard case .present(let row, _) = try #require(proofs["t:A"]) else { Issue.record("keine Fassung"); return }
        #expect(row == CatalogRowKey(
            sourceID: world.source, kind: .vod, generation: world.generation, streamID: "a1", groupTitle: "G", importOrder: 7, titleKey: "t:A"
        ))
    }

    // MARK: - GV14, GV7b: Deckel

    /// GV14: 21 unbewiesene Kennungen werfen, 20 laufen. Ein Haufen am Anfang füllt den Block (X ist unbewiesen und zählt mit), danach
    /// folgt je Kennung eine freie Fassung außerhalb des Blocks.
    @Test(arguments: [19, 20]) func gv14EinzelwegIstAufZwanzigBegrenzt(unproven: Int) throws {
        for index in 0..<3 { world.row("x\(index)", group: "H", key: "t:X", order: index) }
        world.hide("H")
        var keys = ["t:X"]
        for index in 0..<unproven {
            world.row("k\(index)", group: "G", key: "t:K\(index)", order: 10 + index)
            keys.append("t:K\(index)")
        }
        if unproven + 1 <= TitleGoneBudget.singlePathCap {
            let proofs = try scan(keys, rowLimit: 3)
            #expect(proofs.count == keys.count && streams(proofs)["t:K0"] == "k0")
        } else {
            #expect(throws: TitleGoneBudget.Exceeded.self) { _ = try scan(keys, rowLimit: 3) }
        }
    }

    /// GV7b: Ein Bestand über dem Deckel wirft `Exceeded` und liefert nie ein Teilergebnis.
    @Test func gv7bUeberDemDeckelWirftStattTeilergebnis() throws {
        for index in 0..<120 { world.row("v\(index)", group: "G", key: "t:\(index)", order: index) }
        let keys = (0..<120).map { "t:\($0)" }
        let proofs = try scan(keys)
        #expect(proofs.count == 120, "Gegenprobe: mit dem Standard-Deckel läuft derselbe Bestand")
        #expect(throws: TitleGoneBudget.Exceeded.self) { _ = try scan(keys, capacity: 4) }
        #expect(throws: TitleGoneBudget.Exceeded.self) { _ = try scan(keys, capacity: 3) }
    }

    // MARK: - Verzeichnisform

    /// GV8 (Verzeichnis): `scanDirectories` gleicht dem ersten Eintrag von `TitleVersionLookup.directoryRows`, auch bei abgeschnittenem Block.
    @Test(arguments: [TitleFreeVersionScan.blockRowLimit, 5, 1]) func gv8VerzeichnisGleichtDemEinzelweg(rowLimit: Int) throws {
        world.dir("d1", group: "G", key: "t:1", order: 1)
        world.dir("d2", group: "H", key: "t:2", order: 2)
        world.dir("d3", group: "G", key: "t:2", order: 3)
        world.dir("d4", group: "L", key: "t:3", order: 4)
        world.dir("d5", title: "### Aktion ###", group: "G", key: "t:4", order: 5)
        // Dieselbe Position und derselbe Serienschlüssel in zwei Gruppen, in „falscher“ Reihenfolge eingefügt.
        world.dir("tie", title: "Tie B", group: "B", key: "t:T", order: 9)
        world.dir("tie", title: "Tie A", group: "A", key: "t:T", order: 9)
        world.hide("H", kind: .series)
        try world.save()
        let context = ModelContext(world.container)
        let locks = world.locked(["L"], kind: .series)
        let read = LockedRead(sourceID: world.source, kind: .series, locks: locks)
        let keys = ["t:1", "t:2", "t:3", "t:4", "t:T", "t:fehlt"]
        try read.run(in: context) { generation, filter in
            let hidden = try ChannelCacheRepository.hiddenKeys(sourceID: world.source, kind: .series, context: context)
            var budget = TitleGoneBudget()
            let found = try TitleFreeVersionScan.scanDirectories(
                keys: keys, scope: .init(sourceID: world.source, activeGeneration: generation), filter: filter,
                hiddenKeys: hidden, budget: &budget, rowLimit: rowLimit, in: context
            )
            let expected = try TitleVersionLookup.directoryRows(
                in: context, sourceID: world.source, titleKeys: keys, generation: generation, filter: filter, hiddenKeys: hidden
            ).compactMapValues(\.first)
            #expect(found == expected)
            #expect(found["t:1"]?.seriesKey == "d1" && found["t:2"]?.seriesKey == "d3")
            #expect(found["t:3"] == nil && found["t:4"] == nil && found["t:fehlt"] == nil)
            #expect(found["t:T"]?.groupTitle == "A" && found["t:T"]?.displayTitle == "Tie A", "kleinste Gruppe bei gleicher Position")
        }
    }
}
#endif
