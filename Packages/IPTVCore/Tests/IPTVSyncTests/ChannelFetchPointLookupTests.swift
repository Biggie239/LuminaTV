import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Deckt die fünf Punktabfragen ab, die bis Schritt 6 direkt in der Oberfläche gebaut wurden
/// (`SearchScreen`, `SourceChannelListView`, `HomeScreen+ContinueWatching` ×2,
/// `HomeScreen+ContinueWatchingVisibility`).
///
/// **Das ist der eigentliche Gewinn dieses PRs.** Für die App-Targets gibt es kein Test-Target;
/// solange diese Abfragen in Ansichten standen, waren sie überhaupt nicht prüfbar. Als
/// Paket-Bauer sind sie es — und die Ränder, die hier festgeschrieben werden, sind genau die, an
/// denen sich ein späterer Generationsfilter (B-612) verrechnen könnte.
@Suite struct ChannelFetchPointLookupTests {
    private struct Fixture {
        let context: ModelContext
        let sourceID: UUID
        let otherSourceID: UUID
    }

    /// Fester Bestand mit allen Mehrdeutigkeiten, um die es hier geht: derselbe Titel zweimal
    /// (Sprach-/Qualitätsvariante), dieselbe `streamID` zweimal in verschiedenen Gruppen, eine
    /// zweite Quelle und eine andere Art als Gegenprobe.
    private func makeStore() throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let otherSourceID = UUID()
        let context = ModelContext(container)
        func add(
            _ streamID: String, _ name: String, group: String?, kind: ChannelKind, source: UUID,
            seriesKey: String? = nil
        ) {
            context.insert(CachedChannel(
                streamID: streamID, name: name, groupTitle: group, kind: kind, sourceID: source,
                seriesKey: seriesKey
            ))
        }
        add("s1", "Tatort", group: "Serien DE", kind: .series, source: sourceID, seriesKey: "tatort")
        add("s2", "Tatort", group: "Serien HD", kind: .series, source: sourceID, seriesKey: "tatort-hd")
        add("s3", "Lindenstraße", group: "Serien DE", kind: .series, source: sourceID, seriesKey: "linden")
        // Dieselbe streamID zweimal: einmal sichtbar, einmal in einer ausgeblendeten Gruppe.
        add("dup", "Doppelt", group: "Sichtbar", kind: .live, source: sourceID)
        add("dup", "Doppelt", group: "### Werbung ###", kind: .live, source: sourceID)
        // Gegenproben: andere Quelle, andere Art.
        add("s1", "Tatort", group: "Serien DE", kind: .series, source: otherSourceID, seriesKey: "tatort")
        add("dup", "Doppelt", group: "Sichtbar", kind: .vod, source: sourceID)
        try context.save()
        return Fixture(context: context, sourceID: sourceID, otherSourceID: otherSourceID)
    }

    /// Alle Zeilen dieser Vorlage tragen die Alt-Generation (`nil`) — genau der Bestand jedes
    /// Nutzers vor dem ersten Import mit Umschwenk. Diese Suite prüft deshalb weiterhin die
    /// Auswahl-Ränder; die Generations-Sichtbarkeit steht in
    /// `CatalogGenerationInvisibilityTests`.
    private func legacyScope(_ sourceID: UUID, _ kind: ChannelKind) -> ChannelFetch.Scope {
        ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: nil)
    }

    @Test func titelSucheMeldetMehrdeutigkeitUndTrenntQuellen() throws {
        let fixture = try makeStore()
        let context = fixture.context
        let sourceID = fixture.sourceID
        let otherSourceID = fixture.otherSourceID
        // Der Aufrufer unterscheidet „genau einer" von „mehrdeutig" — dafür muss die Abfrage die
        // ZWEITE Zeile tatsächlich liefern, sonst sähe ein Duplikat wie ein eindeutiger Treffer aus.
        let ambiguous = try context.fetch(
            ChannelFetch.seriesByExactTitle(scope: legacyScope(sourceID, .series), title: "Tatort", limit: 2)
        )
        #expect(ambiguous.count == 2)
        let unique = try context.fetch(
            ChannelFetch.seriesByExactTitle(scope: legacyScope(sourceID, .series), title: "Lindenstraße", limit: 2)
        )
        #expect(unique.count == 1)
        // Der Titel existiert in beiden Quellen — die zweite darf nicht mitgezählt werden.
        let foreign = try context.fetch(
            ChannelFetch.seriesByExactTitle(scope: legacyScope(otherSourceID, .series), title: "Tatort", limit: 2)
        )
        #expect(foreign.count == 1)
    }

    @Test func episodenSucheFindetUeberDieStreamID() throws {
        let fixture = try makeStore()
        let context = fixture.context
        let sourceID = fixture.sourceID
        let found = try context.fetch(
            ChannelFetch.seriesEpisodeByStreamID(scope: legacyScope(sourceID, .series), streamID: "s3")
        )
        #expect(found.first?.seriesKey == "linden")
        let missing = try context.fetch(
            ChannelFetch.seriesEpisodeByStreamID(scope: legacyScope(sourceID, .series), streamID: "gibtesnicht")
        )
        #expect(missing.isEmpty)
    }

    /// Der Kern: Wäre diese Abfrage gedeckelt, könnte sie ausgerechnet die
    /// ausgeblendete Zeile liefern — und die ausgeblendete Kategorie erschiene doch in den Treffern.
    @Test func streamIDSucheLiefertBEIDEZeilenEinesDuplikats() throws {
        let fixture = try makeStore()
        let context = fixture.context
        let sourceID = fixture.sourceID
        let matches = try context.fetch(
            ChannelFetch.allByStreamID(streamID: "dup", scope: legacyScope(sourceID, .live))
        )
        #expect(matches.count == 2)
        // Erst diese Auswahl macht die Ungedeckeltheit nutzbar — sie ist der Grund für den Bauer.
        #expect(matches.first { $0.groupTitle == "Sichtbar" } != nil)
        #expect(matches.first { $0.groupTitle == "### Werbung ###" } != nil)
    }

    @Test func erstTrefferSucheDeckeltAufEineZeileUndTrenntArten() throws {
        let fixture = try makeStore()
        let context = fixture.context
        let sourceID = fixture.sourceID
        let first = try context.fetch(
            ChannelFetch.firstByStreamID(streamID: "dup", scope: legacyScope(sourceID, .live))
        )
        #expect(first.count == 1)
        // Dieselbe streamID liegt auch als VOD vor — die Art muss trennen.
        let asVOD = try context.fetch(
            ChannelFetch.firstByStreamID(streamID: "dup", scope: legacyScope(sourceID, .vod))
        )
        #expect(asVOD.first?.kindRawValue == ChannelKind.vod.rawValue)
    }

    @Test func titelMengeFindetAlleAngefragtenUndNichtsSonst() throws {
        let fixture = try makeStore()
        let context = fixture.context
        let sourceID = fixture.sourceID
        let rows = try context.fetch(
            ChannelFetch.seriesByTitles(scope: legacyScope(sourceID, .series), titles: ["Tatort", "Lindenstraße"])
        )
        #expect(rows.count == 3)
        #expect(Set(rows.map(\.name)) == ["Tatort", "Lindenstraße"])
        let none = try context.fetch(
            ChannelFetch.seriesByTitles(scope: legacyScope(sourceID, .series), titles: ["Unbekannt"])
        )
        #expect(none.isEmpty)
    }
}
