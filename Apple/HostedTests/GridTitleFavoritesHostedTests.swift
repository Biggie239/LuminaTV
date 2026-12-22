import Foundation
import SwiftData
import Testing
@testable import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-8a-2 (Plan §30.r.5.1 „Raster“ Verdrahtung, §30.r.10 VR1, VR3 und die Bestandstests RS1 bis RS3, RS7, RS14, RS15): die
/// titelweiten Abzeichen an den echten Rastern (Filme/Xtream und M3U-Serien). Katalog (erfunden): „Moonlit Platform“ (a, b), „Quiet
/// Orbit“ (c); M3U: „Testserie“ (d1, d2), „Andere Serie“ (d3). Jede Aussage hängt an Quittungen (Beginn, Ende, gezeigte Abzeichen).
@MainActor
@Suite(.serialized) struct GridTitleFavoritesHostedTests {
    private func lit(_ shown: [String: Bool]) -> Set<String> { Set(shown.filter(\.value).keys) }
    private func requested(_ bed: GridBed) -> [Int] { bed.started.map { ($0.cards?.streams.count ?? 0) + ($0.cards?.directories.count ?? 0) } }

    /// RS1: Lese-Tor zu: kein Lauf, die Basis wie heute (nur die Karte mit eigener Zeile leuchtet).
    @Test func rs1AClosedReadGateRunsNothingAndShowsTheBase() async throws {
        let bed = try await GridBed(readGate: false, writeGateOpen: true, stars: ["a"])
        defer { bed.abandonIfOpen() }
        await bed.waitShown { !$0.isEmpty }
        await bed.redraw()
        #expect(lit(bed.shown) == ["a"])
        #expect(bed.started.isEmpty && bed.ran.isEmpty && bed.fetches == 0, "ohne Betriebsart wird nichts gelesen, auch kein Favoriten-Fetch")
        await bed.close()
    }

