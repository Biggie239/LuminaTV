import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P6-7c-1a, Plan §30.q.7 GL2, GL3, GL7: Die Faltung mit **entfernten** Zeilen ist rein. Alle Fixtures sind erfunden.
struct TitleFavoriteGoneFoldTests {
    private let source = UUID()

    private func identity(_ key: String) -> TitleListIdentity? { TitleListIdentity(sourceID: source, kind: .series, titleKey: key) }

    private func row(_ anchor: FavoriteAnchor, at seconds: TimeInterval) -> TitleFavoriteListing.Row {
        TitleFavoriteListing.Row(id: UUID(), anchor: anchor, storedTitleKey: nil, addedAt: Date(timeIntervalSince1970: seconds))
    }

    private func removed(
        _ row: TitleFavoriteListing.Row, key: String, form: TitleFavoriteListing.EntryForm, fallback: FavoriteAnchor?
    ) -> TitleFavoriteListing.Removed {
        TitleFavoriteListing.Removed(row: row, identity: identity(key)!, form: form, fallback: fallback)
    }

    private func fold(
        _ rows: [TitleFavoriteListing.Row], removed: [TitleFavoriteListing.Removed], keys: [UUID: String]
    ) -> [TitleFavoriteListing.Entry] {
        TitleFavoriteListing.fold(rows: rows, removed: removed) { keys[$0.id].flatMap(identity) }
    }

    /// GL2: Die entfernte Zeile ist Mitglied neben einem gezeigten Mitglied: Vertreter bleibt das früheste **gezeigte**, das
    /// Datum ist das früheste **aller** Mitglieder. Rot, wenn die entfernte Zeile den Vertreter stellt oder das Datum nicht senkt.
    @Test func gl2EntfernteZeileNebenGezeigtemMitglied() {
        let shown = row(.stream("a"), at: 200)
        let gone = row(.stream("x"), at: 100)
        let entries = fold([shown], removed: [removed(gone, key: "t:1", form: .stream, fallback: .stream("b"))], keys: [shown.id: "t:1"])
        #expect(entries.count == 1)
        let entry = entries[0]
        #expect(entry.representative == .stream("a") && entry.representativeIsMember)
        #expect(entry.memberIDs == [shown.id, gone.id])
        #expect(entry.sortDate == Date(timeIntervalSince1970: 100))
        #expect(entry.origins[.stream] == .stream("a"), "der Ursprung ist die vorhandene Fassung, nie die entfernte Zeile")
    }

    /// GL2b (Faltung): ohne entfernte Zeilen gelten die festen Erwartungen der Faltung von P6-3a (Vertreter, Mitglieder, Datum, `origins`).
    @Test func gl2bOhneEntfernteZeilenWieBisher() {
        let first = row(.stream("a"), at: 300)
        let second = row(.stream("b"), at: 100)
        let single = row(.stream("c"), at: 200)
        let plain = fold([first, single, second], removed: [], keys: [first.id: "t:1", second.id: "t:1"])
        #expect(plain.map(\.representative) == [.stream("c"), .stream("b")])
        #expect(plain.map(\.memberIDs) == [[single.id], [second.id, first.id]])
        #expect(plain.map(\.sortDate) == [Date(timeIntervalSince1970: 200), Date(timeIntervalSince1970: 100)])
        #expect(plain.map(\.origins) == [[.stream: .stream("c")], [.stream: .stream("b")]])
        #expect(plain.allSatisfy { $0.representativeIsMember })
    }

    /// GL3: Nur entfernte Zeilen: Der Vertreter ist die erste freie Fassung (`fallback`), `representativeIsMember` ist falsch,
    /// `memberIDs` beginnt nicht mit einer Vertreter-Zeile. Rot ohne den Eintrag.
    @Test func gl3NurEntfernteZeilenVertreterIstDieErsteFreieFassung() {
        let gone = row(.stream("x"), at: 100)
        let entries = fold([], removed: [removed(gone, key: "t:1", form: .stream, fallback: .stream("b"))], keys: [:])
        #expect(entries.count == 1)
        #expect(entries[0].representative == .stream("b") && !entries[0].representativeIsMember)
        #expect(entries[0].memberIDs == [gone.id] && entries[0].origins[.stream] == .stream("b"))
    }

    /// GL3b / F-2: Eine entfernte Zeile ohne freie Fassung und ohne gezeigtes Mitglied ihrer Form ist kein Mitglied und kein Eintrag.
    @Test func gl3bOhneUrsprungKeinMitgliedKeinEintrag() {
        let gone = row(.stream("x"), at: 100)
        #expect(fold([], removed: [removed(gone, key: "t:1", form: .stream, fallback: nil)], keys: [:]).isEmpty)
        // Eine Form nur aus entfernten Zeilen neben einem Mitglied der anderen Form ohne eigenen Ursprung: kein Mitglied.
        let directory = row(.series(seriesKey: "d", groupTitle: "G"), at: 200)
        let entries = fold(
            [directory], removed: [removed(gone, key: "t:1", form: .stream, fallback: nil)], keys: [directory.id: "t:1"]
        )
        #expect(entries.count == 1 && entries[0].memberIDs == [directory.id])
        #expect(entries[0].origins[.stream] == nil && entries[0].origins[.directory] == .series(seriesKey: "d", groupTitle: "G"))
    }

    /// GL7 (Faltung): Ein verschmolzener Serien-Eintrag hat je Form einen Ursprung: gezeigt, sonst die erste freie Fassung der Form.
    @Test func gl7VerschmolzeneSerieUrsprungJeForm() {
        let directory = row(.series(seriesKey: "d", groupTitle: "G"), at: 200)
        let goneStream = row(.stream("x"), at: 150)
        let entries = fold(
            [directory], removed: [removed(goneStream, key: "t:1", form: .stream, fallback: .stream("s"))],
            keys: [directory.id: "t:1"]
        )
        #expect(entries.count == 1)
        #expect(entries[0].origins == [.directory: .series(seriesKey: "d", groupTitle: "G"), .stream: .stream("s")])
        #expect(entries[0].memberIDs == [directory.id, goneStream.id])
    }

    /// Die Position folgt dem frühesten Datum aller Mitglieder (die Liste bleibt „zuletzt favorisiert zuerst“).
    @Test func positionFolgtDemFruehestenDatumAllerMitglieder() {
        let newest = row(.stream("n"), at: 500)
        let shown = row(.stream("a"), at: 300)
        let gone = row(.stream("x"), at: 100)
        let entries = fold(
            [newest, shown], removed: [removed(gone, key: "t:1", form: .stream, fallback: .stream("b"))],
            keys: [newest.id: "t:9", shown.id: "t:1"]
        )
        #expect(entries.map(\.representative) == [.stream("n"), .stream("a")], "500 vor 100, der Titel steht an der Stelle von 100")
        let onlyGone = fold(
            [newest], removed: [removed(gone, key: "t:1", form: .stream, fallback: .stream("b"))], keys: [newest.id: "t:9"]
        )
        #expect(onlyGone.map(\.representative) == [.stream("n"), .stream("b")])
    }
}
