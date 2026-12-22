import Foundation
import Synchronization
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P6-1, Plan §30.d TA1 bis TA11: Die Identität eines Titels in einer Liste kommt nur aus dem Anker.
/// Alle Fixtures sind erfunden.
@MainActor
struct TitleListAnchorsTests {
    private let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    // MARK: - TA1

    /// TA1: Betriebsart aus, `.live` und „alles gesperrt" antworten mit `.none`, **ohne** Klammer und ohne Abruf.
    /// Rot, wenn ein Wächter hinter der ersten Abfrage steht: Dann öffnet die Klammer (Marker-Lesung) oder ein Abruf
    /// zählt.
    @Test(arguments: [0, 1, 2]) func ta1WaechterAntwortenOhneEineAbfrage(case caseIndex: Int) throws {
        world.row("a")
        world.row("a", kind: .live)
        let kind: ChannelKind = caseIndex == 1 ? .live : .vod
        let locks: ContentLockSnapshot = caseIndex == 2 ? .lockEverything : .off
        let mode = caseIndex == 0 ? TitleListWorld.ungrouped : TitleListWorld.grouping
        let fetches = TitleListCounter()
        let reads = TitleListCounter()
        let reading = try world.channels(
            [.stored("a")], kind: kind, locks: locks, mode: mode,
            reader: world.countingReader(reads), probe: world.countingProbe(fetches)
        )
        #expect(reading == .none)
        #expect(fetches.value == 0, "kein Abruf")
        #expect(reads.value == 0, "keine Klammer")
    }

    // MARK: - TA2

    /// TA2: 120 Streams: drei Blöcke, vollständiges Ergebnis, Zählnaht 3. Rot bei einem Aufruf ohne Blöcke.
    @Test func ta2HundertzwanzigStreamsDreiBloeckeVollstaendig() throws {
        for index in 0..<120 { world.row("s\(index)", key: "t:\(index % 60)", order: index) }
        let fetches = TitleListCounter()
        let rows = (0..<120).map { TitleListAnchors.Row.stored("s\($0)", "t:\($0 % 60)") }
        let reading = try world.channels(rows, probe: world.countingProbe(fetches))
        #expect(fetches.value == 3)
        #expect(reading.identities.count == 120)
        #expect(reading.identities["s7"] == world.identity("t:7"))
        #expect(reading.identities["s67"] == world.identity("t:7"), "dieselbe Kennung, derselbe Titel")
        #expect(reading.generation == world.generation)
    }

    @Test func ta2DieBlockgroesseIstFuenfzig() {
        #expect(TitleListAnchors.blockSize == 50)
        #expect(TitleListAnchors.blockSize == TitleAnchorCatalog.chunkSize)
    }

    // MARK: - TA3, TA4

    /// TA3: Stempel nicht aktuell: keine Identitäten, und es gibt keinen Abruf der Auflösung. Rot, wenn der Stempel
    /// nicht gelesen wird.
    @Test func ta3NichtAktuellerStempelGibtKeineIdentitaeten() throws {
        world.row("a")
        world.row("b")
        try world.setStamp(0)
        let fetches = TitleListCounter()
        let reading = try world.channels([.stored("a"), .stored("b")], probe: world.countingProbe(fetches))
        #expect(reading.identities.isEmpty)
        #expect(fetches.value == 0)
    }

    /// TA3, Gegenprobe: Mit aktuellem Stempel gibt es Identitäten (der Test oben hängt also am Stempel).
    @Test func ta3GegenprobeAktuellerStempelGibtIdentitaeten() throws {
        world.row("a")
        world.row("b")
        let reading = try world.channels([.stored("a"), .stored("b")])
        #expect(reading.identities.count == 2)
    }

    /// TA4: Der Stempel wechselt zwischen den Lesungen (mitten im ersten Abruf): keine Identitäten. Rot, wenn die
    /// zweite Lesung fehlt.
    @Test func ta4StempelWechseltZwischenDenLesungen() throws {
        world.row("a")
        world.row("b")
        try world.save()
        let reading = try world.channels(
            [.stored("a"), .stored("b")], probe: world.flipStampOnFirstFetch(to: 0)
        )
        #expect(reading.identities.isEmpty)
        #expect(reading.hiddenMark == nil)
    }