    /// RS1 (Schalter aus): Der Nutzerschalter „Doppelte Titel zusammenfassen“ ist aus: dieselbe Basis, kein Lauf, kein fremder Fetch.
    @Test func rs1bTheUserSwitchOffRunsNothingAndShowsTheBase() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"], userSwitch: false)
        defer { bed.abandonIfOpen() }
        await bed.waitShown { !$0.isEmpty }
        await bed.redraw()
        #expect(lit(bed.shown) == ["a"])
        #expect(bed.started.isEmpty && bed.ran.isEmpty && bed.fetches == 0)
        await bed.close()
    }

    /// VR1: Lese-Tor offen, **Schreib-Tor zu**: kein Lauf, kein Abruf, kein Favoriten-Fetch, keine Quittung; die Schwesterkarte bleibt dunkel,
    /// nur die eigene Zeile leuchtet (alle drei Rasterformen). Rot: den Aufgabenschlüssel nicht an `titleWide` binden (dann läuft die Aufgabe,
    /// holt Favoriten und endet mit einer `.basis`-Quittung).
    @Test(arguments: [GridBed.Screen.movies, .xtreamSeries, .m3uSeries])
    func vr1AClosedWriteGateReadsNothingAndTheSisterStaysDark(screen: GridBed.Screen) async throws {
        let own = screen == .m3uSeries ? "d1" : "a"
        let sister = screen == .m3uSeries ? "d2" : "b"
        let bed = try await GridBed(screen: screen, writeGateOpen: false, stars: [own])
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0[own] == true }
        await bed.redraw()
        #expect(lit(bed.shown) == [own] && bed.shown[sister] == false)
        #expect(bed.started.isEmpty && bed.ran.isEmpty && bed.fetches == 0, "kein Lauf, kein Leseaufruf, kein Fetch, keine Quittung")
        await bed.close()
    }

    /// VR1 (Torwechsel): Wechselt **nur** das Schreib-Tor (Generation des Öffners, der Wecker läutet), beginnt ein neuer Lauf ohne fremden
    /// Auslöser und die Schwester leuchtet. Rot: die Generation aus dem Wecker nicht lesen (dann kommt der Lauf nie).
    @Test func vr1cAWriteGateChangeAloneStartsARun() async throws {
        let before = TitleGroupingReleaseGate.debugWriteRawValue
        let bed = try await GridBed(writeGateOpen: false, stars: ["a"])
        defer { bed.abandonIfOpen(); TitleGroupingReleaseGate.setDebugWriteOverride(before) }
        await bed.waitShown { !$0.isEmpty }
        await bed.redraw()
        #expect(bed.started.isEmpty && bed.ran.isEmpty && bed.fetches == 0)
        bed.writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: true, generation: 1)
        TitleGroupingReleaseGate.setDebugWriteOverride(false)
        await bed.waitRan(1)
        await bed.waitShown { $0["b"] == true }
        #expect(lit(bed.shown) == ["a", "b"] && requested(bed) == [3] && bed.ran.count == 1, "genau ein Lauf nach dem Öffnen")
        await bed.close()
    }

    /// RS2: Zwei Fassungen, Stern an a: beide Karten leuchten, die andere nicht; der Lauf las alle drei Karten **einmal**.
    @Test func rs2BothVersionsOfAStarredTitleLightUp() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"])
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        #expect(lit(bed.shown) == ["a", "b"])
        #expect(requested(bed) == [3] && bed.receipts == [.adopted])
        await bed.close()
    }

    /// Menü (B-908 P6-8b, ersetzt den früheren Zwischenstand): Mit Favorit auf a leuchtet die Schwester b titelweit, und ihr
    /// Menü bietet **dieselbe** Entscheidung an: „Aus Favoriten entfernen“ (der Titel leuchtet). Stern und Menütext kommen aus einer Quelle.
    /// Rot: dem Menü wieder die eigene Zeile statt des Titels geben (dann bliebe die Schwester bei „hinzufügen“).
    @Test(arguments: [GridBed.Screen.movies, .xtreamSeries, .m3uSeries])
    func theMenuFollowsTheSameDecisionAsTheStar(screen: GridBed.Screen) async throws {
        let own = screen == .m3uSeries ? "d1" : "a"
        let sister = screen == .m3uSeries ? "d2" : "b"
        let bed = try await GridBed(screen: screen, writeGateOpen: true, stars: [own])
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0[sister] == true }
        await bed.redraw()
        #expect(bed.shown[sister] == true && bed.menu[sister] == true, "Stern ja, Menü „entfernen“: eine Entscheidung")
        #expect(bed.menu[own] == true)
        #expect(bed.menu.filter { $0.value } .keys.sorted() == lit(bed.shown).sorted(), "Menü und Stern stimmen auf jeder Karte überein")
        await bed.close()
    }

    /// Auswahl: Ein Xtream-Serienfavorit (Zeile ohne Serienschlüssel, über die Stream-ID) zählt für Abfrage **und**
    /// frische Lesung gleich: Die Schwester leuchtet, auch im Folgelauf nach einer Favoritenänderung. Rot: die frische Lesung für jede
    /// Serien-Fläche auf Zeilen mit Serienschlüssel einschränken (dann weicht die Signatur ab, und die Schwester bleibt dunkel).
    @Test func anXtreamSeriesFavoriteViaItsStreamIDLightsTheSisterAlsoInTheFollowUpRun() async throws {
        let bed = try await GridBed(screen: .xtreamSeries, writeGateOpen: true, stars: ["a"])
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        #expect(bed.receipts == [.adopted])
        bed.container.mainContext.insert(bed.favorite("c", at: 500))
        try bed.container.mainContext.save()
        await bed.waitRan(2)
        await bed.waitShown { $0["b"] == true && $0["c"] == true }
        #expect(bed.receipts == [.adopted, .adopted] && lit(bed.shown) == ["a", "b", "c"])
        await bed.close()
    }

    /// Speicherimpuls: Ein `HiddenGroup`-Impuls (Ausblendung geändert) zählt den Tick und startet einen Folgelauf, der alles neu liest.
    /// Rot: den Lauscher nicht an den Tick-Zähler hängen (dann kommt der Folgelauf nie).
    @Test func aHiddenGroupSaveTickStartsAFollowUpRun() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"])
        defer { bed.abandonIfOpen() }
        await bed.waitRan(1)
        bed.feedHiddenTick()
        await bed.waitRan(2)
        #expect(requested(bed) == [3, 3])
        await bed.close()
    }

    /// Testbühne: Bricht ein Test mitten im Lauf ab (hier: `defer` statt `close()`), sind Haken, Zeitgeber, eine
    /// wartende Lesung und die Voreinstellungen sofort zurückgenommen. Rot: den synchronen Ausstieg aus `abandonIfOpen` entfernen.
    @Test func anEarlyExitLeavesNoStageBehind() async throws {
        let before = UserDefaults.standard.object(forKey: TitleGroupingUserSetting.key) as? Bool
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"], userSwitch: true)
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        bed.holdNextRead()
        bed.container.mainContext.insert(bed.favorite("c", at: 500))
        try bed.save()
        await bed.waitStarted(2)
        #expect(bed.isHolding)
        bed.abandonIfOpen()
        #expect(!bed.isHolding, "die wartende Lesung ist frei")
        #expect(GridTitleFavoritesProbe.hooks[bed.sourceID] == nil, "die Haken sind weg")
        #expect(UserDefaults.standard.object(forKey: TitleGroupingUserSetting.key) as? Bool == before, "die Voreinstellung ist zurück")
    }

    /// Hält die Bühne eines Szenarios, das mit einem Fehler endet, über sein Ende hinaus zur Prüfung.
    private final class Escape { var bed: GridBed? }

    /// Ein Szenario, dessen Speichern **mitten im Test** scheitert (Prüfnaht `failNextSave`), nachdem die Bühne Voreinstellungen, Haken und
    /// eine wartende Lesung hat. Der `defer` direkt nach dem Aufbau ist der Ausstieg, den jeder Test nimmt.
    private func scenarioWhoseSaveFails(_ escape: Escape) async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"], userSwitch: true)
        escape.bed = bed
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        bed.holdNextRead()
        bed.container.mainContext.insert(bed.favorite("c", at: 500))
        try bed.save()
        await bed.waitStarted(2)
        bed.failNextSave = true
        bed.container.mainContext.insert(bed.favorite("b", at: 600))
        try bed.save()
        Issue.record("unerreichbar: das Speichern hätte scheitern müssen")
    }

    /// Testbühne, alle Ausstiege: Scheitert das Speichern im Test, greift die Rücknahme trotzdem; Haken, Zeitgeber,
    /// wartende Lesung und Voreinstellungen wirken nicht in Folgetests weiter. Rot: den `defer` des Szenarios entfernen.
    @Test func aFailingSaveStillLeavesNoStageBehind() async throws {
        let before = UserDefaults.standard.object(forKey: TitleGroupingUserSetting.key) as? Bool
        let escape = Escape()
        await #expect(throws: GridBed.Failure.self) { try await scenarioWhoseSaveFails(escape) }
        let bed = try #require(escape.bed)
        #expect(!bed.isHolding, "die wartende Lesung ist frei")
        #expect(GridTitleFavoritesProbe.hooks[bed.sourceID] == nil, "die Haken sind weg")
        #expect(UserDefaults.standard.object(forKey: TitleGroupingUserSetting.key) as? Bool == before, "die Voreinstellung ist zurück")
    }

    /// RS2 für M3U: Stern an d1: die Karte d2 (anderes Verzeichnis, gleicher Titel) leuchtet über ihr Verzeichnis-Deck. Genau ein Lauf setzt
    /// voraus, dass der Favorit schon gestempelt ist (B-990, `stampedStars`); sonst startet das Nachstempeln einen zweiten.
    @Test func rs2M3UBothDirectoryRowsLightUp() async throws {
        let bed = try await GridBed(screen: .m3uSeries, writeGateOpen: true, stars: ["d1"], stampedStars: true)
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["d2"] == true }
        #expect(lit(bed.shown) == ["d1", "d2"])
        #expect(bed.started.map { $0.cards?.directories.count } == [3], "Quittungen: \(bed.receipts)")
        await bed.close()
    }

    /// RS3: Favorit nur auf einer entfernten Fassung (x): die vorhandene Karte leuchtet bei offenem Schreib-Tor (E30 a).
    @Test func rs3AGoneVersionLightsTheExistingCardWithAnOpenWriteGate() async throws {
        let bed = try await GridBed(writeGateOpen: true, gone: [("x", "t:1")])
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["a"] == true }
        #expect(lit(bed.shown) == ["a", "b"])
        await bed.close()
    }

    /// RS7: Wechselt die Erfassung (Katalogzähler), startet ein neuer Lauf, der alle Kennungen neu liest (nicht die gehaltenen).
    @Test func rs7ACaptureChangeRereadsEveryCard() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"])
        defer { bed.abandonIfOpen() }
        await bed.waitRan(1)
        bed.parental.noteCatalogChanged()
        await bed.waitRan(2)
        #expect(requested(bed) == [3, 3], "unter neuer Erfassung wird nichts aus dem Gehaltenen benutzt")
        await bed.waitShown { $0["b"] == true }
        await bed.close()
    }

    /// RS7b: Sperrwechsel A→B→A (Sperr-Revision steigt, Sperrstand gleich): Nach der Rückkehr übernimmt ein Lauf **unter der Revision nach A**,
    /// liest alle Karten und der Schwesterstern kehrt zurück. Mit und ohne einen im Zwischenzustand „gesperrt“ angehaltenen Abruf. Der Nachweis
    /// hängt an der übernommenen Lesung dieser Revision, nicht an einer Zählung (ein Zwischenlauf erfüllte sie sonst allein).
    @Test(arguments: [false, true])
    func rs7bALockRoundTripEndsInAFullReadingUnderTheFinalRevision(holdIntermediate: Bool) async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"], pin: true)
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        let revisionBefore = bed.parental.revision
        if holdIntermediate { bed.holdNextRead() }
        try await bed.lockRoundTrip()
        let revisionAfter = bed.parental.revision
        try #require(revisionAfter != revisionBefore, "Voraussetzung: die Sperr-Revision ist eine andere")
        bed.release()
        await bed.waitAdopted(underRevision: revisionAfter)
        #expect(requested(bed).last == 3, "genau diese Lesung liest alle Karten")
        await bed.waitShown { $0["b"] == true }
        #expect(lit(bed.shown) == ["a", "b"])
        await bed.close()
    }

    /// VR3: Sperrt der Nutzer **nach** der Übernahme, fällt das Abzeichen sofort auf die eigene Zeile zurück (die Schwester wird dunkel),
    /// auch solange der Folgelauf noch liest. Rot: den Lauf von jetzt durch den des gehaltenen Wertes ersetzen (dann bliebe die Schwester an).
    @Test func vr3LockingAfterAdoptionDropsTheSister() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"], pin: true)
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        bed.holdNextRead()
        bed.parental.relock()
        await bed.waitShown { $0["b"] == false }
        #expect(lit(bed.shown) == ["a"])
        bed.release()
        await bed.close()
    }

    /// RS15: Ein anderswo gesetzter Favorit (neue Zeile) startet einen neuen Lauf; die Signatur trägt `ID|Anker|Kennung|Datum`.
    @Test func rs15AFavoriteSetElsewhereStartsANewRun() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"])
        defer { bed.abandonIfOpen() }
        await bed.waitRan(1)
        bed.container.mainContext.insert(bed.favorite("c", at: 500))
        try bed.container.mainContext.save()
        await bed.waitRan(2)
        await bed.waitShown { $0["b"] == true && $0["c"] == true }
        #expect(lit(bed.shown) == ["a", "b", "c"])
        await bed.close()
    }

    /// RS14 (Zurücksetzen): Eine andere Sortierung lädt neu (neue Lade-Epoche) und löst einen neuen Lauf aus; der zweite Lauf liest
    /// unter derselben Erfassung nur das, was noch fehlt — hier nichts, weil dieselben Karten bleiben.
    @Test func rs14AReloadStartsANewRunWithoutRereadingHeldCards() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"])
        defer { bed.abandonIfOpen() }
        await bed.waitRan(1)
        UserDefaults.standard.set(CatalogSortOrder.nameDesc.rawValue, forKey: "sortOrder.\(ChannelKind.vod.rawValue)")
        await bed.waitRan(2)
        #expect(requested(bed) == [3, 0], "gleiche Erfassung: der Neuladelauf liest keine gehaltene Kennung erneut")
        await bed.close()
    }

    /// VR2 am Raster: Lauf A wartet in der Lesung, Lauf B (neue Erfassung) übernimmt, danach wirft A. Der Stand von B bleibt sichtbar (die
    /// Schwester b leuchtet nur über ihn), der verspätete Fehler setzt nichts. Rot: `apply` leert bei einem verworfenen Lauf (das alte
    /// unbedingte `clear()`).
    @Test func vr2ALateFailureOfAReplacedRunLeavesTheNewerStand() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"])
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        bed.holdNextRead()
        bed.container.mainContext.insert(bed.favorite("c", at: 500))
        try bed.container.mainContext.save()
        await bed.waitStarted(2)
        bed.parental.noteCatalogChanged()
        await bed.waitRan(2)
        #expect(bed.receipts == [.adopted, .adopted])
        bed.release()
        await bed.waitRan(3)
        await bed.redraw()
        #expect(bed.receipts.last == .discarded && lit(bed.shown) == ["a", "b", "c"], "der gehaltene Stand von B bleibt")
        await bed.close()
    }

    /// Eine unlesbare Ausblendungsmarke des **aktuellen** Laufs ist die Basis: Der gehaltene Stand fällt weg, nur die eigenen Zeilen leuchten.
    /// Rot: `.needsBase` nicht auf die Basis abbilden (dann bliebe die Schwester an).
    @Test func anUnreadableMarkOfTheCurrentRunIsTheBase() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"])
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        bed.markScript = [{ throw GridBed.Failure() }]
        bed.container.mainContext.insert(bed.favorite("c", at: 500))
        try bed.container.mainContext.save()
        await bed.waitRan(2)
        await bed.waitShown { $0["c"] == true && $0["b"] == false }
        #expect(lit(bed.shown) == ["a", "c"] && bed.receipts == [.adopted, .basis])
        await bed.close()
    }

    /// Eine tatsächlich abweichende Marke löst **genau einen** Folgelauf aus (Ladezähler +1); danach gilt die Lesung.
    @Test func aDeviatingMarkStartsExactlyOneFollowUpRun() async throws {
        let id = UUID()
        let other = HiddenGroupKey(sourceID: id, kind: .vod, groupTitle: "Z")
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"], sourceID: id, marks: [{ [other] }, { [] }])
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        #expect(bed.receipts == [.retry, .adopted] && requested(bed) == [3, 3])
        await bed.close()
    }
}

