import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P4c-2 (Plan §26.8 D1 bis D12, §26.15 A5 und A9): der Verzeichnis-Deck-Leser
/// (`ChannelCacheRepository.seriesDirectoryDeck`) für M3U-Serien samt Vertrag gegen das Gruppen-Urteil des Tors
/// (`ContentLockTarget.group`).
@MainActor
@Suite struct SeriesDirectoryDeckTests: DirectoryDeckWorld {
    let source = UUID()
    let generation = UUID()
    let container: ModelContainer
    let key = "n:serie|2020"

    init() throws {
        container = try Self.makeWorldContainer(source: source, generation: generation)
    }

    // MARK: - Grundfall

    @Test func deckEnthaeltDenEinstiegUndDieAndereGruppeMitVollerIdentitaet() async throws {
        dir("serie", group: "Deutsch", order: 1)
        dir("serie", group: "Englisch", order: 2)
        let result = try await deck("serie", group: "Englisch")
        #expect(ids(result) == ["Deutsch/serie", "Englisch/serie"], "gleicher seriesKey in zwei Gruppen ist regulär (D12)")
        #expect(result.deck?.titleKey == key)
        #expect(result.deck?.entry == ref("serie", group: "Englisch"))
        let other = try await deck("serie", group: "Deutsch")
        #expect(other.deck?.entry != result.deck?.entry, "die Identität trägt die Gruppe")
    }

    // MARK: - D1, D2, D3: Stempel und Generation

    @Test func d1NichtAktuellerStempelGibtKeinDeck() async throws {
        dir("a", group: "G", order: 1)
        dir("b", group: "G", order: 2)
        try meta().seriesDirectoryTitleKeyVersion = 0
        #expect(try await deck("a", group: "G") == .ungrouped)
    }

    @Test func d2StempelWechseltWaehrendDerLesungGibtKeinDeck() async throws {
        dir("a", group: "G", order: 1)
        dir("b", group: "G", order: 2)
        try container.mainContext.save()
        let container = self.container
        let flip: @Sendable () -> Void = {
            let context = ModelContext(container)
            if let meta = try? context.fetch(FetchDescriptor<CachedSourceMeta>()).first {
                meta.seriesDirectoryTitleKeyVersion = 0
                try? context.save()
            }
        }
        #expect(try await deck("a", group: "G", probe: .init(afterRows: flip)) == .ungrouped)
    }

    /// Der Stempel wird **vor** den Zeilen gelesen: Ein Wechsel auf „aktuell" nach der ersten Lesung zählt nicht.
    @Test func d2StempelWirdVorDenZeilenGelesen() async throws {
        dir("a", group: "G", order: 1)
        dir("b", group: "G", order: 2)
        try meta().seriesDirectoryTitleKeyVersion = 0
        try container.mainContext.save()
        let container = self.container
        let flip: @Sendable () -> Void = {
            let context = ModelContext(container)
            guard let meta = try? context.fetch(FetchDescriptor<CachedSourceMeta>()).first else { return }
            meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
            try? context.save()
        }
        #expect(try await deck("a", group: "G", probe: .init(beforeEntryRows: flip)) == .ungrouped)
        #expect(ids(try await deck("a", group: "G")) == ["G/a", "G/b"], "Gegenprobe: aktueller Stempel gibt das Deck")
    }