    // MARK: - TA5, TA6, TA9

    /// TA5: Zwei Zeilen eines Streams mit verschiedenen Kennungen: keine Identität (der Anker ist uneindeutig).
    /// Der Nachbar-Stream mit einer Kennung behält seine.
    @Test func ta5ZweiKennungenEinesStreamsGebenKeineIdentitaet() throws {
        world.row("zwei", group: "A", key: "t:1", order: 1)
        world.row("zwei", group: "B", key: "t:2", order: 2)
        world.row("eins", group: "A", key: "t:1", order: 3)
        let reading = try world.channels([.stored("zwei", "t:1"), .stored("eins", "t:1")])
        #expect(reading.identities["zwei"] == nil)
        #expect(reading.identities["eins"] == world.identity("t:1"))
    }

    /// TA6 (K1): Eine gespeicherte fremde Kennung auf vorhandenem Anker bekommt keine Identität. Leer oder gleich
    /// bekommt die Kennung des Ankers. Rot, wenn die Kennung des Ankers übernommen wird.
    @Test func ta6GespeicherteFremdeKennungGibtKeineIdentitaet() throws {
        world.row("a", key: "t:1")
        world.row("b", key: "t:1")
        world.row("c", key: "t:1")
        let reading = try world.channels([.stored("a", "t:fremd"), .stored("b", ""), .stored("c", "t:1")])
        #expect(reading.identities["a"] == nil)
        #expect(reading.identities["b"] == world.identity("t:1"))
        #expect(reading.identities["c"] == world.identity("t:1"))
    }

    @Test func ta6EinStreamMitWidersprechendenZeilenBekommtKeineKennung() throws {
        world.row("a", key: "t:1")
        let one = try world.channels([.stored("a", "t:1"), .stored("a", "t:fremd")])
        let other = try world.channels([.stored("a", "t:fremd"), .stored("a", "t:1")])
        #expect(one.identities["a"] == nil)
        #expect(other.identities["a"] == nil)
    }

    /// TA9 (Abweichung 6): Ein Anker ohne Katalogzeile bekommt keine Identität, auch ohne greifende Sperre. Rot, wenn
    /// die gespeicherte Kennung durchgereicht wird.
    @Test func ta9AnkerOhneKatalogzeileGibtKeineIdentitaet() throws {
        world.row("da", key: "t:1")
        let reading = try world.channels([.stored("weg", "t:1"), .stored("da", "t:1")])
        #expect(reading.identities["weg"] == nil)
        #expect(reading.identities["da"] == world.identity("t:1"))
    }

    // MARK: - TA7

    /// TA7: Unter greifender Sperre bekommt ein Stream mit gesperrter Zweitzeile keine Identität; ein freier Stream
    /// schon. Rot, wenn das Zeilen-Urteil statt des strengen Urteils gilt.
    @Test func ta7GesperrteZweitzeileGibtKeineIdentitaet() throws {
        world.row("gemischt", group: "Frei", order: 1)
        world.row("gemischt", group: "Gesperrt", order: 2)
        world.row("rein", group: "Frei", order: 3)
        let rows: [TitleListAnchors.Row] = [.stored("gemischt"), .stored("rein")]
        let locked = try world.channels(rows, locks: world.locked(["Gesperrt"]))
        #expect(locked.identities["gemischt"] == nil)
        #expect(locked.identities["rein"] == world.identity("t:1"))
        let open = try world.channels(rows)
        #expect(open.identities["gemischt"] == world.identity("t:1"), "ohne Sperre ist der Stream frei")
    }

    // MARK: - TA8

