import Foundation
import SwiftData
import Testing
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-8b (Plan §30.q.7 RS9 bis RS13, §30.q.3 D-6, L-39): das titelweite Kartenmenü an den echten Rastern (Filme, Xtream-Serien, M3U-Serien),
/// mit dem **echten** Repository. Katalog (erfunden): „Moonlit Platform“ (a, b), „Quiet Orbit“ (c); M3U: „Testserie“ (d1, d2), „Andere Serie“ (d3).
/// Der Test tippt die Menüaktion, die der Menüknopf des Aufbaus hält, nie an ihr vorbei. Jede Aussage hängt an Quittungen, nie an Wartezeiten.
@MainActor
// Eine Suite, weil die Bühne und die Hilfsfunktionen zusammengehören.
// swiftlint:disable:next type_body_length
@Suite(.serialized) struct GridTitleFavoritesMenuHostedTests {
    private func lit(_ shown: [String: Bool]) -> Set<String> { Set(shown.filter(\.value).keys) }
    private func cards(_ screen: GridBed.Screen) -> (own: String, sister: String) { screen == .m3uSeries ? ("d1", "d2") : ("a", "b") }

    /// RS9: „Aus Favoriten entfernen“ auf der Schwester b, Favorit an a: Der Titel ist weg (`.off`), auch der Stern an a. Rot: die Aktion
    /// schaltet die eigene Zeile der Schwester um (`toggle(B)`: dann entstünde eine Zeile an b, und es käme nie eine Quittung).
    @Test(arguments: [GridBed.Screen.movies, .xtreamSeries, .m3uSeries])
    func rs9RemovingOnTheSisterRemovesTheTitle(screen: GridBed.Screen) async throws {
        let (own, sister) = cards(screen)
        let bed = try await GridBed(screen: screen, writeGateOpen: true, stars: [own])
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0[sister] == true }
        await bed.waitTitleWide(sister)
        #expect(bed.menu[sister] == true && bed.menu[own] == true, "beide Karten bieten „entfernen“")
        try bed.tap(sister)
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.written(.applied)], "Ablehnungen: \(bed.stateRejections)")
        #expect(try bed.favoriteIDs().isEmpty, "die Zeile an a ist weg, an b entstand keine")
        await bed.waitShown { lit($0).isEmpty }
        #expect(lit(bed.shown).isEmpty)
        await bed.close()
    }

    /// RS10: „Zu Favoriten hinzufügen“ auf b, ohne dass der Titel Favorit ist: Die Zeile entsteht **an b** (`.on`, Ursprung ist die Karte), und
    /// beide Fassungen leuchten danach. Ein anderer Titel ist Favorit (`other`): Ohne irgendeinen Favoriten der Quelle und Art bündelt die Lesung
    /// nichts, und das Menü bleibt der Basisweg (gleiche Wirkung, Zeile an der Karte). Rot: den Ursprung des Tickets auf eine andere Fassung setzen (dann entstünde die Zeile an a).
    @Test(arguments: [GridBed.Screen.movies, .xtreamSeries, .m3uSeries])
    func rs10AddingOnACardWritesTheRowAtTheCard(screen: GridBed.Screen) async throws {
        let (own, sister) = cards(screen)
        let other = screen == .m3uSeries ? "d3" : "c"
        let bed = try await GridBed(screen: screen, writeGateOpen: true, stars: [other])
        defer { bed.abandonIfOpen() }
        await bed.waitTitleWide(sister)
        #expect(bed.menu[sister] == false)
        try bed.tap(sister)
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.written(.applied)])
        #expect(try bed.favoriteIDs() == [sister, other].sorted())
        await bed.waitShown { $0[own] == true && $0[sister] == true }
        #expect(lit(bed.shown) == [own, sister, other])
        await bed.close()
    }

    /// RS10b (L-39): Unter greifender Sperre bleibt ein Favorit an einer **gesperrten** Fassung (a in der gesperrten Gruppe) liegen, wenn der
    /// Nutzer an b hinzufügt: a leuchtet b nicht an, die Zeile an b entsteht, die an a bleibt. Rot: das Ticket mit einer offenen Sperrkiste bauen
    /// (dann zählt a als Mitglied, und es würde nichts hinzugefügt).
    @Test func rs10bAddingUnderALockLeavesTheFavoriteOfALockedVersion() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"], pin: true, aGroup: "L")
        defer { bed.abandonIfOpen() }
        await bed.waitRan(1)
        try await bed.lockGroup("L")
        await bed.waitAdopted(underRevision: bed.parental.revision)
        await bed.waitTitleWide("b")
        #expect(bed.menu["b"] == false)
        #expect(lit(bed.shown) == [], "die gesperrte Fassung leuchtet keine freie an")
        try bed.tap("b")
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.written(.applied)])
        #expect(try bed.favoriteIDs() == ["a", "b"], "die Zeile der gesperrten Fassung bleibt")
        await bed.close()
    }

    /// RS10b (Entfernen): Mit Favoriten an a (gesperrt) und b entfernt „entfernen“ auf b nur die freie Fassung; der Favorit der gesperrten bleibt.
    /// Rot: dasselbe Ticket mit offener Sperrkiste (dann löscht das Repository beide Zeilen).
    @Test func rs10bRemovingUnderALockLeavesTheFavoriteOfALockedVersion() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a", "b"], pin: true, aGroup: "L")
        defer { bed.abandonIfOpen() }
        await bed.waitRan(1)
        try await bed.lockGroup("L")
        await bed.waitAdopted(underRevision: bed.parental.revision)
        await bed.waitTitleWide("b")
        #expect(bed.menu["b"] == true)
        try bed.tap("b")
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.written(.applied)])
        #expect(try bed.favoriteIDs() == ["a"])
        await bed.close()
    }

    /// RS11 (Erfassung): Wechselt die Erfassung (Katalogzähler) **während** der Deck-Lesung, wird nichts geschrieben; die Seite liest neu.
    /// Rot: die Prüfung nach dem `await` entfernen (dann würde mit der alten Erfassung geschrieben, und a verschwände).
    @Test func rs11ACaptureChangeDuringTheDeckReadWritesNothing() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"])
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        await bed.waitTitleWide("b")
        bed.holdDecks()
        try bed.tap("b")
        await bed.waitDeckStarts(1)
        bed.parental.noteCatalogChanged()
        await bed.waitRan(2)
        bed.releaseDecks()
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.rejected(.state)])
        #expect(try bed.favoriteIDs() == ["a"])
        await bed.close()
    }

    /// RS11 (Marke): Eine Ausblendung, die **während** der Deck-Lesung geschieht, schreibt nichts. Rot: den Markenvergleich entfernen.
    @Test func rs11AHiddenChangeDuringTheDeckReadWritesNothing() async throws {
        let id = UUID()
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"], sourceID: id, marks: [{ [] }])
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        await bed.waitTitleWide("b")
        bed.holdDecks()
        try bed.tap("b")
        await bed.waitDeckStarts(1)
        bed.markScript = [{ [HiddenGroupKey(sourceID: id, kind: .vod, groupTitle: "Z")] }]
        bed.releaseDecks()
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.rejected(.mark)])
        #expect(try bed.favoriteIDs() == ["a"])
        await bed.close()
    }

    /// RS11 (Sperre): Ein Sperrwechsel A→B→A **während** der Deck-Lesung schreibt nichts. Rot: die Prüfung nach dem `await` entfernen.
    @Test func rs11ALockRoundTripDuringTheDeckReadWritesNothing() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"], pin: true)
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        await bed.waitTitleWide("b")
        bed.holdDecks()
        try bed.tap("b")
        await bed.waitDeckStarts(1)
        try await bed.lockRoundTrip()
        bed.releaseDecks()
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.rejected(.state)])
        #expect(try bed.favoriteIDs() == ["a"])
        await bed.close()
    }

    /// RS11 (Tor und Schalter): Ein Wechsel der Schreib-Tor-Generation oder der Nutzerschalter „aus“ **während** der Deck-Lesung schreibt nichts
    /// (beide stehen im Auftrag der gehaltenen Werte). Rot: die Prüfung nach dem `await` entfernen.
    @Test(arguments: [false, true])
    func rs11AGateGenerationOrSwitchChangeDuringTheDeckReadWritesNothing(switchOff: Bool) async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"], userSwitch: true)
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        await bed.waitTitleWide("b")
        bed.holdDecks()
        try bed.tap("b")
        await bed.waitDeckStarts(1)
        if switchOff {
            TitleGroupingUserSetting.setEnabled(false)
        } else {
            bed.writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: true, generation: 1)
        }
        bed.releaseDecks()
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.rejected(.state)])
        #expect(try bed.favoriteIDs() == ["a"])
        await bed.close()
    }

    /// Eine gemerkte alte Menüaktion wirkt nie unter einem neuen Stand: Das Menü bot „hinzufügen“ an; danach entsteht anderswo ein Favorit an
    /// a (iCloud, anderes Fenster). Der Tipp der alten Aktion beginnt weder eine Deck-Lesung noch schreibt er. Rot: die Prüfung **vor** dem
    /// `await` entfernen (dann beginnt die Deck-Lesung).
    @Test func aRememberedOldMenuActionNeverActsUnderANewState() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["c"])
        defer { bed.abandonIfOpen() }
        await bed.waitTitleWide("b")
        #expect(bed.menu["b"] == false)
        let old = try bed.action(of: "b")
        bed.container.mainContext.insert(bed.favorite("a", at: 500))
        try bed.container.mainContext.save()
        await bed.waitShown { $0["b"] == true }
        bed.fire(old)
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.rejected(.state)] && bed.deckStarts == 0)
        #expect(try bed.favoriteIDs() == ["a", "c"])
        await bed.close()
    }

    /// RS12: Ein Deck, das nicht zur Karte passt, und ein Lesefehler des Decks schreiben nichts. Rot: die Deck-Prüfung entfernen.
    @Test(arguments: [false, true])
    func rs12ABrokenOrForeignDeckWritesNothing(failing: Bool) async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"])
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        await bed.waitTitleWide("b")
        let source = bed.sourceID
        bed.deckScript = { _ in
            if failing { return .failure(GridBed.Failure()) }
            let other = CachedChannelSnapshot(streamID: "b", name: "Film", groupTitle: "G", kind: .vod, sourceID: source)
            return .success(.stream(TitleVersionDeck(
                entry: .film(sourceID: source, streamID: "b"),
                scope: TitleVersionLookup.Scope(sourceID: source, kind: .vod, titleKey: "t:fremd"), generation: nil, versions: [other]
            )))
        }
        try bed.tap("b")
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.rejected(.deck)])
        #expect(try bed.favoriteIDs() == ["a"])
        await bed.close()
    }

    /// RS13: Ein Doppeltipp: Eine Runde wirkt, die andere lehnt das Repository ab (`.round`); der Titel ist danach genau einmal entfernt. Rot: die
    /// Runde erst nach dem `await` beginnen (dann wirken beide, die zweite als „unverändert“).
    @Test func rs13ADoubleTapActsOnce() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"])
        defer { bed.abandonIfOpen() }
        await bed.waitShown { $0["b"] == true }
        await bed.waitTitleWide("b")
        try await bed.doubleTap("b")
        #expect(bed.menuOutcomes.count == 2)
        #expect(bed.menuOutcomes.contains(.written(.applied)) && bed.menuOutcomes.contains(.written(.rejected(.round))))
        #expect(try bed.favoriteIDs().isEmpty)
        await bed.close()
    }

    // MARK: - Basisweg und Besuch (Klasse: eine Menüaktion schreibt nur, was sie beschriftet hat, und nur solange ihr Raster lebt)

    /// Eine Karte im Basisweg (Schreib-Tor zu): die eigene Zeile `own` (Menü „entfernen“) beziehungsweise die Schwester ohne Zeile („hinzufügen“).
    private func baseBed(_ screen: GridBed.Screen, removes: Bool) async throws -> (bed: GridBed, id: String) {
        let (own, sister) = cards(screen)
        let bed = try await GridBed(screen: screen, writeGateOpen: false, stars: removes ? [own] : [])
        let id = removes ? own : sister
        await bed.waitVisit(id)
        #expect(bed.menu[id] == removes && bed.taps[id]?.isTitleWide == false, "Basisweg mit der erwarteten Beschriftung")
        return (bed, id)
    }

    /// Basisweg, Zustandswechsel zwischen Öffnen und Tipp: Das Menü bot „entfernen“ (oder „hinzufügen“), danach ändert sich die eigene Zeile
    /// anderswo. Die gemerkte Aktion **setzt** ihren Zustand: Er besteht schon, nichts wird geschrieben (der Umschalter legte die Zeile wieder an
    /// beziehungsweise entfernte die neue). Rot: im Repository `setFavorite` durch den Umschalter ersetzen.
    @Test(arguments: [GridBed.Screen.movies, .m3uSeries], [true, false])
    func aRememberedBaseActionNeverDoesTheOppositeOfItsLabel(screen: GridBed.Screen, removes: Bool) async throws {
        let (bed, id) = try await baseBed(screen, removes: removes)
        defer { bed.abandonIfOpen() }
        let old = try bed.rawAction(of: id)
        let context = bed.container.mainContext
        if removes {
            try context.fetch(FetchDescriptor<FavoriteChannel>()).forEach { context.delete($0) }
        } else {
            context.insert(bed.favorite(id, at: 500))
        }
        try context.save()
        bed.fire(old)
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.written(.unchanged)], "der gewünschte Zustand bestand schon: nichts geschrieben")
        #expect(try bed.favoriteIDs() == (removes ? [] : [id]), "der Speicher bleibt, wie er nach dem Wechsel war")
        await bed.close()
    }

    /// Basisweg, Positivkontrolle: Eine frische Aktion schreibt genau das Beschriftete („entfernen“ und „hinzufügen“).
    @Test(arguments: [GridBed.Screen.movies, .xtreamSeries, .m3uSeries], [true, false])
    func aFreshBaseActionWritesWhatItLabelled(screen: GridBed.Screen, removes: Bool) async throws {
        let (bed, id) = try await baseBed(screen, removes: removes)
        defer { bed.abandonIfOpen() }
        bed.fire(try bed.rawAction(of: id))
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.written(.applied)])
        #expect(try bed.favoriteIDs() == (removes ? [] : [id]))
        await bed.close()
    }

    /// Verlassen, Titelweg: Verschwindet das Raster **während** der Deck-Lesung (Quellen-, Tab-, Stackwechsel), wird abgebrochen und nichts
    /// geschrieben. Rot: `endVisit` beim Verschwinden nicht aufrufen (dann schreibt der Task weiter).
    @Test func leavingTheGridDuringTheDeckReadWritesNothing() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["a"])
        defer { bed.abandonIfOpen() }
        await bed.waitTitleWide("b")
        bed.holdDecks()
        try bed.tap("b")
        await bed.waitDeckStarts(1)
        await bed.leave()
        bed.releaseDecks()
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.rejected(.cancelled)])
        #expect(try bed.favoriteIDs() == ["a"])
        await bed.close()
    }

    /// Verlassen, Aktion nach dem Verlassen: Eine gemerkte Titel- oder Basis-Aktion, die erst nach dem Verlassen des Rasters ausgelöst wird,
    /// beginnt keine Deck-Lesung und schreibt nichts. Rot: `visit` aus der Entscheidung beziehungsweise die Besuchsprüfung in `baseTap` entfernen.
    @Test(arguments: [true, false])
    func anActionFiredAfterLeavingWritesNothing(titleWide: Bool) async throws {
        let bed = try await GridBed(writeGateOpen: titleWide, stars: ["a"])
        defer { bed.abandonIfOpen() }
        if titleWide { await bed.waitTitleWide("b") } else { await bed.waitVisit("a") }
        let id = titleWide ? "b" : "a"
        let old = try bed.rawAction(of: id)
        await bed.leave()
        bed.fire(old)
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.rejected(.state)] && bed.deckStarts == 0)
        #expect(try bed.favoriteIDs() == ["a"])
        await bed.close()
    }

    /// Verlassen vor dem Annahmepunkt (Basisweg): Der Auftrag steht vor dem Setzen, das Raster verschwindet; unter dem Tor lehnt der Annahmepunkt
    /// ab, nichts wird gesetzt, und der Folgebesuch bekommt kein Neulesen. Rot: den Annahmepunkt (`accept`) im Repository entfernen.
    @Test func leavingBeforeTheAcceptancePointSetsNothing() async throws {
        let (bed, id) = try await baseBed(.movies, removes: true)
        defer { bed.abandonIfOpen() }
        bed.holdBase()
        bed.fire(try bed.rawAction(of: id))
        await bed.waitBaseReads(1)
        await bed.leave()
        bed.releaseBase()
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.rejected(.cancelled)])
        #expect(try bed.favoriteIDs() == [id])
        await bed.close()
    }

    /// Rückkehr in ein neues Raster (neuer Besuch) entwertet die Aktion des alten Besuchs: Sie schreibt nichts. Rot: den Besuchszähler nicht erhöhen.
    @Test func aNewVisitInvalidatesTheActionOfTheOldOne() async throws {
        let (bed, id) = try await baseBed(.movies, removes: true)
        defer { bed.abandonIfOpen() }
        let old = try bed.rawAction(of: id)
        let oldVisit = bed.taps[id]?.visit
        await bed.reappear()
        await bed.waitVisit(id, differentFrom: oldVisit)
        bed.fire(old)
        await bed.waitMenu(1)
        #expect(bed.menuOutcomes == [.rejected(.state)])
        #expect(try bed.favoriteIDs() == [id])
        await bed.close()
    }

    /// Überlappende Aktionen derselben Absicht (Doppel-Entfernen, Doppel-Hinzufügen; Basisweg, Film und M3U): Beide starten, bevor eine fertig ist;
    /// der Endzustand ist der gewünschte, die zweite meldet „unverändert“. Rot: im Repository `setFavorite` durch den Umschalter ersetzen (dann
    /// legt die zweite Entfernen-Aktion die Zeile wieder an).
    @Test(arguments: [GridBed.Screen.movies, .m3uSeries], [true, false])
    func overlappingBaseActionsOfTheSameIntentNeverUndoEachOther(screen: GridBed.Screen, removes: Bool) async throws {
        let (bed, id) = try await baseBed(screen, removes: removes)
        defer { bed.abandonIfOpen() }
        let action = try bed.rawAction(of: id)
        bed.fire(action)
        bed.fire(action)
        await bed.waitMenu(2)
        #expect(bed.menuOutcomes.contains(.written(.applied)) && bed.menuOutcomes.contains(.written(.unchanged)))
        #expect(try bed.favoriteIDs() == (removes ? [] : [id]))
        await bed.close()
    }

    /// Titelweg, Doppel-Hinzufügen: Zwei Tipps derselben Absicht auf b; die Zeile entsteht einmal (eine Runde wirkt, die andere lehnt das
    /// Repository ab).
    @Test func rs13bADoubleAddActsOnce() async throws {
        let bed = try await GridBed(writeGateOpen: true, stars: ["c"])
        defer { bed.abandonIfOpen() }
        await bed.waitTitleWide("b")
        try await bed.doubleTap("b")
        #expect(bed.menuOutcomes.contains(.written(.applied)) && bed.menuOutcomes.contains(.written(.rejected(.round))))
        #expect(try bed.favoriteIDs() == ["b", "c"])
        await bed.close()
    }
}
#endif
