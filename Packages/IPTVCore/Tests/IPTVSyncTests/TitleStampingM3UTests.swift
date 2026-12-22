#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// B-908 P7-3a-2 (Plan §31.8, NS8, NS9, NS11, NS26): Nachstempeln von M3U-Folgen und M3U-Serien-Favoriten. Der Beleg ist
/// ausschließlich `TitleProof` (Katalogzeilen und Serienverzeichnis); eine leere Verzeichniskennung belegt nichts. Alle Namen
/// und Kennungen sind erfunden. Läuft unter der seriellen Stempel-Gruppe.
extension WatchProgressTitleStamp {
    @Suite("Nachstempeln: M3U (B-908 P7-3a-2)") struct NachstempelnM3U: NachstempelBed {
        /// M3U-Welt mit Folge „e1“ (Serie „serie“, Gruppe „Frei“, Staffel 2, Folge 3), Verzeichniszeile und einer Altzeile.
        func folgeWorld() throws -> TitleWorld {
            let world = try TitleWorld()
            try world.channel("e1", kind: .series, group: "Frei", key: "", seriesKey: "serie", season: 2, episode: 3)
            try world.directory(seriesKey: "serie", group: "Frei")
            try world.progress("e1", kind: .series)
            return world
        }

        func fields(_ world: TitleWorld, _ id: String) throws -> [Fields] {
            try world.progressRows().filter { $0.streamID == id }
                .map { Fields(key: $0.titleKey, season: $0.seasonNumber, episode: $0.episodeNumber, parent: $0.parentSeriesStreamID) }
        }

        // MARK: - NS9: eindeutige Serie und Gruppe

        @Test func ns9EindeutigeFolgeBekommtKennungStaffelUndFolge() async throws {
            let world = try folgeWorld()
            let report = try await stamp(world)
            #expect(report.progressStamped == 1)
            #expect(report.ended == nil)
            #expect(try fields(world, "e1") == [Fields(key: world.key, season: 2, episode: 3, parent: nil)])
        }

        @Test func ns9ZweiGruppenStempelnNichtUndMeldenDieZeile() async throws {
            let world = try folgeWorld()
            try world.channel("e1", kind: .series, group: "Anders", key: "", seriesKey: "serie", season: 2, episode: 3)
            try world.directory(seriesKey: "serie", group: "Anders")
            let report = try await stamp(world)
            #expect(try fields(world, "e1") == [Fields(key: nil, season: nil, episode: nil, parent: nil)])
            #expect(report.progressStamped == 0)
        }

        @Test func ns9ZweiSerienUnterEinerNummerStempelnNicht() async throws {
            let world = try folgeWorld()
            try world.channel("e1", kind: .series, group: "Frei", key: "", seriesKey: "andere", season: 2, episode: 3)
            try world.directory(seriesKey: "andere", group: "Frei")
            _ = try await stamp(world)
            #expect(try fields(world, "e1") == [Fields(key: nil, season: nil, episode: nil, parent: nil)])
        }

        @Test func ns9LeereVerzeichniskennungIstKeinBeleg() async throws {
            let world = try TitleWorld()
            try world.channel("e1", kind: .series, group: "Frei", key: "", seriesKey: "serie", season: 2, episode: 3)
            try world.directory(seriesKey: "serie", group: "Frei", key: "")
            try world.progress("e1", kind: .series)
            _ = try await stamp(world)
            #expect(try fields(world, "e1") == [Fields(key: nil, season: nil, episode: nil, parent: nil)])
        }

        @Test func ns9VerzeichnisZeilenMitVerschiedenenKennungenBelegenNichts() async throws {
            let world = try folgeWorld()
            try world.directory(seriesKey: "serie", group: "Frei", key: "t:zweite")
            _ = try await stamp(world)
            #expect(try fields(world, "e1") == [Fields(key: nil, season: nil, episode: nil, parent: nil)])
        }

        @Test func ns9VerzeichnisStempelNichtAktuellStempeltNichtUndMerktNicht() async throws {
            let world = try TitleWorld(stamped: false)
            try world.channel("e1", kind: .series, group: "Frei", key: "", seriesKey: "serie", season: 2, episode: 3)
            try world.directory(seriesKey: "serie", group: "Frei")
            try world.progress("e1", kind: .series)
            _ = try await stamp(world)
            #expect(try fields(world, "e1") == [Fields(key: nil, season: nil, episode: nil, parent: nil)])
        }

        @Test func ns9KatalogzeilenMitVerschiedenenNummernBelegenNichts() async throws {
            let world = try folgeWorld()
            try world.channel("e1", kind: .series, group: "Frei", key: "", seriesKey: "serie", season: 2, episode: 4)
            _ = try await stamp(world)
            #expect(try fields(world, "e1") == [Fields(key: nil, season: nil, episode: nil, parent: nil)])
        }

        // MARK: - NS8: Paar nur aus einem Beleg, ganze Identität

        @Test func ns8HalbesPaarAnEinerZeileDerIdentitaetErgaenztNichts() async throws {
            let world = try folgeWorld()
            try world.progress("e1", kind: .series, season: 2)
            let report = try await stamp(world)
            #expect(report.progressStamped == 0)
            let rows = try fields(world, "e1")
            #expect(rows.allSatisfy { $0.key == nil && $0.episode == nil }, "kein gemischtes Paar 2/3 aus zwei Belegen")
            #expect(rows.contains(Fields(key: nil, season: 2, episode: nil, parent: nil)))
        }

        @Test func ns8AnderesPaarAnEinerZeileDerIdentitaetErgaenztNichts() async throws {
            let world = try folgeWorld()
            try world.progress("e1", kind: .series, season: 1, episode: 1)
            let report = try await stamp(world)
            #expect(report.progressStamped == 0)
            #expect(try fields(world, "e1").allSatisfy { $0.key == nil })
        }

        @Test func ns8DuplikatMitGleichemPaarWirdMitErgaenzt() async throws {
            let world = try folgeWorld()
            try world.progress("e1", kind: .series, season: 2, episode: 3)
            let report = try await stamp(world)
            #expect(report.progressStamped == 2)
            #expect(try fields(world, "e1").allSatisfy { $0 == Fields(key: world.key, season: 2, episode: 3, parent: nil) })
        }

        @Test func ns8ElternserieAnEinerM3UFolgeIstEinWiderspruch() async throws {
            let world = try folgeWorld()
            try world.progress("e1", kind: .series, parent: "P1")
            let report = try await stamp(world)
            #expect(report.progressStamped == 0, "M3U-Folgen haben keine Elternserie")
        }

        // MARK: - NS26: Nummern der Zeile gegen den Katalog

        @Test func ns26ZeileMitAbweichendenNummernStempeltNicht() async throws {
            let world = try TitleWorld()
            try world.channel("e1", kind: .series, group: "Frei", key: "", seriesKey: "serie", season: 2, episode: 3)
            try world.directory(seriesKey: "serie", group: "Frei")
            try world.progress("e1", kind: .series, season: 1, episode: 1)
            let report = try await stamp(world)
            #expect(report.progressStamped == 0)
            #expect(try fields(world, "e1") == [Fields(key: nil, season: 1, episode: 1, parent: nil)], "Nummern der Zeile zählen")
        }

        @Test func ns26ZeileMitPassendenNummernBekommtNurDieKennung() async throws {
            let world = try TitleWorld()
            try world.channel("e1", kind: .series, group: "Frei", key: "", seriesKey: "serie", season: 2, episode: 3)
            try world.directory(seriesKey: "serie", group: "Frei")
            try world.progress("e1", kind: .series, season: 2, episode: 3)
            _ = try await stamp(world)
            #expect(try fields(world, "e1") == [Fields(key: world.key, season: 2, episode: 3, parent: nil)])
        }

        @Test func ns26GesetzteKennungMitLeeremPaarBekommtDasPaarAusDemKatalog() async throws {
            let world = try folgeWorld()
            try setKey(world, progress: "e1", "t:603")
            let report = try await stamp(world)
            #expect(report.progressStamped == 1)
            #expect(try fields(world, "e1") == [Fields(key: "t:603", season: 2, episode: 3, parent: nil)])
        }

        @Test func ns26GesetzteFremdeKennungBleibtUndErgaenztNichts() async throws {
            let world = try folgeWorld()
            try setKey(world, progress: "e1", "t:fremd")
            _ = try await stamp(world)
            #expect(try fields(world, "e1") == [Fields(key: "t:fremd", season: nil, episode: nil, parent: nil)])
        }

        // MARK: - NS11: M3U-Serien-Favorit über das Verzeichnis

        func serieWorld(directoryGroup: String? = "Frei") throws -> TitleWorld {
            let world = try TitleWorld()
            try world.directory(seriesKey: "serie", group: directoryGroup)
            return world
        }

        func keys(_ world: TitleWorld) throws -> [String?] { try world.favoriteRows().map(\.titleKey) }

        @Test func ns11SerienFavoritBekommtDieKennungDesVerzeichnisses() async throws {
            let world = try serieWorld()
            try world.favorite("", kind: .series, seriesKey: "serie", group: "Frei")
            let report = try await stamp(world)
            #expect(report.favoritesStamped == 1)
            #expect(try keys(world) == [world.key], "über byIdentity, nicht über eine Stream-Kennung (leer)")
        }

        @Test func ns11LeereGruppeUndKeineGruppeSindDerselbeEimer() async throws {
            let world = try serieWorld(directoryGroup: nil)
            try world.favorite("", kind: .series, seriesKey: "serie", group: "")
            _ = try await stamp(world)
            #expect(try keys(world) == [world.key])
        }

        @Test func ns11AndereGruppeBelegtNichtUndMeldetDieZeile() async throws {
            let world = try serieWorld()
            try world.favorite("", kind: .series, seriesKey: "serie", group: "Anders")
            _ = try await stamp(world)
            #expect(try keys(world) == [nil])
        }

        @Test func ns11LeereVerzeichniskennungIstKeinBeleg() async throws {
            let world = try TitleWorld()
            try world.directory(seriesKey: "serie", group: "Frei", key: "")
            try world.favorite("", kind: .series, seriesKey: "serie", group: "Frei")
            _ = try await stamp(world)
            #expect(try keys(world) == [nil])
        }

        @Test func ns11VerzeichnisZeilenMitVerschiedenenKennungenBelegenNichts() async throws {
            let world = try serieWorld()
            try world.directory(seriesKey: "serie", group: "Frei", key: "t:zweite")
            try world.favorite("", kind: .series, seriesKey: "serie", group: "Frei")
            _ = try await stamp(world)
            #expect(try keys(world) == [nil])
        }

        @Test func ns11DuplikatMitFremderKennungStempeltFuerDieIdentitaetNichts() async throws {
            let world = try serieWorld()
            try world.favorite("", kind: .series, seriesKey: "serie", group: "Frei")
            try world.favorite("", kind: .series, key: "t:fremd", seriesKey: "serie", group: "Frei")
            let report = try await stamp(world)
            #expect(report.favoritesStamped == 0)
            #expect(try keys(world).contains(world.key) == false)
        }

        @Test func ns11VerzeichnisStempelNichtAktuellStempeltNichtUndMerktNicht() async throws {
            let world = try TitleWorld(stamped: false)
            try world.directory(seriesKey: "serie", group: "Frei")
            try world.favorite("", kind: .series, seriesKey: "serie", group: "Frei")
            _ = try await stamp(world)
            #expect(try keys(world) == [nil])
        }

        // MARK: - Grenzen der Klassen

        @Test func m3uKlassenLaufenNurAufM3UQuellen() async throws {
            let world = try TitleWorld(kind: .xtream)
            try world.channel("e1", kind: .series, group: "Frei", key: "", seriesKey: "serie", season: 2, episode: 3)
            try world.directory(seriesKey: "serie", group: "Frei")
            try world.progress("e1", kind: .series)
            try world.favorite("", kind: .series, seriesKey: "serie", group: "Frei")
            let report = try await stamp(world)
            #expect(report.scanned == 1, "nur die Xtream-Klasse plant die Folge (ohne Liste kein Beleg); M3U-Klassen und Serien-Favorit nicht")
            #expect(try fields(world, "e1") == [Fields(key: nil, season: nil, episode: nil, parent: nil)])
            #expect(try keys(world) == [nil])
        }

        @Test func zeilenFremderQuellenUndOhneQuelleBleibenUnberuehrt() async throws {
            let world = try folgeWorld()
            try edit(world) { context in
                let foreign = WatchProgress(streamID: "e1", sourceID: UUID(), kind: .series, positionSeconds: 1, durationSeconds: 60)
                let orphan = WatchProgress(streamID: "e1", sourceID: nil, kind: .series, positionSeconds: 1, durationSeconds: 60)
                context.insert(foreign)
                context.insert(orphan)
            }
            let report = try await stamp(world)
            #expect(report.progressStamped == 1)
            let others = try world.progressRows().filter { $0.sourceID != world.source }
            #expect(others.count == 2 && others.allSatisfy { $0.titleKey == nil })
        }
    }
}
#endif