    /// TA8: Wechselt die Generation in der Klammer, gibt es einen neuen Versuch, und das Ergebnis stammt aus einer
    /// Generation. Rot, wenn die Klammer fehlt: Dann stammten Zeilen aus der alten Generation.
    @Test func ta8GenerationswechselInDerKlammerNeuerVersuch() throws {
        let (old, new) = (UUID(), UUID())
        world.row("s", key: "t:alt", generation: old)
        world.row("s", key: "t:neu", generation: new)
        let calls = Mutex(0)
        let reader: ChannelFetch.GenerationReader = { _, _ in
            let call = calls.withLock { value -> Int in value += 1; return value }
            return call == 1 ? old : new
        }
        let reading = try world.channels([.stored("s", "t:neu")], reader: reader)
        #expect(reading.generation == new)
        #expect(reading.identities["s"] == world.identity("t:neu"))
    }

    // MARK: - TA10

    /// TA10: `.requireListedRow`: Ein Stream nur in ausgeblendeter Kategorie hat keine Identität; mit zweiter Zeile in
    /// sichtbarer Kategorie hat er eine. `hiddenMark` ist die in der Klammer gelesene Menge. Rot, wenn das
    /// Listing-Bit nicht geprüft wird.
    @Test func ta10NurEineSichtbareZeileGibtEineIdentitaet() throws {
        world.row("versteckt", group: "Weg", order: 1)
        world.row("beide", group: "Weg", order: 2)
        world.row("beide", group: "Sichtbar", order: 3)
        world.row("sichtbar", group: "Sichtbar", order: 4)
        world.hide("Weg")
        let rows: [TitleListAnchors.Row] = [.stored("versteckt"), .stored("beide"), .stored("sichtbar")]
        let listed = try world.channels(rows, listing: .requireListedRow)
        #expect(listed.identities["versteckt"] == nil)
        #expect(listed.identities["beide"] == world.identity("t:1"))
        #expect(listed.identities["sichtbar"] == world.identity("t:1"))
        #expect(listed.hiddenMark == [HiddenGroupKey(sourceID: world.source, kind: .vod, groupTitle: "Weg")])
        // Gegenprobe: Hat der Aufrufer die Zeilen schon gefiltert, zählt die Ausblendung hier nicht.
        let unfiltered = try world.channels(rows, listing: .rowsAreListed)
        #expect(unfiltered.identities["versteckt"] == world.identity("t:1"))
        #expect(unfiltered.hiddenMark == nil)
    }

    @Test func ta10AnbieterMarkerUndPromoTitelZaehlenAlsNichtSichtbar() throws {
        world.row("marker", name: "Testfilm", group: "## Werbung")
        world.row("ok", name: "Testfilm", group: "G")
        let reading = try world.channels([.stored("marker"), .stored("ok")], listing: .requireListedRow)
        #expect(reading.identities["marker"] == nil)
        #expect(reading.identities["ok"] == world.identity("t:1"))
    }

    @Test func ta10DasListingKostetJeBlockEinenZweitenAbruf() throws {
        for index in 0..<60 { world.row("s\(index)", order: index) }
        let rows = (0..<60).map { TitleListAnchors.Row.stored("s\($0)") }
        let plain = TitleListCounter()
        _ = try world.channels(rows, probe: world.countingProbe(plain))
        let listed = TitleListCounter()
        _ = try world.channels(rows, listing: .requireListedRow, probe: world.countingProbe(listed))
        #expect(plain.value == 2)
        #expect(listed.value == 4)
    }

    // MARK: - TA11

    /// TA11: `identities` in der Klammer des Aufrufers öffnet keine eigene Klammer. Eine Klammer liest die Marker
    /// vorher und nachher (zwei Lesungen je Versuch); käme eine zweite dazu, wären es vier. Rot bei eigener Klammer.
    @Test func ta11IdentitiesOeffnetKeineEigeneKlammer() throws {
        world.row("a")
        world.row("b", key: "t:2")
        try world.save()
        let reads = TitleListCounter()
        let context = ModelContext(world.container)
        let read = LockedRead(
            sourceID: world.source, kind: .vod, locks: .off, generationReader: world.countingReader(reads)
        )
        let keys = try read.run(in: context) { generation, filter in
            try TitleListAnchors.identities(
                rows: [.stored("a"), .stored("b", "t:2")],
                scope: ChannelFetch.Scope(sourceID: world.source, kind: .vod, activeGeneration: generation),
                filter: filter, hiddenKeys: nil, in: context
            )
        }
        #expect(keys == ["a": "t:1", "b": "t:2"])
        #expect(reads.value == 2, "genau ein Versuch der Klammer des Aufrufers")
    }

