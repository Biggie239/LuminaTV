#if DEBUG
import Foundation
import SwiftData
import Synchronization
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 G1b, Plan §30.r.11 (GV1 bis GV6, GV9 bis GV12): Die **eine Gruppenlesung** der Favoriten-Titel. Alle Fixtures sind erfunden;
/// Ordnung nur über Zähler, Nähte und Quittungen, nie über Wartezeiten.
@MainActor
extension TitleListWorld {
    /// Das Schreib-Tor als Wert (nur Tests): offen oder zu, mit der Generation dieser Lesung.
    static func writeGate(open: Bool) -> TitleGroupingReleaseGate.Snapshot {
        TitleGroupingReleaseGate.$testOverride.withValue(open) { TitleGroupingReleaseGate.snapshot }
    }

    /// Die Betriebsart mit Lese-Tor offen und dem verlangten Schreib-Tor.
    static func star(writeOpen: Bool = true) -> TitleStarMode {
        TitleStarMode(mode: grouping, writeGate: writeGate(open: writeOpen))
    }

    /// Eine Gruppenlesung dieser Quelle.
    func group(
        kind: ChannelKind = .vod, locks: ContentLockSnapshot = .off, star: TitleStarMode = TitleListWorld.star(),
        demand: TitleFavoriteGroupDemand = .cards(limit: nil), cards: TitleListAnchors.CardRequest? = nil,
        goneProbe: TitleFavoriteGoneRead.Probe? = nil, probe: TitleListAnchors.Probe? = nil,
        seams: ChannelCacheRepository.FavoriteListingSeams = .init()
    ) async throws -> TitleFavoriteGroupReading {
        try save()
        let repository = self.repository
        let request = TitleFavoriteGroupRequest(
            sourceID: source, kind: kind, locks: locks, star: star, demand: demand, cards: cards
        )
        return try await TitleListAnchors.Probe.$current.withValue(probe) {
            try await TitleFavoriteGoneRead.Probe.$current.withValue(goneProbe) {
                try await repository.titleFavoriteGroup(request, seams: seams)
            }
        }
    }
}

/// Alles, was die Ausgabe einer Lesung ausmacht, ohne Betriebsart und Gone-Zustand (die dürfen sich unterscheiden).
private struct GroupOutput: Equatable {
    let stand: TitleFavoriteStand?
    let listing: TitleFavoriteListing.Reading
    let rowIdentities: [UUID: TitleListIdentity]
    let representatives: [String: CatalogRowKey]
    let titles: Set<GridFormIdentity>
    let cardIdentities: TitleListAnchors.CardIdentities?
    let count: Int

    init(_ reading: TitleFavoriteGroupReading) {
        stand = reading.stand
        listing = reading.listing
        rowIdentities = reading.rowIdentities
        representatives = reading.representatives
        titles = reading.titles
        cardIdentities = reading.cardIdentities
        count = reading.count
    }
}

@MainActor
struct TitleFavoriteGroupTests {
    fileprivate let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    private func count(_ log: FavoriteTestLog, _ step: String) -> Int { log.all.filter { $0 == step }.count }

    /// Eine Serie in beiden Formen: ein gezeigtes Verzeichnis-Mitglied, eine entfernte Stream-Fassung und eine entfernte Verzeichnis-Fassung
    /// desselben Titels.
    private func seriesBothForms() {
        world.stampDerivation()
        world.row("y", name: "Testserie", key: "t:7", kind: .series, order: 1)
        world.dir("d1", group: "G", key: "t:7", order: 1)
        world.star("", kind: .series, at: 300, seriesKey: "d1", group: "G")
        world.star("x", kind: .series, at: 200, storedKey: "t:7")
        world.star("", kind: .series, at: 100, storedKey: "t:7", seriesKey: "dx", group: "G")
    }

    /// Ein Film mit gezeigter und entfernter Fassung und ein Film nur mit entfernter Fassung.
    private func movies() {
        world.row("a", key: "t:1", order: 1)
        world.row("b", key: "t:2", order: 2)
        world.star("a", at: 200)
        world.star("y", at: 100, storedKey: "t:2")
    }

    // MARK: - GV1: ein Stand

    /// Eine Marker-Folge je Lesung der Klammer (vorher, nachher): `values[i]` ist die i-te Antwort.
    private func sequence(_ values: [UUID?], counter: TitleListCounter) -> ChannelFetch.GenerationReader {
        let next = Mutex(0)
        return { _, _ in
            counter.hit()
            return next.withLock { index in
                defer { index += 1 }
                return values[min(index, values.count - 1)]
            }
        }
    }