    @Test func d3GenerationswechselLiefertNurDieNeueGeneration() async throws {
        let (old, new) = (UUID(), UUID())
        dir("alt", group: "G", order: 1, generation: old)
        dir("neu", group: "G", order: 2, generation: new)
        dir("neu2", group: "G", order: 3, generation: new)
        let calls = Mutex(0)
        let reader: ChannelFetch.GenerationReader = { _, _ in
            calls.withLock { value -> UUID in
                value += 1
                return value == 1 ? old : new
            }
        }
        #expect(ids(try await deck("neu", group: "G", probe: .init(generationReader: reader))) == ["G/neu", "G/neu2"])
        let unstable: ChannelFetch.GenerationReader = { _, _ in UUID() }
        await #expect(throws: ChannelCacheError.inconsistentRead) {
            _ = try await deck("neu", group: "G", probe: .init(generationReader: unstable))
        }
    }

    // MARK: - D4, D5, D11: Mitgliedschaft und Kennung (A5)

    @Test func d4EinstiegNichtInDerListeGibtKeinDeck() async throws {
        dir("a", group: "G", order: 1)
        dir("b", group: "G", order: 2)
        #expect(try await deck("fremd", group: "G") == .ungrouped)
        #expect(try await deck("a", group: "AndereGruppe") == .ungrouped, "gleicher seriesKey, andere Gruppe")
    }

    /// A5: Die Kennung des Snapshots wird im selben Leseversuch gegen die aktuelle Zeile bestätigt.
    @Test func d5KennungDesEinstiegsGeaendertGibtKeinDeck() async throws {
        dir("a", group: "G", order: 1, key: "n:neu|2021")
        dir("b", group: "G", order: 2)
        #expect(try await deck("a", group: "G") == .ungrouped, "der Snapshot trägt die alte Kennung")
        #expect(ids(try await deck("a", group: "G", titleKey: "n:neu|2021")) == ["G/a"], "Gegenprobe: neue Kennung")
    }

    @Test func d5LeereKennungGibtKeinDeckUndKeinenZugriff() async throws {
        dir("a", group: "G", order: 1, key: "")
        let calls = DeckReadCounter()
        #expect(try await deck("a", group: "G", titleKey: "", probe: .init(generationReader: counting(calls))) == .ungrouped)
        #expect(calls.value == 0)
    }

    @Test func d11FehlendeQuelleGibtKeinDeckGesperrteGruppeBleibtAusgeschlossen() async throws {
        container.mainContext.delete(try meta())
        dir("a", group: "G", order: 1)
        #expect(try await deck("a", group: "G") == .ungrouped)
        #expect(try await deck("a", group: "G", locks: enforced(locked: ["G"])) == .entryExcluded,
                "gesperrt und fehlt sind unterscheidbar (A5)")
    }

    @Test func d11LeereAltgruppeIstDerselbeEimerWieKeineGruppe() async throws {
        dir("a", group: "", order: 1)
        dir("b", group: nil, order: 2)
        let viaNil = try await deck("a", group: nil)
        #expect(viaNil.deck?.versions.count == 2)
        let viaEmpty = try await deck("b", group: "")
        #expect(viaEmpty.deck?.entry == ref("b", group: nil))
        #expect(SeriesDirectoryRef(sourceID: source, groupTitle: "", seriesKey: "x").groupTitle == nil)
    }

    // MARK: - D6: Ausblendung

    @Test func d6AusgeblendeteGruppeErscheintNichtUndMachtDenEinstiegUngruppiert() async throws {
        dir("a", group: "Frei", order: 1)
        dir("b", group: "Versteckt", order: 2)
        dir("c", group: "Frei", order: 3)
        container.mainContext.insert(HiddenGroup(sourceID: source, kind: .series, groupTitle: "Versteckt"))
        #expect(ids(try await deck("a", group: "Frei")) == ["Frei/a", "Frei/c"])
        #expect(try await deck("b", group: "Versteckt") == .ungrouped, "ausgeblendet ist keine Sperre")
    }

    // MARK: - D7: Deckel

    @Test func d7DeckelUndEinstiegAusserhalbDerErsten24() async throws {
        for index in 0..<30 { dir("s\(index)", group: "G\(index % 3)", order: index) }
        let inside = try await deck("s5", group: "G2")
        #expect(inside.deck?.versions.count == TitleVersionLookup.versionCap)
        #expect(try await deck("s29", group: "G2") == .ungrouped, "jenseits des Deckels: keine andere Fassung vorgeben")
    }

    // MARK: - D8, D9: alles gesperrt, Tor, Schalter

    @Test func d8AllesGesperrtSchliesstAusOhneAbfrage() async throws {
        dir("a", group: "G", order: 1)
        let calls = DeckReadCounter()
        let result = try await deck(
            "a", group: "G", locks: .lockEverything, probe: .init(generationReader: counting(calls))
        )
        #expect(result == .entryExcluded)
        #expect(calls.value == 0)
    }

    @Test func d9TorZuOderSchalterAusKeinZugriff() async throws {
        dir("a", group: "G", order: 1)
        dir("b", group: "G", order: 2)
        let calls = DeckReadCounter()
        #expect(try await deck("a", group: "G", open: false, probe: .init(generationReader: counting(calls))) == .ungrouped)
        #expect(try await deck("a", group: "G", enabled: false, probe: .init(generationReader: counting(calls))) == .ungrouped)
        #expect(try await deck("a", group: "G", locks: .lockEverything, open: false) == .ungrouped)
        #expect(calls.value == 0, "unterhalb der Fassade kein Zugriff")
        #expect(ids(try await deck("a", group: "G")) == ["G/a", "G/b"], "Gegenprobe")
    }
}

