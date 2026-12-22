#if DEBUG
import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P6-3a, Plan §30.d N1-L2 und Grenzliste: Serien in beiden Formen (Xtream-Stream und M3U-Verzeichnis) in **einer**
/// Faltung. Alle Fixtures sind erfunden.
@MainActor
struct TitleFavoriteListingSeriesTests {
    private let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    // MARK: - N1-L2

    /// Eine Quelle mit einer Xtream-Serie und einer M3U-Serie desselben Titels.
    private func seriesWorld() {
        world.row("x", name: "Testserie", key: "t:7", kind: .series)
        world.dir("m", title: "Testserie", key: "t:7")
        world.star("x", kind: .series, at: 100)
        world.star("", kind: .series, at: 200, seriesKey: "m", group: "G")
    }

    /// Dieselbe Quelle, aber zwei **verschiedene** Titel: die Xtream-Serie `x` (älter) und die M3U-Serie `m` (neuer).
    private func distinctSeriesWorld() {
        world.row("x", name: "Testserie", key: "t:7", kind: .series)
        world.dir("m", title: "Andere Serie", key: "t:8")
        world.star("x", kind: .series, at: 100)
        world.star("", kind: .series, at: 200, seriesKey: "m", group: "G")
    }

    /// Ohne Eingriff tragen beide Formen dieselbe Identität und sind **ein** Eintrag. Vertreter ist die
    /// früheste Zeile, beide Zeilen sind Mitglieder (zwei Decks, FL-V je Deck). Rot bei zwei getrennten Faltungen.
    @Test func n1L2OhneEingriffVerschmelzenBeideFormenZuEinemEintrag() async throws {
        seriesWorld()
        let reading = try await world.listing(kind: .series)
        #expect(reading.entries.count == 1)
        #expect(reading.entries[0].identity == world.identity("t:7", kind: .series))
        #expect(reading.entries[0].representative == .stream("x"))
        #expect(reading.entries[0].memberIDs.count == 2)
        #expect(reading.entries[0].sortDate == Date(timeIntervalSince1970: 100))
        #expect(reading.hiddenMark == [])
    }

    /// Die Reihenfolge ist über beide Formen „zuletzt favorisiert zuerst“, gebündelt und mit Betriebsart
    /// aus (dann wie der Basisleser, ohne Identität). Rot bei Verkettung zweier getrennt geordneter Listen.
    @Test(arguments: [true, false]) func serienMischlisteBleibtNachDatumGeordnet(grouped: Bool) async throws {
        distinctSeriesWorld()
        let reading = try await world.listing(
            kind: .series, mode: grouped ? TitleListWorld.grouping : TitleListWorld.ungrouped
        )
        #expect(reading.entries.map(\.representative) == [.series(seriesKey: "m", groupTitle: "G"), .stream("x")])
        #expect(reading.entries.allSatisfy { ($0.identity != nil) == grouped })
        #expect(reading.channels.map(\.streamID) == ["x"])
        #expect(reading.series.map(\.seriesKey) == ["m"])
    }

    /// Betriebsart aus: derselbe Titel in beiden Formen bleibt zwei Karten (heutiger Tab, keine Verschmelzung).
    @Test func betriebsartAusVerschmilztNicht() async throws {
        seriesWorld()
        let reading = try await world.listing(kind: .series, mode: TitleListWorld.ungrouped)
        #expect(reading.entries.map(\.representative) == [.series(seriesKey: "m", groupTitle: "G"), .stream("x")])
        #expect(reading.entries.allSatisfy { $0.identity == nil && $0.memberIDs.count == 1 })
        #expect(reading.hiddenMark == nil)
    }

    /// N1-L2 (a'): Die Ausblendung ändert sich **während** der einen Klammer (Plan §30.r.2.2 Regel 3, §30.r.11.1: Es gibt keine zweite
    /// Verzeichnis-Klammer, deren Marke abweichen könnte): Beide Formen tragen ihre Identität aus derselben Klammer und verschmelzen; die
    /// Lesung trägt die Marke der Klammer, nicht die spätere (die App vergleicht sie mit einer frischen und wiederholt). Rot, wenn die
    /// Marke nach der Klammer neu gelesen wird.
    @Test func n1L2aAusblendungWaehrendDerEinenKlammer() async throws {
        seriesWorld()
        try world.save()
        let container = world.container
        let source = world.source
        let hits = TitleListCounter()
        let probe = TitleListAnchors.Probe(read: {
            hits.hit()
            // Der zweite Abruf liegt in der Klammer, nach dem Lesen ihrer Marke.
            guard hits.value == 2 else { return }
            let context = ModelContext(container)
            context.insert(HiddenGroup(sourceID: source, kind: .series, groupTitle: "Weg"))
            try? context.save()
        })
        let reading = try await world.listing(kind: .series, probe: probe)
        #expect(reading.entries.count == 1, "beide Formen in einer Klammer: ein Eintrag")
        #expect(reading.entries[0].identity == world.identity("t:7", kind: .series))
        #expect(reading.entries[0].memberIDs.count == 2)
        #expect(reading.hiddenMark == [], "die Marke der Klammer, nicht die spätere")
    }