    /// GV1: Wechselt der Marker vor oder nach dem Rumpf, wiederholt die Klammer; das Ergebnis stammt aus genau einer Generation (der
    /// stabilen), nichts aus dem verworfenen Versuch bleibt. Die Zählnaht nennt die Wiederholung genau einmal.
    @Test(arguments: [0, 1]) func gv1EinStandMarkerWechseltVorOderNachDerLesung(case index: Int) async throws {
        movies()
        let control = try await world.group()
        let other = UUID()
        let reader = [
            [world.generation, other, world.generation, world.generation],
            [other, world.generation, world.generation, world.generation]
        ][index]
        let log = FavoriteTestLog()
        let counter = TitleListCounter()
        let reading = try await world.group(
            goneProbe: world.stepLog(log), seams: .init(generationReader: sequence(reader, counter: counter))
        )
        #expect(count(log, "retry") == 1, "genau eine Wiederholung der Klammer")
        #expect(reading.stand?.generation == world.generation)
        #expect(GroupOutput(reading) == GroupOutput(control), "kein Rest aus dem verworfenen Versuch")
        #expect(reading.gone == .included && counter.value == 4)
    }

    /// GL8' (Plan §30.r.11.1): Ändert sich die Ausblendung **während** der einen Klammer, trägt die Lesung die Marke aus der Klammer —
    /// nicht die spätere; die App vergleicht sie mit einer frischen und wiederholt. Beide Formen tragen ihre Identität aus derselben Klammer.
    @Test func gl8AusblendungWaehrendDerKlammerMarkeStammtAusDerKlammer() async throws {
        world.stampDerivation()
        world.row("x", name: "Testserie", key: "t:7", kind: .series)
        world.dir("m", title: "Testserie", key: "t:7")
        world.star("x", kind: .series, at: 100)
        world.star("", kind: .series, at: 200, seriesKey: "m", group: "G")
        let container = world.container
        let source = world.source
        let probe = world.onFirstFetch {
            let context = ModelContext(container)
            context.insert(HiddenGroup(sourceID: source, kind: .series, groupTitle: "Zzz"))
            try? context.save()
        }
        let reading = try await world.group(kind: .series, probe: probe)
        #expect(reading.stand?.hiddenMark == [], "die Marke der Klammer, nicht die spätere")
        let fresh = try ModelContext(world.container).fetch(FetchDescriptor<HiddenGroup>())
        #expect(fresh.count == 1, "die Ausblendung ist inzwischen im Store: die App sieht den Unterschied")
        #expect(fresh.first?.groupTitle == "Zzz")
        #expect(reading.listing.entries.count == 1, "beide Formen in einer Klammer: ein Eintrag")
        #expect(reading.listing.entries[0].identity == world.identity("t:7", kind: .series))
    }

    // MARK: - GV2: Stempel

    /// GV2: Kippt der Kennungs-Stempel mitten in der Lesung, ist der Stand `nil`: ungebündelt, nie Identität, nie Gone. Das ist die Lesung
    /// der Basisleser. Rot, wenn der Stempel nach der Lesung nicht mehr geprüft wird.
    @Test func gv2StempelKipptMittendrinUngebuendelt() async throws {
        movies()
        let control = try await world.group()
        #expect(control.stand != nil && !control.rowIdentities.isEmpty)
        let flipped = try await world.group(probe: world.flipStampOnFirstFetch(to: 0))
        let base = try await world.listing(mode: TitleListWorld.ungrouped)
        #expect(flipped.stand == nil && flipped.rowIdentities.isEmpty && flipped.titles.isEmpty)
        #expect(flipped.gone == .notRead)
        #expect(flipped.listing == base, "die Lesung der Basisleser")
    }

    /// GV2 (Verzeichnisform): Dasselbe für den Verzeichnis-Stempel der M3U-Serie in der **einen** Klammer.
    @Test func gv2VerzeichnisStempelKipptMittendrinUngebuendelt() async throws {
        world.stampDerivation()
        world.dir("m", title: "Testserie", key: "t:7")
        world.star("", kind: .series, at: 200, seriesKey: "m", group: "G")
        let control = try await world.group(kind: .series)
        #expect(control.stand != nil && control.listing.entries[0].identity != nil)
        let flipped = try await world.group(kind: .series, probe: world.flipDirectoryStampOnFirstFetch(to: 0))
        #expect(flipped.stand == nil && flipped.listing.entries[0].identity == nil && flipped.listing.hiddenMark == nil)
    }

