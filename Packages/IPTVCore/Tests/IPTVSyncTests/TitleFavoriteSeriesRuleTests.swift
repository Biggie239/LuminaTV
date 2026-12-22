#if DEBUG
import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Eine Favoritenzeile der Serien-Bühne in Kurzform (Verzeichnis: Serienschlüssel „serie“, Gruppe „G<Fassung>“).
struct SeriesRowSpec: Sendable {
    var stream = ""
    var key: String?
    var kind: ChannelKind = .series
    var foreignSource = false
    var seriesKey: String?
    var group: String?
}

struct SeriesRuleVector: Sendable, CustomTestStringConvertible {
    let name: String
    let form: TitleForm
    let rows: [SeriesRowSpec]
    /// Indizes der Zeilen, die Mitglied sein müssen.
    let members: [Int]
    var testDescription: String { "\(name) [\(form.testDescription)]" }
}

/// B-908 P5b-3a (Plan §29.23.5 TM5a bis TM5i, TMX1, Korrektur D5): Die Verzeichnis-Form der **einen** Regel für Anzeige und
/// Mutation. Jeder Vektor läuft zweimal: Die Anzeige (`members`, der Stern) und die Löschmenge von `off`
/// (`setTitleFavorite`) müssen dieselben Zeilen meinen. Kanonische Verzeichnisform: `seriesKey` nicht leer **und**
/// Stream-Kennung leer.
///
/// Die Suite hängt im seriellen Stamm der Stempel-Suiten (Schreib-Gate und seine Generation sind Prozesszustand).
extension WatchProgressTitleStamp {
    @Suite("Titel-Favorit Serie: gemeinsame Regel (B-908 P5b-3a)") struct TitleFavoriteSeriesRule {
        private static func directory(_ name: String, _ rows: [SeriesRowSpec], _ members: [Int]) -> SeriesRuleVector {
            SeriesRuleVector(name: name, form: .directory, rows: rows, members: members)
        }

        static let vectors: [SeriesRuleVector] = [
            directory("TM5a leere Kennung auf dem Deck-Anker",
                      [SeriesRowSpec(seriesKey: "serie", group: "G11")], [0]),
            directory("TM5a gleiche Kennung auf dem Deck-Anker der anderen Fassung",
                      [SeriesRowSpec(key: "t:603", seriesKey: "serie", group: "G12")], [0]),
            directory("TM5b gleicher Serienschlüssel, Gruppe außerhalb des Decks",
                      [SeriesRowSpec(key: "t:603", seriesKey: "serie", group: "Fremd")], []),
            directory("TM5b gleiche Gruppe, anderer Serienschlüssel",
                      [SeriesRowSpec(seriesKey: "andere", group: "G11")], []),
            directory("TM5d fremde Kennung auf dem Deck-Anker",
                      [SeriesRowSpec(key: "t:fremd", seriesKey: "serie", group: "G11")], []),
            directory("TM5d fremde Kennung neben einer leeren auf dem anderen Anker",
                      [SeriesRowSpec(key: "t:fremd", seriesKey: "serie", group: "G11"),
                       SeriesRowSpec(seriesKey: "serie", group: "G12")], [1]),
            directory("TM5e Stream-Zeile im Verzeichnis-Deck",
                      [SeriesRowSpec(stream: "11")], []),
            directory("TM5f Duplikate: alle Zeilen der Anker sind Mitglieder, in Eingabereihenfolge",
                      [SeriesRowSpec(seriesKey: "serie", group: "G11"), SeriesRowSpec(key: "t:603", seriesKey: "serie", group: "G11"),
                       SeriesRowSpec(seriesKey: "serie", group: "G12")], [0, 1, 2]),
            directory("TM5g andere Quelle",
                      [SeriesRowSpec(foreignSource: true, seriesKey: "serie", group: "G11")], []),
            directory("TM5g andere Art",
                      [SeriesRowSpec(kind: .vod, seriesKey: "serie", group: "G11")], []),
            directory("TM5h Mischform: Serienschlüssel und Stream-Kennung gefüllt",
                      [SeriesRowSpec(stream: "11", seriesKey: "serie", group: "G11")], []),
            directory("TM5i leerer Serienschlüssel",
                      [SeriesRowSpec(seriesKey: "", group: "G11")], []),
            // Die Stream-Form (Xtream): Verzeichnis- und Mischzeilen sind dort nie Mitglied.
            SeriesRuleVector(name: "TM5e Verzeichniszeile im Stream-Deck", form: .xtream,
                             rows: [SeriesRowSpec(seriesKey: "serie", group: "G11")], members: []),
            SeriesRuleVector(name: "TM5h Mischform im Stream-Deck", form: .xtream,
                             rows: [SeriesRowSpec(stream: "11", seriesKey: "serie")], members: []),
            SeriesRuleVector(name: "TM5i leerer Serienschlüssel im Stream-Deck", form: .xtream,
                             rows: [SeriesRowSpec(stream: "11", seriesKey: "")], members: []),
            SeriesRuleVector(name: "TM5a Stream-Zeile auf einem Deck-Anker", form: .xtream,
                             rows: [SeriesRowSpec(stream: "11"), SeriesRowSpec(stream: "12", key: "t:603")], members: [0, 1]),
            SeriesRuleVector(name: "TMX1 Zeile der Art Film mit gleicher Stream-Kennung", form: .xtream,
                             rows: [SeriesRowSpec(stream: "11", kind: .vod)], members: []),
            SeriesRuleVector(name: "TMX1 fremde Kennung auf dem Deck-Anker", form: .xtream,
                             rows: [SeriesRowSpec(stream: "11", key: "t:fremd")], members: [])
        ]

        @Test(arguments: vectors) func anzeigeUndLoeschmengeFolgenDerselbenRegel(_ vector: SeriesRuleVector) async throws {
            let bed = try FavoriteBed(form: vector.form)
            let foreign = UUID()
            var ids: [UUID] = []
            for spec in vector.rows {
                ids.append(try bed.favorite(
                    spec.stream, key: spec.key, kind: spec.kind, source: spec.foreignSource ? foreign : nil,
                    seriesKey: spec.seriesKey, group: spec.group
                ))
            }
            let expected = Set(vector.members.map { ids[$0] })

            // Anzeige: die reine Regel über alle gespeicherten Zeilen, in Eingabereihenfolge.
            let deck = try await bed.favoriteDeck()
            let rows = try bed.rows()
            let members = TitleFavoriteMembership.members(rows: rows, deck: deck)
            #expect(Set(members.map(\.id)) == expected, "Mitglieder laut Regel")
            #expect(members.map(\.id) == rows.map(\.id).filter(expected.contains), "Eingabereihenfolge")
            #expect(TitleFavoriteMembership.isFavorite(rows: rows, deck: deck) == !expected.isEmpty)

            // Mutation: `off` löscht genau die Mitglieder, sonst nichts; übrige Zeilen bleiben bitgleich.
            let others = try bed.snapshot().filter { !expected.contains($0.id) }
            let outcome = try await bed.tap(.off)
            #expect(outcome == (expected.isEmpty ? .unchanged : .applied))
            #expect(Set(try bed.rows().map(\.id)) == Set(ids).subtracting(expected), "Löschmenge = Mitglieder der Anzeige")
            #expect(try bed.snapshot() == others, "die übrigen Zeilen bleiben bitgleich")
        }

        /// TM5c: Eine Fassung im Eimer „ohne Gruppe“ — die Faltung (leere Gruppe wie `nil`) macht die Regel selbst.
        @Test(arguments: [nil, ""] as [String?]) func tm5cLeereGruppeUndNilSindDerselbeEimer(_ group: String?) async throws {
            let bed = try FavoriteBed(versions: ["12"], form: .directory)
            // Die Fassung ohne Gruppe: eine Katalogzeile mit `nil` (der Eimer), beim Einfügen gefaltet.
            let context = ModelContext(bed.container)
            context.insert(CachedSeries(
                sourceID: bed.source, groupTitle: nil, seriesKey: FavoriteBed.directoryKey, displayTitle: "Serie",
                importOrder: 1, generation: bed.generation, titleKey: bed.key
            ))
            try context.save()
            let row = try bed.favorite("", kind: .series, seriesKey: FavoriteBed.directoryKey, group: group)
            let other = try bed.favorite("", kind: .series, seriesKey: FavoriteBed.directoryKey, group: "G12")

            let ref = SeriesDirectoryRef(sourceID: bed.source, groupTitle: nil, seriesKey: FavoriteBed.directoryKey)
            let result = try await TitleGroupingReadGate.$testOverride.withValue(true) {
                try await ChannelCacheRepository.make(modelContainer: bed.container)
                    .seriesDirectoryDeck(entry: ref, titleKey: bed.key, locks: .off, userEnabled: true)
            }
            let deck = TitleFavoriteDeck.directory(try #require(result.deck))
            let members = TitleFavoriteMembership.members(rows: try bed.rows(), deck: deck)
            #expect(Set(members.map(\.id)) == [row, other], "\(String(describing: group)) und nil sind dieselbe Gruppe")
        }

        @Test func tm5cDieLoeschmengeVonOffNimmtDieZeileMitLeererGruppeMit() async throws {
            let bed = try FavoriteBed(versions: [], form: .directory)
            let context = ModelContext(bed.container)
            context.insert(CachedSeries(
                sourceID: bed.source, groupTitle: nil, seriesKey: FavoriteBed.directoryKey, displayTitle: "Serie",
                importOrder: 1, generation: bed.generation, titleKey: bed.key
            ))
            context.insert(CachedSeries(
                sourceID: bed.source, groupTitle: "G12", seriesKey: FavoriteBed.directoryKey, displayTitle: "Serie",
                importOrder: 2, generation: bed.generation, titleKey: bed.key
            ))
            try context.save()
            try bed.favorite("", kind: .series, seriesKey: FavoriteBed.directoryKey, group: "")
            let ticket = await bed.run {
                TitleFavoriteTicket(
                    origin: .directory(SeriesDirectoryRef(sourceID: bed.source, groupTitle: "G12", seriesKey: FavoriteBed.directoryKey)),
                    titleKey: bed.key, deckGeneration: bed.generation, intent: .off, lockBox: bed.box,
                    lockRevision: bed.box.reading.revision, gateGeneration: TitleGroupingReleaseGate.snapshot.generation,
                    resetEpoch: ActivityQuiesce.current.epoch, rounds: bed.rounds, round: bed.rounds.begin(),
                    userGeneration: TitleGroupingUserSetting.generation
                )
            }
            #expect(try await bed.set(ticket) == .applied)
            #expect(try bed.rows().isEmpty, "die Zeile mit leerer Gruppe ist Mitglied der Fassung ohne Gruppe")
        }

        @Test func dasDeckBestimmtDieFormDerRegelNichtDieZeile() async throws {
            let bed = try FavoriteBed(form: .directory)
            let streamRow = try bed.favorite("11", kind: .series)
            let directoryRow = try bed.anchor("11")
            let rows = try bed.rows()
            let deck = try await bed.favoriteDeck()
            #expect(TitleFavoriteMembership.members(rows: rows, deck: deck).map(\.id) == [directoryRow])
            #expect(!TitleFavoriteMembership.members(rows: rows, deck: deck).map(\.id).contains(streamRow))
        }

        @Test func dasDeckEnthaeltNurEigeneAnker() async throws {
            let verzeichnis = try FavoriteBed(form: .directory)
            let stream = try FavoriteBed(form: .xtream)
            let directoryDeck = try await verzeichnis.favoriteDeck()
            let streamDeck = try await stream.favoriteDeck()
            #expect(directoryDeck.contains(verzeichnis.origin("11")))
            #expect(!directoryDeck.contains(stream.origin("11")), "Stream-Ursprung im Verzeichnis-Deck")
            #expect(!streamDeck.contains(verzeichnis.origin("11")), "Verzeichnis-Ursprung im Stream-Deck")
            #expect(!streamDeck.contains(.film(sourceID: stream.source, streamID: "11")), "Film-Ursprung im Serien-Deck")
            #expect(!streamDeck.contains(stream.origin("99")), "Anker außerhalb des Decks")
            #expect(directoryDeck.kind == .series && streamDeck.kind == .series)
            #expect(directoryDeck.titleKey == verzeichnis.key && streamDeck.titleKey == stream.key)
        }
    }
}
#endif