    /// N1-L2 (b'), F-13: Wechselt die Generation **während** der einen Klammer, wiederholt sie; das Ergebnis stammt ganz aus der neuen
    /// Generation und mischt nichts aus der alten. Die Xtream-Fassung `x` hat dort keine Katalogzeile (nicht gezeigt), die M3U-Zeile
    /// `m` trägt ihre Identität. Rot, wenn die Wiederholung entfällt (dann trüge die Lesung die alte Generation).
    @Test func n1L2bGenerationWechseltWaehrendDerEinenKlammer() async throws {
        seriesWorld()
        let other = UUID()
        world.container.mainContext.insert(CachedSeries(
            sourceID: world.source, groupTitle: "G", seriesKey: "m", displayTitle: "Testserie",
            importOrder: 0, generation: other, titleKey: "t:7"
        ))
        try world.save()
        let container = world.container
        let hits = TitleListCounter()
        // Abruf 1 und 2 gehören zur Auflösung der Stream-Zeilen, Abruf 3 zu den Verzeichnis-Identitäten: alle in der einen Klammer.
        let probe = TitleListAnchors.Probe(read: {
            hits.hit()
            guard hits.value == 3 else { return }
            let context = ModelContext(container)
            guard let meta = try? context.fetch(FetchDescriptor<CachedSourceMeta>()).first else { return }
            meta.setActiveChannelGeneration(other, for: .series)
            try? context.save()
        })
        let reading = try await world.listing(kind: .series, probe: probe)
        #expect(reading.generation == other, "die Generation der wiederholten Klammer")
        #expect(reading.entries.map(\.representative) == [.series(seriesKey: "m", groupTitle: "G")])
        #expect(reading.entries[0].identity == world.identity("t:7", kind: .series))
        #expect(reading.channels.isEmpty, "nichts aus der alten Generation")
        #expect(reading.hiddenMark == [])
    }

    /// N1-L2 (c'): Der Kennungs-Stempel der Stream-Form ist nicht aktuell: Es gibt **keinen halben Stand** (Plan §30.r.2.2 Regel 3): Auch
    /// die M3U-Zeile bekommt keine Identität, die Lesung ist ungebündelt (ohne Marke und Generation), die Formen verschmelzen nicht.
    @Test func n1L2StempelDerStreamFormNichtAktuellKeinHalberStand() async throws {
        seriesWorld()
        try world.setStamp(0, kind: .series)
        let reading = try await world.listing(kind: .series)
        let byAnchor = AnchorIndex(reading.entries)
        #expect(reading.entries.count == 2)
        #expect(byAnchor[.stream("x")]?.identity == nil)
        #expect(byAnchor[.series(seriesKey: "m", groupTitle: "G")]?.identity == nil)
        #expect(reading.generation == nil && reading.hiddenMark == nil)
    }

    // MARK: - Grenzliste: M3U unter Sperre, Mischzeile

    /// M3U-Fassung in **gesperrter** Kategorie unter greifender Sperre: kein Eintrag, nie Mitglied; die freie Fassung
    /// desselben Titels bleibt ein Eintrag mit genau einem Mitglied. Rot, wenn die Sperre im Zusammenbau nicht greift.
    @Test func m3uFassungInGesperrterKategorieIstKeinEintragUndKeinMitglied() async throws {
        world.dir("s1", group: "G1", key: "t:9")
        world.dir("s1", group: "Gesperrt", key: "t:9")
        let free = world.star("", kind: .series, at: 100, seriesKey: "s1", group: "G1")
        world.star("", kind: .series, at: 200, seriesKey: "s1", group: "Gesperrt")
        let reading = try await world.listing(kind: .series, locks: world.locked(["Gesperrt"], kind: .series))
        #expect(reading.series.map(\.groupTitle) == ["G1"])
        #expect(reading.entries.map(\.representative) == [.series(seriesKey: "s1", groupTitle: "G1")])
        #expect(reading.entries[0].identity == world.identity("t:9", kind: .series))
        #expect(reading.entries[0].memberIDs == [free.id])
    }

    /// Mischzeile (Serienschlüssel **und** Stream-Kennung gefüllt): nie Mitglied, eigene Karte ohne Identität. Rot, wenn
    /// die Verzeichnisform nicht verlangt wird. Gegenprobe: die kanonische Verzeichniszeile trägt die Identität.
    @Test func mischzeileIstEigeneKarteOhneIdentitaet() async throws {
        world.dir("m", title: "Testserie", key: "t:7")
        let mixed = world.star("x", kind: .series, at: 100, seriesKey: "m", group: "G")
        let reading = try await world.listing(kind: .series)
        #expect(reading.entries.count == 1)
        #expect(reading.entries[0].identity == nil)
        #expect(reading.entries[0].memberIDs == [mixed.id])
    }

    @Test func kanonischeVerzeichniszeileTraegtDieIdentitaet() async throws {
        world.dir("m", title: "Testserie", key: "t:7")
        world.star("", kind: .series, at: 100, seriesKey: "m", group: "G")
        let reading = try await world.listing(kind: .series)
        #expect(reading.entries.count == 1)
        #expect(reading.entries[0].identity == world.identity("t:7", kind: .series))
    }
}
#endif