    /// GV2b: Eine offene Verzeichnis-Heilung heißt bei entfernten Fassungen `stand == nil` (ein Anker, den das Verzeichnis heute nicht
    /// führt, wäre nicht „entfernt“, sondern noch nicht neu gebaut). Ohne entfernte Fassungen (Schreib-Tor zu) bleibt die Lesung gebündelt.
    @Test func gv2bHeilungOffenKeinStandBeiEntferntenFassungen() async throws {
        world.dir("d1", group: "G", key: "t:9", order: 1)
        world.star("", kind: .series, at: 200, seriesKey: "d1", group: "G")
        world.star("", kind: .series, at: 100, storedKey: "t:9", seriesKey: "dx", group: "G")
        let open = try await world.group(kind: .series)
        #expect(open.stand == nil && open.gone == .notRead, "Heilung offen: ungebündelt")
        let closed = try await world.group(kind: .series, star: TitleListWorld.star(writeOpen: false))
        #expect(closed.stand != nil && closed.listing.entries[0].identity != nil, "ohne Gone-Teil gilt die Heilung nicht")
        world.stampDerivation()
        let healed = try await world.group(kind: .series)
        #expect(healed.stand != nil && healed.gone == .included && healed.listing.entries[0].memberIDs.count == 2)
    }

    // MARK: - GV3, GV4: Gruppenfehler und Abbruch

    /// GV3 (P2-6, E46): Scheitert irgendein Schritt des Gone-Teils **einer** der beiden Formen, gilt die ganze Gruppe ohne entfernte
    /// Fassungen: Die Ausgabe (Einträge, Ursprünge, Vertreter, Mitglieder, Daten, Titelmarken, Zeilenidentitäten, Zähler) gleicht der
    /// Lesung mit geschlossenem Schreib-Tor. Rot, wenn schon vor dem Erfolg beider Formen gefaltet wird.
    @Test(arguments: [
        TitleFavoriteGoneRead.Step.streamBlock, .versionBlock, .anchorRound, .directoryLookup
    ]) func gv3GruppenfehlerJedesSchrittsBeiderFormen(step: TitleFavoriteGoneRead.Step) async throws {
        seriesBothForms()
        let ok = try await world.group(kind: .series, demand: .titles)
        #expect(ok.gone == .included && ok.listing.entries[0].memberIDs.count == 3, "Kontrolle: ohne Fehler zählen beide Formen")
        let baseline = try await world.group(kind: .series, star: TitleListWorld.star(writeOpen: false), demand: .titles)
        let failing = try await world.group(
            kind: .series, demand: .titles, goneProbe: TitleFavoriteGoneRead.Probe(failOn: step)
        )
        #expect(failing.gone == .failed(.read))
        #expect(GroupOutput(failing) == GroupOutput(baseline), "Gruppenfehler = Lesung ohne entfernte Fassungen")
    }

    /// GV3 (nur entfernte Verzeichnis-Fassung): Auch der Fassungs-Beweis der Verzeichnisform ist Teil des Gruppenfehlers.
    @Test func gv3VerzeichnisFassungsbeweisScheitertGruppenfehler() async throws {
        world.stampDerivation()
        world.dir("d1", group: "G", key: "t:9", order: 1)
        world.star("", kind: .series, at: 100, storedKey: "t:9", seriesKey: "dx", group: "G")
        #expect(try await world.group(kind: .series).listing.entries.count == 1)
        let baseline = try await world.group(kind: .series, star: TitleListWorld.star(writeOpen: false))
        let failing = try await world.group(kind: .series, goneProbe: TitleFavoriteGoneRead.Probe(failOn: .versionBlock))
        #expect(failing.gone == .failed(.read) && failing.listing.entries.isEmpty)
        #expect(GroupOutput(failing) == GroupOutput(baseline))
    }

    /// GV4: Ein Abbruch an einem beliebigen Schritt wird geworfen, nie zu einem Gruppenfehler. Rot, wenn nach dem Gone-Teil nicht mehr auf
    /// Abbruch geprüft wird oder der Fehlerzweig einen Abbruch als Lesefehler wertet.
    @Test(arguments: [
        TitleFavoriteGoneRead.Step.streamBlock, .versionBlock, .versionKey, .anchorRound, .anchorResolve, .directoryLookup
    ]) func gv4AbbruchWirdGeworfenNieGruppenfehler(step: TitleFavoriteGoneRead.Step) async throws {
        seriesBothForms()
        let probe = TitleFavoriteGoneRead.Probe(read: { reached in
            if reached == step { withUnsafeCurrentTask { $0?.cancel() } }
        })
        let world = self.world
        let task = Task { @MainActor in try await world.group(kind: .series, goneProbe: probe) }
        do {
            let reading = try await task.value
            Issue.record("Abbruch an \(step) ging als Ergebnis durch: \(reading.gone)")
        } catch is CancellationError {
            // erwartet
        }
    }