    /// TA11: Generation und Filter stammen aus der Klammer des Aufrufers. Die Zeilen der Klammer-Generation tragen eine
    /// andere Kennung als die der aktiven Generation des Speichers; ein Weg mit eigener Klammer läse die aktive.
    @Test func ta11ZeilenStammenAusDerGenerationDerKlammerDesAufrufers() throws {
        let other = UUID()
        world.row("s", key: "t:aktiv")
        world.row("s", key: "t:klammer", generation: other)
        try world.save()
        let context = ModelContext(world.container)
        let keys = try TitleListAnchors.identities(
            rows: [.stored("s", "t:klammer")],
            scope: ChannelFetch.Scope(sourceID: world.source, kind: .vod, activeGeneration: other),
            filter: .open(sourceID: world.source, kind: .vod), hiddenKeys: nil, in: context
        )
        #expect(keys == ["s": "t:klammer"])
    }

    // MARK: - Verzeichnis (M3U)

    private func directories(
        _ refs: [SeriesDirectoryRef], locks: ContentLockSnapshot = .off,
        listing: TitleListAnchors.Listing = .rowsAreListed, probe: TitleListAnchors.Probe? = nil
    ) throws -> [SeriesDirectoryRef: TitleListIdentity] {
        try directoryReading(refs, locks: locks, listing: listing, probe: probe).identities
    }

    private func directoryReading(
        _ refs: [SeriesDirectoryRef], locks: ContentLockSnapshot = .off,
        listing: TitleListAnchors.Listing = .rowsAreListed, probe: TitleListAnchors.Probe? = nil
    ) throws -> TitleListAnchors.DirectoryReading {
        try world.save()
        let context = ModelContext(world.container)
        return try TitleListAnchors.Probe.$current.withValue(probe) {
            try TitleListAnchors.directories(
                in: context, refs: refs, sourceID: world.source, locks: locks,
                mode: TitleListWorld.grouping, listing: listing
            )
        }
    }

    private func ref(_ key: String, group: String? = "G") -> SeriesDirectoryRef {
        SeriesDirectoryRef(sourceID: world.source, groupTitle: group, seriesKey: key)
    }

    /// Die Kennung ist die der Verzeichniszeile, unter dem Verzeichnis-Stempel; leer, gesperrt, ausgeblendet und
    /// ohne Zeile gibt es keine Identität.
    @Test func verzeichnisIdentitaetKommtAusDerVerzeichniszeile() throws {
        world.dir("s1", key: "t:1")
        world.dir("s2", group: "H", key: "t:1")
        world.dir("leer", key: "")
        world.dir("gesperrt", group: "Gesperrt", key: "t:3")
        world.dir("versteckt", group: "Weg", key: "t:4")
        world.hide("Weg", kind: .series)
        let refs = [ref("s1"), ref("s2", group: "H"), ref("leer"), ref("gesperrt", group: "Gesperrt"),
                    ref("versteckt", group: "Weg"), ref("nirgends")]
        let own = try directories(refs, locks: world.locked(["Gesperrt"], kind: .series))
        #expect(own[ref("s1")] == world.identity("t:1", kind: .series))
        #expect(own[ref("s2", group: "H")] == world.identity("t:1", kind: .series))
        #expect(own[ref("leer")] == nil)
        #expect(own[ref("gesperrt", group: "Gesperrt")] == nil)
        #expect(own[ref("nirgends")] == nil)
        #expect(own[ref("versteckt", group: "Weg")] != nil, "der Aufrufer hat die Zeile schon gefiltert")
        let listed = try directories(refs, locks: world.locked(["Gesperrt"], kind: .series), listing: .requireListedRow)
        #expect(listed[ref("versteckt", group: "Weg")] == nil)
        #expect(listed[ref("s1")] != nil)
    }

