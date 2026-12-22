import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P6-1, Plan §30.d SU1 bis SU8: Die Suche zeigt einen Titel einmal. Alle Fixtures sind erfunden.
@MainActor
struct CatalogSearcherTitlesTests {
    private let world: TitleListWorld

    init() throws { world = try TitleListWorld() }

    private func streams(_ results: SearchResults) -> [String] { results.movies.map(\.streamID) }

    // MARK: - SU1

    /// SU1: Ohne Betriebsart bitgleich zur Basis, Zählnaht 0. Rot, wenn die Menge immer geführt wird: Dann steht
    /// nur eine der beiden Fassungen im Ergebnis, und die Naht zählt.
    @Test func su1OhneBetriebsartBitgleichZurBasis() async throws {
        world.version("a", "Alpha")
        world.version("b", "Beta")
        let fetches = TitleListCounter()
        let none = try await world.search(mode: nil, probe: world.countingProbe(fetches))
        let off = try await world.search(mode: TitleListWorld.ungrouped, probe: world.countingProbe(fetches))
        #expect(streams(none) == ["a", "b"])
        #expect(none.movies == off.movies, "Betriebsart aus ist dasselbe wie keine")
        #expect(none.hiddenMark == nil)
        #expect(fetches.value == 0)
    }

    // MARK: - SU2

    /// SU2: Zwei Fassungen, beide Treffer: eine Karte, die erste in Sortierfolge. Rot, wenn die Menge nicht geführt
    /// wird.
    @Test func su2ZweiFassungenEineKarteDieErsteInSortierfolge() async throws {
        world.version("b", "Beta")
        world.version("a", "Alpha")
        world.version("c", "Gamma", key: "t:2")
        let results = try await world.search()
        #expect(streams(results) == ["a", "c"])
    }

    // MARK: - SU3, SU4

    /// SU3: Gesperrte Zeile zuerst (Kategorie oder einzelner Sender), freie danach: die freie erscheint, die
    /// gesperrte nie. Rot, wenn der Sperrfilter in der Seitensammlung fehlt. Eine gesperrte Zeile hat nie eine eigene
    /// Identität (ihr Anker ist nicht frei), deshalb kann sie auch bei später Prüfung keine Kennung verbrauchen; den
    /// Weg „Kennung vor der Sichtbarkeit“ belegen SU3b und SU4.
    @Test func su3GesperrteZeileZuerstDieFreieErscheint() async throws {
        world.version("a", "Alpha", group: "Gesperrt")
        world.version("b", "Beta", group: "Frei")
        world.version("c", "Gamma", key: "t:2", group: "Frei")
        let byGroup = try await world.search(locks: world.locked(["Gesperrt"]))
        #expect(streams(byGroup) == ["b", "c"])
        let byChannel = try await world.search(locks: world.lockedChannel("a"))
        #expect(streams(byChannel) == ["b", "c"])
    }

    /// SU3b: Eine Zeile aus einer Anbieter-Kategorie („##“) steht zuerst und hat einen freien Anker mit gültiger
    /// Kennung. Sie darf die sichtbare Fassung desselben Titels nicht unterdrücken. Rot, wenn die Kennung vor der
    /// Sichtbarkeit verbraucht wird.
    @Test func su3bAnbieterMarkerVerbrauchtKeineKennung() async throws {
        world.version("a", "Alpha", group: "## Anbieter")
        world.version("b", "Beta", group: "Sichtbar")
        let results = try await world.search()
        #expect(streams(results) == ["b"])
    }

    /// SU4: Ausgeblendete Zeile zuerst: wie SU3.
    @Test func su4AusgeblendeteZeileZuerstDieSichtbareErscheint() async throws {
        world.version("a", "Alpha", group: "Weg")
        world.version("b", "Beta", group: "Sichtbar")
        world.hide("Weg")
        let results = try await world.search()
        #expect(streams(results) == ["b"])
    }

    // MARK: - SU5, SU6 (K11)

    /// SU5: Der Favorit ist Fassung B, A steht alphabetisch davor: nur B, mit Abzeichen. Rot, wenn der Vorlauf die
    /// Kennung nicht einträgt: Dann stünde A im Hauptlauf vor B.
    @Test func su5FavoritVertrittDenTitelMitAbzeichen() async throws {
        world.version("a", "Alpha")
        world.version("b", "Beta")
        world.favorite("b")
        let results = try await world.search()
        #expect(streams(results) == ["b"])
        #expect(results.favoriteChannelIDs == Set(results.movies.map(\.id)))
    }

    /// SU6: Zwei favorisierte Fassungen: eine Karte. Rot, wenn der Vorlauf nicht entdoppelt.
    @Test func su6ZweiFavorisierteFassungenEineKarte() async throws {
        world.version("a", "Alpha")
        world.version("b", "Beta")
        world.version("c", "Gamma")
        world.favorite("b")
        world.favorite("a")
        let results = try await world.search()
        #expect(streams(results) == ["a"], "die erste in Sortierfolge, c steht nicht mehr daneben")
        #expect(results.favoriteChannelIDs == Set(results.movies.map(\.id)))
    }

    /// Eine Fassung in ausgeblendeter Kategorie, die Favorit ist, verbraucht keine Kennung (Filter vor dem Bündeln).
    @Test func su6bFavoritInAusgeblendeterKategorieVerbrauchtKeineKennung() async throws {
        world.version("a", "Alpha", group: "Weg")
        world.version("b", "Beta", group: "Sichtbar")
        world.hide("Weg")
        world.favorite("a")
        let results = try await world.search()
        #expect(streams(results) == ["b"])
    }

    // MARK: - SU7

    /// SU7: 31 Titel mit je zwei Fassungen, Deckel 30: 30 Titel. Rot, wenn der Deckel Zeilen zählt.
    @Test func su7DeckelZaehltTitel() async throws {
        for index in 0..<31 {
            let number = String(format: "%02d", index)
            world.version("a\(index)", "\(number) A", key: "t:\(index)", order: index * 2)
            world.version("b\(index)", "\(number) B", key: "t:\(index)", order: index * 2 + 1)
        }
        let results = try await world.search()
        #expect(results.movies.count == 30)
        #expect(Set(results.movies.map(\.titleKey)).count == 30, "dreißig verschiedene Titel")
    }

    // MARK: - SU8 (K2)

    /// SU8: Unter Sperre bleibt eine Zeile mit gesperrter Zweitzeile eigene Karte; die streng freie Fassung
    /// vertritt den Titel. Rot, wenn das strenge Urteil entfällt: Dann verbrauchte X die Kennung und Y fehlte.
    @Test func su8GesperrteZweitzeileBleibtEigeneKarteDieFreieFassungVertritt() async throws {
        world.version("x", "Alpha", group: "Frei", order: 1)
        world.version("x", "Alpha", group: "Gesperrt", order: 2)
        world.version("y", "Beta", group: "Frei", order: 3)
        let locked = try await world.search(locks: world.locked(["Gesperrt"]))
        #expect(streams(locked) == ["x", "y"], "X ohne Identität, Y vertritt den Titel")
        let open = try await world.search()
        #expect(streams(open) == ["x"], "ohne Sperre sind beide Zeilen von X und Y derselbe Titel")
    }
}
