import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P6-3a, Plan §30.d FL1 bis FL5 und N1-L3: Die Faltung der Favoriten-Liste ist rein. Alle Fixtures sind erfunden.
struct TitleFavoriteListingFoldTests {
    private let source = UUID()

    private func identity(_ key: String) -> TitleListIdentity? {
        TitleListIdentity(sourceID: source, kind: .vod, titleKey: key)
    }

    private func row(_ stream: String, at seconds: TimeInterval, stored: String? = nil) -> TitleFavoriteListing.Row {
        TitleFavoriteListing.Row(
            id: UUID(), anchor: .stream(stream), storedTitleKey: stored, addedAt: Date(timeIntervalSince1970: seconds)
        )
    }

    private func fold(
        _ rows: [TitleFavoriteListing.Row], keys: [String: String]
    ) -> [TitleFavoriteListing.Entry] {
        TitleFavoriteListing.fold(rows: rows) { row in
            guard case .stream(let id) = row.anchor else { return nil }
            return keys[id].flatMap(identity)
        }
    }

    /// FL1: Zwei Zeilen eines Titels ergeben einen Eintrag; Vertreter ist die Zeile mit dem frühesten `addedAt`, beide sind
    /// Mitglieder. Rot, wenn die späteste Zeile vertritt.
    @Test func fl1ZweiZeilenEinTitelVertreterIstDieFruehesteZeile() {
        let newer = row("b", at: 200)
        let older = row("a", at: 100)
        let entries = fold([newer, older], keys: ["a": "t:1", "b": "t:1"])
        #expect(entries.count == 1)
        #expect(entries[0].representative == .stream("a"))
        #expect(entries[0].identity == identity("t:1"))
        #expect(entries[0].memberIDs == [older.id, newer.id], "Vertreter zuerst, dann die übrigen")
        #expect(entries[0].sortDate == older.addedAt)
    }

    /// FL2: Die Position folgt dem frühesten Datum des Titels, nicht dem jüngsten. Rot beim spätesten Datum.
    @Test func fl2PositionFolgtDemFruehestenDatum() {
        let newestOfTitle = row("a2", at: 300)
        let single = row("x", at: 200)
        let oldestOfTitle = row("a1", at: 100)
        let entries = fold([newestOfTitle, single, oldestOfTitle], keys: ["a1": "t:1", "a2": "t:1", "x": "t:2"])
        #expect(entries.map(\.representative) == [.stream("x"), .stream("a1")])
    }

    /// FL3: Eine Zeile ohne Identität ist ein eigener Eintrag wie auf dem Basisweg; Dubletten desselben Ankers einmal.
    /// Rot, wenn sie verworfen wird.
    @Test func fl3ZeileOhneIdentitaetIstEigenerEintrag() {
        let duplicate = row("x", at: 300)
        let first = row("x", at: 200)
        let other = row("y", at: 100)
        let entries = fold([duplicate, first, other], keys: [:])
        #expect(entries.map(\.representative) == [.stream("x"), .stream("y")])
        #expect(entries.allSatisfy { $0.identity == nil && $0.memberIDs.count == 1 })
        #expect(entries[0].memberIDs == [duplicate.id])
    }

    /// FL4 (rein): Erscheint nur die zweite Zeile eines Titels in der Eingabe (die erste war nicht zeigbar), vertritt diese.
    /// Der Leser-Test im Repository belegt, dass eine nicht zeigbare Zeile gar nicht erst hineinkommt.
    @Test func fl4NurDieZeigbareZeileVertritt() {
        let entries = fold([row("b", at: 100)], keys: ["a": "t:1", "b": "t:1"])
        #expect(entries.map(\.representative) == [.stream("b")])
    }

    /// FL5: Keine Zeile zeigbar: kein Eintrag. Rot bei einem Eintrag ohne Vertreter.
    @Test func fl5KeineZeileKeinEintrag() {
        #expect(fold([], keys: [:]).isEmpty)
    }

    /// Gleiches Datum: die Reihenfolge der Eingabe entscheidet, sowohl für den Vertreter als auch für die Position.
    @Test func gleichesDatumFolgtDerEingabe() {
        let first = row("a", at: 100)
        let second = row("b", at: 100)
        let entries = fold([first, second, row("c", at: 100)], keys: ["a": "t:1", "b": "t:1"])
        #expect(entries.map(\.representative) == [.stream("a"), .stream("c")])
        #expect(entries[0].memberIDs == [first.id, second.id])
    }

    /// N1-L3: `Reading.unbundled` faltet aus **Zeilen** und trägt nie eine Identität oder Marke; Dubletten desselben Ankers
    /// ergeben eine Karte. Rot, wenn der Bauweg eine Identität vergibt.
    @Test func n1L3UnbundledFaltetOhneIdentitaetUndHatKeineMarke() {
        let newer = row("b", at: 300)
        let rows = [newer, row("a", at: 200), row("a", at: 100)]
        let reading = TitleFavoriteListing.Reading.unbundled(rows: rows, channels: [], series: [])
        #expect(reading.entries.map(\.representative) == [.stream("b"), .stream("a")])
        #expect(reading.entries.allSatisfy { $0.identity == nil && $0.memberIDs.count == 1 })
        #expect(reading.entries[0].memberIDs == [newer.id])
        #expect(reading.hiddenMark == nil)
    }

    /// Beide Formen in **einer** Faltung: Gleiche Identität ergibt einen Eintrag über die Formen
    /// hinweg, Vertreter ist die früheste Zeile, die Position folgt ihrem Datum. Rot bei zwei getrennten Faltungen.
    @Test func eineFaltungVerschmilztStreamUndVerzeichnisform() {
        let directory = TitleFavoriteListing.Row(
            id: UUID(), anchor: .series(seriesKey: "m", groupTitle: "G"), storedTitleKey: nil,
            addedAt: Date(timeIntervalSince1970: 300)
        )
        let other = row("y", at: 200)
        let stream = row("x", at: 100)
        let entries = TitleFavoriteListing.fold(rows: [directory, other, stream]) { row in
            switch row.anchor {
            case .series: identity("t:7")
            case .stream(let id): id == "x" ? identity("t:7") : nil
            }
        }
        #expect(entries.map(\.representative) == [.stream("y"), .stream("x")])
        #expect(entries[1].memberIDs == [stream.id, directory.id])
        #expect(entries[1].sortDate == stream.addedAt)
    }

    /// N1-L3, Gegenprobe: `bundled` behält Identität und trägt die Marke.
    @Test func n1L3GebuendeltBehaeltIdentitaetUndMarke() {
        let entries = fold([row("a", at: 100)], keys: ["a": "t:1"])
        let mark: Set<HiddenGroupKey> = [HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "G")]
        let reading = TitleFavoriteListing.Reading.bundled(
            entries: entries, channels: [], series: [], generation: nil, hiddenMark: mark
        )
        #expect(reading.entries[0].identity == identity("t:1"))
        #expect(reading.hiddenMark == mark)
    }
}