    @Test func verzeichnisWaechterStempelUndAbrufe() throws {
        world.dir("s1", key: "t:1")
        let counter = TitleListCounter()
        let none = try { () throws -> TitleListAnchors.DirectoryReading in
            try world.save()
            let context = ModelContext(world.container)
            return try TitleListAnchors.Probe.$current.withValue(world.countingProbe(counter)) {
                try TitleListAnchors.directories(
                    in: context, refs: [ref("s1")], sourceID: world.source, locks: .lockEverything,
                    mode: TitleListWorld.grouping, listing: .rowsAreListed
                )
            }
        }()
        #expect(none == .none)
        #expect(counter.value == 0)
        let off = try TitleListAnchors.directories(
            in: ModelContext(world.container), refs: [ref("s1")], sourceID: world.source, locks: .off,
            mode: TitleListWorld.ungrouped, listing: .rowsAreListed
        )
        #expect(off == .none)
        let meta = try #require(try world.container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        meta.seriesDirectoryTitleKeyVersion = 0
        #expect(try directories([ref("s1")]).isEmpty, "Verzeichnis-Stempel nicht aktuell")
    }
}

// MARK: - Verzeichnis-Stempel

extension TitleListAnchorsTests {
    /// Verzeichnis, Stempel nicht aktuell: keine Identitäten und **kein Abruf**. Rot, wenn die erste Stempel-Lesung
    /// fehlt (die zweite verwürfe das Ergebnis, aber erst nach dem Abruf).
    @Test func verzeichnisNichtAktuellerStempelKostetKeinenAbruf() throws {
        world.dir("s1", key: "t:1")
        try world.save()
        TitleListWorld.setDirectoryStamp(0, container: world.container)
        let counter = TitleListCounter()
        let result = try directories([ref("s1")], probe: world.countingProbe(counter))
        #expect(result.isEmpty)
        #expect(counter.value == 0)
    }

    /// Verzeichnis, Stempel wechselt mitten im Abruf: keine Identitäten. Rot, wenn die zweite Stempel-Lesung fehlt.
    @Test func verzeichnisStempelWechseltMittenImLauf() throws {
        world.dir("s1", key: "t:1")
        world.dir("s2", key: "t:1", order: 1)
        let counter = TitleListCounter()
        let flip = world.flipDirectoryStampOnFirstFetch(to: 0)
        let result = try directories([ref("s1"), ref("s2")], probe: TitleListAnchors.Probe(read: {
            counter.hit()
            flip.read?()
        }))
        #expect(counter.value >= 1, "der Haken hat den Stempel wirklich umgestellt")
        #expect(result.isEmpty)
    }

    /// F6: Das Verzeichnis ruft in Blöcken zu 50 ab (120 Serien: drei Abrufe, vollständig), nicht je Serie. Rot bei
    /// Einzelabruf oder zu großem Block.
    @Test func verzeichnisRuftInBloeckenAb() throws {
        var refs: [SeriesDirectoryRef] = []
        for index in 0..<120 {
            let key = "s\(index)"
            world.dir(key, key: "t:\(index)", order: index)
            refs.append(ref(key))
        }
        let counter = TitleListCounter()
        let reading = try directoryReading(refs, probe: world.countingProbe(counter))
        #expect(reading.identities.count == 120)
        #expect(counter.value == 3)
        #expect(reading.generation == world.generation)
    }

    /// F6: Mit `.requireListedRow` trägt das Ergebnis die in der Klammer gelesene Ausblendungsmenge als Lesemarke,
    /// sonst `nil`. Rot, wenn die Marke fehlt oder auch ohne Listing gelesen wird.
    @Test func verzeichnisTraegtDieLesemarkeNurMitListing() throws {
        world.dir("s1", key: "t:1")
        world.dir("versteckt", group: "Weg", key: "t:2")
        world.hide("Weg", kind: .series)
        let refs = [ref("s1"), ref("versteckt", group: "Weg")]
        let listed = try directoryReading(refs, listing: .requireListedRow)
        #expect(listed.hiddenMark == [HiddenGroupKey(sourceID: world.source, kind: .series, groupTitle: "Weg")])
        #expect(listed.identities[ref("versteckt", group: "Weg")] == nil)
        #expect(listed.identities[ref("s1")] != nil)
        #expect(try directoryReading(refs).hiddenMark == nil)
    }
}
