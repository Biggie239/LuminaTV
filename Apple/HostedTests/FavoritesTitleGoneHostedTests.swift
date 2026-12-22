import Foundation
import SwiftData
import Testing
@testable import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-7c-1b (Plan §30.q, F-1…F-8): Der Favoriten-Tab mit **entfernten Fassungen** am echten Tab, mit der Prüfnaht
/// `FavoritesProbe` (Schreib-Tor über `writeGate`). Katalog: „Moonlit Platform“ (a, b), „Quiet Orbit“ (c), „Orbit Gate“ (y, nicht
/// favorisiert); Favoriten c, a, b sowie die entfernten Zeilen `z` (Orbit Gate) und `zc` (Quiet Orbit). Jede Aussage hängt an
/// Quittungen und Zählern, nie an Fristen.
@MainActor
@Suite(.serialized) struct FavoritesTitleGoneHostedTests {
    private func start(
        gateOpen: Bool = true, pin: Bool = false, writeGate: Bool, series: Bool = false
    ) async throws -> FavoritesBed {
        let bed = try await FavoritesBed(gateOpen: gateOpen, pin: pin, series: series, gone: true, writeGateOpen: writeGate)
        await bed.waitLoaded(1)
        return bed
    }

    /// FG1 (F-8): Mit zugem Schreib-Tor liest der Tab keine entfernten Fassungen — die Karte „Orbit Gate“ fehlt. Öffnet das Tor
    /// (Wechsel im Ladeschlüssel), kommt die Karte mit der vorhandenen Fassung `y` als Vertreter dazu.
    @Test func fg1TheWriteGateDecidesWhetherGoneVersionsCount() async throws {
        let bed = try await start(writeGate: false)
        defer { bed.tearDown() }
        #expect(bed.loaded.last?.outcome == .adopted, "Voraussetzung: übernommene Lesung, kein verworfener Lauf")
        #expect(Set(bed.cards) == ["b", "c"], "ohne offenes Schreib-Tor keine Karte „nur entfernt“")
        let starts = bed.loadStarts
        bed.writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: true, generation: 0)
        bed.changeCatalog()
        await bed.waitUntilStarts(starts + 1)
        await bed.waitCards { $0.contains("y") }
        #expect(bed.loaded.last?.outcome == .adopted)
        #expect(Set(bed.cards) == ["b", "c", "y"])
    }

    /// FG2 (F-2): Die Karte „nur entfernt“ entfernt den Titel: Die entfernte Zeile `z` verschwindet, die Fassung `y` hat nie
    /// eine Zeile bekommen (kein neuer Stern), alle anderen Titel bleiben.
    @Test func fg2AGoneOnlyCardRemovesItsGoneRowAndCreatesNothing() async throws {
        let bed = try await start(writeGate: true)
        defer { bed.tearDown() }
        try #require(bed.cards.contains("y"))
        try bed.remove("y")
        await bed.waitRemoved(1)
        #expect(bed.removed == [.applied])
        #expect(bed.rows == ["a", "b", "c", "zc"])
    }

    /// FG3: Eine Karte mit eigener Zeile **und** entfernter Fassung: Das Entfernen nimmt beide Zeilen des Titels mit.
    @Test func fg3ACardWithAnOwnRowAndAGoneRowLosesBoth() async throws {
        let bed = try await start(writeGate: true)
        defer { bed.tearDown() }
        try bed.remove("c")
        await bed.waitRemoved(1)
        #expect(bed.removed == [.applied])
        #expect(bed.rows == ["a", "b", "z"])
    }

    /// FG4 (F-3, L-36): Das Schreib-Tor fällt zwischen Lesung und Tipp: Die Karte „nur entfernt“ hat keine eigene Zeile, der
    /// Basisweg (`toggle`) würde dort einen **neuen** Stern anlegen. Nichts wird geschrieben, die Seite lädt neu.
    @Test func fg4AClosedGateAfterTheReadingWritesNothingOnAGoneOnlyCard() async throws {
        let bed = try await start(writeGate: true)
        defer { bed.tearDown() }
        try #require(bed.cards.contains("y"))
        let starts = bed.loadStarts
        bed.writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: false, generation: 0)
        try bed.remove("y", writeGate: false)
        await bed.waitRemoved(1)
        #expect(bed.removed == [.stale])
        #expect(bed.rows == ["a", "b", "c", "z", "zc"], "kein neuer Stern, keine verlorene Zeile")
        await bed.waitUntilStarts(starts + 1)
    }

    /// FG5 (F-2, Ursprung je Form): Eine Serie mit Stream-, Verzeichnis- **und** entfernter Stream-Zeile: Das Entfernen löscht alle
    /// drei Zeilen; der Ursprung je Form kommt aus der Lesung (`x`, `m`), nicht aus der entfernten Zeile `xg`.
    @Test func fg5ASeriesMergesGoneAndPresentFormsAndRemovesAll() async throws {
        let bed = try await start(writeGate: true, series: true)
        defer { bed.tearDown() }
        try #require(bed.cards.count == 1, "Voraussetzung: beide Formen und die entfernte Zeile sind eine Karte")
        let card = try #require(bed.cards.first)
        try bed.remove(card)
        await bed.waitRemoved(1)
        #expect(bed.removed == [.applied])
        #expect(bed.rows.isEmpty)
    }

    /// FG6a (Ladeschlüssel): Das Schreib-Tor steht **im Ladeschlüssel**. Das Tor öffnet im Leerlauf (keine Lesung unterwegs),
    /// danach zeichnet sich der Tab aus einem Grund neu, der den übrigen Schlüssel nicht berührt (Fensterbreite): Nur der Torwechsel
    /// kann den neuen Lauf auslösen. Fehlt `goneGate` im Schlüssel, bleibt die Karte „nur entfernt“ aus.
    @Test func fg6aTheWriteGateIsPartOfTheLoadKey() async throws {
        let bed = try await start(writeGate: false)
        defer { bed.tearDown() }
        try #require(Set(bed.cards) == ["b", "c"], "Voraussetzung: Tor zu, keine Karte „nur entfernt“")
        let starts = bed.loadStarts
        bed.writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: true, generation: 1)
        await bed.redrawWithoutNewTrigger()
        await bed.waitUntilStarts(starts + 1)
        await bed.waitCards { $0.contains("y") }
        #expect(Set(bed.cards) == ["b", "c", "y"])
    }

    /// FG6b' (= ÜV6, ersetzt FG6b): Wechselt das Schreib-Tor **während** der Lesung, ist die Lesung mit offenem Tor nicht übernommen (die
    /// Karte „nur entfernt“ der alten Lesung erscheint nie) und ein neuer Lauf beginnt **ohne fremden Auslöser** (kein Katalogwechsel,
    /// kein Schlüsselwechsel von außen) über den Wecker des Schreib-Tors; er zeigt die Karten für das neue Tor. Der Nachfolger kommt aus
    /// dem Schlüssel, nicht aus einem ausdrücklichen Neuladen.
    @Test func fg6bAGateChangeDuringTheReadingDiscardsItAndReloadsOnItsOwn() async throws {
        let bed = try await start(writeGate: true)
        let before = TitleGroupingReleaseGate.debugWriteRawValue
        defer { bed.tearDown(); TitleGroupingReleaseGate.setDebugWriteOverride(before) }
        try #require(bed.cards.contains("y"), "Voraussetzung: Tor offen, die Karte „nur entfernt“ ist da")
        bed.holdNextRead()
        bed.changeCatalog() // Auslöser des zweiten Laufs, der unterwegs angehalten wird
        await bed.waitUntilHeld()
        let starts = bed.loadStarts
        bed.useRealWriteGate()
        TitleGroupingReleaseGate.setDebugWriteOverride(false) // „Nein“ gilt immer; die Generation steigt, der Wecker läutet
        bed.releaseHeld()
        await bed.waitLoaded(2)
        #expect(bed.loaded[1].cards.isEmpty, "die Lesung mit offenem Tor wird nicht übernommen")
        await bed.waitUntilStarts(starts + 1)
        await bed.waitCards { !$0.contains("y") && !$0.isEmpty }
        #expect(bed.loaded.last?.outcome == .adopted)
        #expect(Set(bed.cards) == ["b", "c"], "der Folgelauf liest das Tor frisch: keine Karte „nur entfernt“")
    }

    /// FG7 (Jugendschutz): Unter Sperre zählt eine entfernte Fassung nie. „Frei“ gesperrt: Weder die Karte „nur entfernt“
    /// (`y`) noch „Quiet Orbit“ (`c`, samt entfernter Zeile `zc`) erscheinen, obwohl das Schreib-Tor offen ist; nach dem
    /// Entsperren sind sie da (der Unterschied kommt von der Sperre, nicht von fehlenden Daten).
    @Test func fg7ALockedGroupHidesGoneVersionsAndTheirCards() async throws {
        let bed = try await start(pin: true, writeGate: true)
        defer { bed.tearDown() }
        try #require(bed.cards.contains("y"), "Voraussetzung: entsperrt zeigt der Tab die Karte „nur entfernt“")
        try await bed.lockGroup("Frei")
        await bed.waitCards { $0 == ["b"] }
        #expect(bed.cards == ["b"])
        #expect(bed.rows == ["a", "b", "c", "z", "zc"], "gelesen, nichts geschrieben")
        try await bed.unlock()
        await bed.waitCards { Set($0) == ["b", "c", "y"] }
        #expect(Set(bed.cards) == ["b", "c", "y"])
    }
}
#endif