// MARK: - Viele Wechsel je Bild (B-985)

extension GridTitleFavoritesHostedTests {
    /// B-985: Wechselt der Lauf (hier nur die Generation des Schreib-Tors) mehrmals im selben Bild, liest am Ende ein Lauf mit dem letzten
    /// Stand, und die Abzeichen stimmen. Rot: `.task(id: wake)` statt `restartingTask` (SwiftUI verwirft ab dem dritten Wechsel je Bild den
    /// Neustart endgültig, der letzte Stand würde nie gelesen).
    @Test(arguments: [3, 10]) func manyRunChangesInOneFrameEndWithARunForTheLast(changes: Int) async throws {
        let before = TitleGroupingReleaseGate.debugWriteRawValue
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"])
        defer { bed.abandonIfOpen(); TitleGroupingReleaseGate.setDebugWriteOverride(before) }
        await bed.waitRan(1)
        for generation in 1...changes {
            bed.writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: true, generation: generation)
            TitleGroupingReleaseGate.setDebugWriteOverride(before) // gleicher Wert, nur der Wecker läutet
            await Task.yield()
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while bed.started.last?.star.writeGate.generation != changes, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(bed.started.last?.star.writeGate.generation == changes, "gelesen unter: \(bed.started.map(\.star.writeGate.generation))")
        await bed.waitShown { $0["b"] == true }
        #expect(lit(bed.shown) == ["a", "b"])
        await bed.close()
    }
}
#endif