    /// GV7b' (L-55): Ist das Budget verbraucht, ist das ein Gruppenfehler: `removed` leer, Ausgabe wie ohne Schreib-Tor. Die Lesung kostet
    /// genau drei Abrufe (Anker-Block, Fassungsblock, Anker-Runde).
    @Test func gv7bBudgetUeberschrittenIstGruppenfehler() async throws {
        movies()
        let baseline = try await world.group(star: TitleListWorld.star(writeOpen: false))
        let exact = try await world.group(seams: .init(goneBudgetCapacity: 3))
        #expect(exact.gone == .included, "drei Abrufe passen")
        let tight = try await world.group(seams: .init(goneBudgetCapacity: 2))
        #expect(tight.gone == .failed(.budget))
        #expect(GroupOutput(tight) == GroupOutput(baseline))
    }

    /// GV7c: Eine Wiederholung der Klammer ist ein Abruf mehr im Budget: Zwei Versuche zu je drei Abrufen und die Wiederholung selbst
    /// passen nicht in sechs, wohl in sieben. Rot, wenn die Wiederholung nichts kostet.
    @Test func gv7cWiederholungKostetBudget() async throws {
        movies()
        let flip: [UUID?] = [world.generation, UUID(), world.generation, world.generation]
        let six = try await world.group(
            seams: .init(generationReader: sequence(flip, counter: TitleListCounter()), goneBudgetCapacity: 6)
        )
        #expect(six.gone == .failed(.budget))
        let seven = try await world.group(
            seams: .init(generationReader: sequence(flip, counter: TitleListCounter()), goneBudgetCapacity: 7)
        )
        #expect(seven.gone == .included)
    }

    // MARK: - GV5, GV6: Sperre und Tor

    /// GV5: Unter greifender Sperre liest der Gone-Teil nie (Zählnaht 0, `.notRead`), die Lesung bleibt gebündelt; bei „alles gesperrt“ ist
    /// sie ungebündelt und liest keinen Anker. Rot, wenn der Wächter hinter die erste Abfrage rutscht.
    @Test func gv5SperreLiestKeinenGoneTeil() async throws {
        world.row("b", group: "Frei", key: "t:1", order: 1)
        world.row("c", group: "Gesperrt", key: "t:1", order: 2)
        world.star("b", at: 200)
        world.star("x", at: 100, storedKey: "t:1")
        let enforced = FavoriteTestLog()
        let reading = try await world.group(locks: world.locked(["Gesperrt"]), goneProbe: world.stepLog(enforced))
        #expect(reading.gone == .notRead && enforced.all.isEmpty && reading.stand != nil)
        #expect(reading.listing.entries.count == 1 && reading.listing.entries[0].memberIDs.count == 1, "die entfernte Zeile zählt nicht")
        let everything = FavoriteTestLog()
        let probe = world.countingProbe(TitleListCounter())
        let locked = try await world.group(locks: .lockEverything, goneProbe: world.stepLog(everything), probe: probe)
        #expect(locked.stand == nil && locked.gone == .notRead && everything.all.isEmpty)
    }

    /// GV6: Lese-Tor offen, Schreib-Tor zu: `gone == .notRead`, Zählnaht 0, die Titelmarken nur die eigenen. Mit offenem Schreib-Tor zählt
    /// die entfernte Fassung. Rot, wenn `titleWide` das Schreib-Tor nicht liest.
    @Test func gv6SchreibTorZuNurEigeneTitel() async throws {
        movies()
        let log = FavoriteTestLog()
        let closed = try await world.group(
            star: TitleListWorld.star(writeOpen: false), demand: .titles, goneProbe: world.stepLog(log)
        )
        #expect(closed.gone == .notRead && log.all.isEmpty)
        #expect(closed.titles == [GridFormIdentity(identity: try #require(world.identity("t:1")), form: .stream)])
        let open = try await world.group(demand: .titles)
        #expect(open.gone == .included)
        #expect(open.titles == [
            GridFormIdentity(identity: try #require(world.identity("t:1")), form: .stream),
            GridFormIdentity(identity: try #require(world.identity("t:2")), form: .stream)
        ])
    }
}
#endif
