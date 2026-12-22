#if DEBUG
import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Eine Favoritenzeile der Bühne in Kurzform.
struct FavoriteRowSpec: Sendable {
    var stream: String
    var key: String?
    var kind: ChannelKind = .vod
    var foreignSource = false
    var seriesKey: String?
}

struct FavoriteRuleVector: Sendable, CustomTestStringConvertible {
    let name: String
    let rows: [FavoriteRowSpec]
    /// Indizes der Zeilen, die Mitglied sein müssen.
    let members: [Int]
    var testDescription: String { name }
}

/// B-908 P5b-2a (Plan §29.17.3 A9, §29.17.7 TM1 bis TM7): **Eine** Regel für Anzeige und Mutation. Jeder Vektor läuft
/// zweimal: Die Anzeige (`isFavorite`, der Stern) und die Löschmenge von `off` (`setTitleFavorite`) müssen dieselben
/// Zeilen meinen. TM5 (M3U-Gruppenanker samt Faltung) gehört zu P5b-3.
///
/// Die Suite hängt im seriellen Stamm der Stempel-Suiten: Das Schreib-Gate und seine Generation sind ein Zustand im Prozess.
extension WatchProgressTitleStamp {
    @Suite("Titel-Favorit: gemeinsame Regel (B-908 P5b-2a)") struct TitleFavoriteMembershipRule {
        static let vectors: [FavoriteRuleVector] = [
            FavoriteRuleVector(name: "TM1 leere Kennung auf einem Deck-Anker", rows: [FavoriteRowSpec(stream: "11")], members: [0]),
            FavoriteRuleVector(name: "TM2 gleiche Kennung auf einem Deck-Anker", rows: [FavoriteRowSpec(stream: "12", key: "t:603")], members: [0]),
            FavoriteRuleVector(name: "TM3 fremde Kennung auf einem Deck-Anker (Stream-Kennung wiederverwendet)",
                   rows: [FavoriteRowSpec(stream: "11", key: "t:fremd")], members: []),
            FavoriteRuleVector(name: "TM3 fremde Kennung neben einer leeren auf dem anderen Anker",
                   rows: [FavoriteRowSpec(stream: "11", key: "t:fremd"), FavoriteRowSpec(stream: "12")], members: [1]),
            // P6-7a, Plan §30.m, E21 (a): Ein Stern an einer entfernten Fassung zählt für den Titel. Früher (D4) war eine passende
            // Kennung außerhalb des Decks kein Mitglied; der Anker „99“ hat hier keine Katalogzeile, ist also entfernt.
            // Der Gegenfall (Anker mit ausgeblendeter Katalogzeile, kein Mitglied) steht in `TitleFavoriteGoneWrites`.
            FavoriteRuleVector(
                name: "TM4 passende Kennung auf einem entfernten Anker (E21 a)",
                rows: [FavoriteRowSpec(stream: "99", key: "t:603")], members: [0]),
            FavoriteRuleVector(name: "TM6 Duplikate: alle Zeilen der Anker sind Mitglieder",
                   rows: [FavoriteRowSpec(stream: "11"), FavoriteRowSpec(stream: "11", key: "t:603"), FavoriteRowSpec(stream: "12")], members: [0, 1, 2]),
            FavoriteRuleVector(name: "TM7 fremde Quelle", rows: [FavoriteRowSpec(stream: "11", foreignSource: true)], members: []),
            FavoriteRuleVector(name: "TM7 fremde Art", rows: [FavoriteRowSpec(stream: "11", kind: .series)], members: []),
            FavoriteRuleVector(name: "TM7 Verzeichnisform (Serienschlüssel statt Stream)",
                   rows: [FavoriteRowSpec(stream: "11", seriesKey: "serie")], members: []),
            FavoriteRuleVector(name: "TM7 Verzeichnisform ohne Stream-Kennung",
                   rows: [FavoriteRowSpec(stream: "", kind: .series, seriesKey: "serie")], members: [])
        ]

        @Test(arguments: vectors) func anzeigeUndLoeschmengeFolgenDerselbenRegel(_ vector: FavoriteRuleVector) async throws {
            let bed = try FavoriteBed()
            let foreign = UUID()
            var ids: [UUID] = []
            for spec in vector.rows {
                ids.append(try bed.favorite(
                    spec.stream, key: spec.key, kind: spec.kind, source: spec.foreignSource ? foreign : nil, seriesKey: spec.seriesKey
                ))
            }
            let expected = Set(vector.members.map { ids[$0] })

            // Anzeige: die reine Regel über alle gespeicherten Zeilen.
            let deck = try await bed.favoriteDeck()
            let rows = try bed.rows()
            let gone = try await GoneRig(wrapping: bed, form: .film).gone(deck)
            let shown = Set(TitleFavoriteMembership.members(rows: rows, deck: deck, gone: gone).map(\.id))
            #expect(shown == expected, "Mitglieder laut Regel")
            #expect(TitleFavoriteMembership.isFavorite(rows: rows, deck: deck, gone: gone) == !expected.isEmpty, "Stern gefüllt, wenn es ein Mitglied gibt")

            // Mutation: `off` löscht genau die Mitglieder, sonst nichts.
            let outcome = try await bed.tap(.off)
            #expect(outcome == (expected.isEmpty ? .unchanged : .applied))
            let remaining = Set(try bed.rows().map(\.id))
            #expect(remaining == Set(ids).subtracting(expected), "Löschmenge = Mitglieder der Anzeige")
        }

        @Test func dieMitgliederBleibenInEingabereihenfolge() async throws {
            let bed = try FavoriteBed()
            let first = try bed.favorite("12")
            let second = try bed.favorite("11")
            let deck = try await bed.deck()
            let rows = try bed.rows()
            let members = TitleFavoriteMembership.members(rows: rows, deck: deck)
            #expect(members.map(\.channelStreamID) == rows.map(\.channelStreamID).filter { ["11", "12"].contains($0) })
            #expect(Set(members.map(\.id)) == [first, second])
        }
    }
}
#endif