/// B-908 P4c-2: das Fach für das Verzeichnis-Deck (Muster `TitleDeckSlotTests`).
@Suite struct SeriesDirectoryDeckSlotTests {
    private let source = UUID()

    private func entry(_ key: String = "a") -> SeriesDirectoryRef {
        SeriesDirectoryRef(sourceID: source, groupTitle: "G", seriesKey: key)
    }

    private func stamp(_ key: String = "a", revision: Int = 0, epoch: Int = 0, gate: Int = 0) -> TitleDeckStamp {
        TitleDeckStamp(entry: .directory(entry(key)), revision: revision, catalogEpoch: epoch, gateGeneration: gate)
    }

    private func deck(_ key: String = "a") -> SeriesDirectoryDeck {
        let rows = ["a", "b"].map {
            CachedSeriesSnapshot(
                sourceID: source, groupTitle: "G", seriesKey: $0, displayTitle: "Serie", logoURL: nil, episodeCount: 1
            )
        }
        return SeriesDirectoryDeck(entry: entry(key), titleKey: "n:s|2020", generation: nil, versions: rows)
    }

    private func write(
        _ slot: inout SeriesDirectoryDeckSlot, _ run: Int, _ now: TitleDeckStamp, _ result: SeriesDirectoryDeckResult?,
        cancelled: Bool = false
    ) -> Bool {
        slot.finish(run: run, now: now, result: result, isCancelled: cancelled)
    }

    @Test func beginLeertUndZaehlt() {
        var slot = SeriesDirectoryDeckSlot()
        let first = slot.begin(stamp())
        #expect(write(&slot, first, stamp(), .deck(deck())))
        #expect(slot.deck(now: stamp()) != nil)
        #expect(slot.begin(stamp()) == 2)
        #expect(slot.deck(now: stamp()) == nil)
    }

    @Test func aelterLaufNachJuengeremSchreibtNichts() {
        var slot = SeriesDirectoryDeckSlot()
        let old = slot.begin(stamp())
        let young = slot.begin(stamp())
        #expect(!write(&slot, old, stamp(), .deck(deck())))
        #expect(write(&slot, young, stamp(), .deck(deck())))
    }

    @Test func andererStempelAbbruchFehlerUndFremderEinstiegSchreibenNichts() {
        var slot = SeriesDirectoryDeckSlot()
        let run = slot.begin(stamp())
        #expect(!write(&slot, run, stamp(revision: 1), .deck(deck())), "Sperrzähler")
        #expect(!write(&slot, run, stamp(epoch: 1), .deck(deck())), "Katalogzähler")
        #expect(!write(&slot, run, stamp(gate: 1), .deck(deck())), "Lese-Tor")
        #expect(!write(&slot, run, stamp(), .deck(deck()), cancelled: true), "Abbruch")
        #expect(!write(&slot, run, stamp(), nil), "Lesefehler")
        #expect(!write(&slot, run, stamp(), .ungrouped))
        #expect(!write(&slot, run, stamp(), .entryExcluded))
        #expect(!write(&slot, run, stamp(), .deck(deck("b"))), "Deck eines anderen Einstiegs")
        #expect(slot.deck(now: stamp()) == nil)
    }

    @Test func deckGiltNurUnterDemStempelDesLaufs() {
        var slot = SeriesDirectoryDeckSlot()
        let run = slot.begin(stamp())
        #expect(write(&slot, run, stamp(), .deck(deck())))
        #expect(slot.deck(now: stamp(revision: 1)) == nil)
        #expect(slot.deck(now: stamp(epoch: 1)) == nil)
        #expect(slot.deck(now: stamp("b")) == nil, "anderer Einstieg")
        #expect(slot.deck(now: stamp()) != nil)
    }
}
