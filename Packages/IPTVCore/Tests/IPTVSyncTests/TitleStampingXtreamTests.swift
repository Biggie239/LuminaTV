#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// B-908 P7-3b-1 (Plan §31.8, NX1 bis NX9): Nachstempeln von Xtream-Folgen. Der Beleg ist ausschließlich die jüngste
/// gespeicherte Folgenliste der Elternserie (V2 b: ohne Liste nichts) über `TitleProof`; der Index (Folgen-Kennung → Serie)
/// entsteht außerhalb des Tors. Alle Namen und Kennungen sind erfunden. Läuft unter der seriellen Stempel-Gruppe, weil NX8/NX10
/// den prozessweiten Zähler der Listen-Epoche anfassen.
extension WatchProgressTitleStamp {
    @Suite("Nachstempeln: Xtream-Folgen (B-908 P7-3b-1)") struct NachstempelnXtream: NachstempelBed {
        /// Xtream-Welt: Serien „P1“ und „P2“ im Katalog (Kennung der Bühne), eine Liste für „P1“ mit Folge 501 (Staffel 2, Folge 3)
        /// und eine Altzeile ohne Kennung.
        func folgeWorld() throws -> TitleWorld {
            let world = try TitleWorld(kind: .xtream)
            try world.channel("P1", kind: .series)
            try world.channel("P2", kind: .series)
            try storeList(world, parent: "P1", episodes: [(501, 3)])
            try world.progress("501", kind: .series)
            return world
        }

        /// Eine gespeicherte Folgenliste: Staffel 2 mit den Folgen `(Kennung, Nummer)`.
        func storeList(
            _ world: TitleWorld, parent: String, episodes: [(Int, Int)], at fetchedAt: Date = Date(timeIntervalSince1970: 1_000),
            version: Int = CachedSeriesEpisodeList.currentPayloadVersion, raw: String? = nil
        ) throws {
            let items = episodes.map { #"{"id":\#($0.0),"episodeNum":\#($0.1)}"# }.joined(separator: ",")
            try edit(world) { context in
                context.insert(CachedSeriesEpisodeList(
                    sourceID: world.source, seriesID: parent, payload: Data((raw ?? WatchProgressTitleStamp.list(items)).utf8),
                    payloadVersion: version, fetchedAt: fetchedAt
                ))
            }
        }

        /// Eine neue, jüngere Liste derselben Serie, wie ein Speichern sie anlegt (dazu optional der Zähler der Epoche).
        func replaceList(_ world: TitleWorld, parent: String, episodes: [(Int, Int)], bump: Bool) throws {
            try storeList(world, parent: parent, episodes: episodes, at: Date(timeIntervalSince1970: 5_000))
            CatalogRevision.shared.touch(sourceID: world.source)
            if bump { SeriesEpisodeListEpoch.bump() }
        }

        func fields(_ world: TitleWorld, _ id: String) throws -> [Fields] {
            try world.progressRows().filter { $0.streamID == id }
                .map { Fields(key: $0.titleKey, season: $0.seasonNumber, episode: $0.episodeNumber, parent: $0.parentSeriesStreamID) }
        }

        func full(_ world: TitleWorld, season: Int = 2, episode: Int = 3, parent: String = "P1") -> Fields {
            Fields(key: world.key, season: season, episode: episode, parent: parent)
        }

        // MARK: - NX1, NX2

        @Test func nx1BestaetigendeListeStempeltAlleVierFelder() async throws {
            let world = try folgeWorld()
            let report = try await stamp(world)
            #expect(report.progressStamped == 1)
            #expect(report.ended == nil)
            #expect(try fields(world, "501") == [full(world)])
        }

        @Test func nx1TeilweiseGestempelteZeileBekommtNurDasFehlende() async throws {
            let world = try folgeWorld()
            try setKey(world, progress: "501", world.key)
            _ = try await stamp(world)
            #expect(try fields(world, "501") == [full(world)])
        }

        @Test func nx2OhneListeStempeltNichts() async throws {
            let world = try TitleWorld(kind: .xtream)
            try world.channel("P1", kind: .series)
            try world.progress("501", kind: .series)
            let report = try await stamp(world)
            #expect(report.progressStamped == 0)
            #expect(report.ended == nil, "keine Liste ist kein Fehler")
            #expect(try fields(world, "501") == [.none])
        }

        @Test func nx2ListeOhneDieFolgeStempeltNichts() async throws {
            let world = try folgeWorld()
            try world.progress("999", kind: .series)
            _ = try await stamp(world)
            #expect(try fields(world, "999") == [.none])
            #expect(try fields(world, "501") == [full(world)], "die Folge der Liste wird trotzdem gestempelt")
        }

        // MARK: - NX3 bis NX6

        @Test func nx3JuengsteListeNenntAndereNummernAeltereBestaetigtStempeltNichts() async throws {
            let world = try folgeWorld()
            try storeList(world, parent: "P1", episodes: [(501, 4)], at: Date(timeIntervalSince1970: 2_000))
            try setNumbers(world, progress: "501", season: 2, episode: 3)
            let report = try await stamp(world)
            #expect(report.progressStamped == 0)
            #expect(try fields(world, "501").allSatisfy { $0.key == nil && $0.parent == nil }, "die ältere Liste zählt nie")
        }

        @Test func nx3JuengsteListeGiltAuchFuerEineZeileOhneNummern() async throws {
            let world = try folgeWorld()
            try storeList(world, parent: "P1", episodes: [(501, 4)], at: Date(timeIntervalSince1970: 2_000))
            _ = try await stamp(world)
            #expect(try fields(world, "501") == [full(world, episode: 4)])
        }

        @Test func nx4BeschaedigteJuengsteListeStempeltNichtAuchMitGuterAelterer() async throws {
            let world = try folgeWorld()
            try storeList(world, parent: "P1", episodes: [], at: Date(timeIntervalSince1970: 2_000), raw: "kein json")
            let report = try await stamp(world)
            #expect(report.progressStamped == 0)
            #expect(try fields(world, "501") == [.none], "keine Liste übersprungen, keine ältere genutzt")
        }

        @Test func nx4AlteNutzlastfassungStempeltNicht() async throws {
            let world = try TitleWorld(kind: .xtream)
            try world.channel("P1", kind: .series)
            try storeList(world, parent: "P1", episodes: [(501, 3)], version: CachedSeriesEpisodeList.currentPayloadVersion + 1)
            try world.progress("501", kind: .series)
            _ = try await stamp(world)
            #expect(try fields(world, "501") == [.none])
        }

        @Test func nx5GespeicherteAndereElternserieWiderspricht() async throws {
            let world = try folgeWorld()
            try world.progress("501", kind: .series, parent: "P9")
            let report = try await stamp(world)
            #expect(report.progressStamped == 0)
            #expect(try fields(world, "501").allSatisfy { $0.key == nil }, "ganze Identität: auch das Duplikat bleibt leer")
        }

        @Test func nx5GespeicherteGleicheElternserieWirdMitErgaenzt() async throws {
            let world = try folgeWorld()
            try world.progress("501", kind: .series, parent: "P1")
            _ = try await stamp(world)
            #expect(try fields(world, "501").allSatisfy { $0 == full(world) })
        }

        @Test func nx6FolgenKennungInZweiSerienStempeltNichts() async throws {
            let world = try folgeWorld()
            try storeList(world, parent: "P2", episodes: [(501, 3)])
            let report = try await stamp(world)
            #expect(report.progressStamped == 0)
            #expect(try fields(world, "501") == [.none])
        }

        // MARK: - NX7: Index einmal je Lauf, Dekodierungen je Stapel

        @Test func nx7IndexEinmalAusserhalbDesTorsUndDekodierungenJeStapelHoechstensEineJeSerie() async throws {
            let world = try TitleWorld(kind: .xtream)
            try world.channel("P1", kind: .series)
            try world.channel("P2", kind: .series)
            try storeList(world, parent: "P1", episodes: [(501, 1), (502, 2), (503, 3), (504, 4)])
            try storeList(world, parent: "P2", episodes: [(601, 1), (602, 2)])
            for (id, age) in [("501", 5.0), ("502", 4), ("601", 3), ("602", 2), ("503", 1), ("504", 0)] {
                try world.progress(id, kind: .series, updated: age)
            }
            let events = NachstempelLog<TitleStamping.Seam>()
            var limits = TitleStamping.Limits()
            limits.batchSize = 2
            let report = try await stamp(world) { probe, _ in
                probe.limits = limits
                probe.fetched = { events.add($0) }
                probe.batchStarted = { events.add(.batchStarted) }
            }
            #expect(report.progressStamped == 6)
            let seen = events.values
            #expect(seen.filter { $0 == .index }.count == 1, "der Index entsteht einmal je Lauf")
            let firstBatch = try #require(seen.firstIndex(of: .batchStarted))
            #expect(seen.firstIndex(of: .index).map { $0 < firstBatch } == true, "der Index steht vor dem ersten Stapel, außerhalb des Tors")
            let batches = seen.split(separator: .batchStarted, omittingEmptySubsequences: false).dropFirst()
            #expect(batches.count == 3)
            for batch in batches { #expect(batch.filter { $0 == .list }.count == 1, "eine Liste je Serie im Stapel") }
        }

        // MARK: - NX8: Listen-Epoche zwischen Index und Stapel

        @Test func nx8ListeGespeichertNachDemIndexDerIndexWirdNeuGebautUndDerStapelLiestDieNeueListe() async throws {
            let world = try folgeWorld()
            let log = NachstempelLog<String>()
            let first = OnceFlag()
            let report = try await stamp(world) { probe, _ in
                probe.afterIndex = {
                    log.add("index")
                    if first.take() { try? self.replaceList(world, parent: "P1", episodes: [(501, 4)], bump: true) }
                }
                probe.batchStarted = { log.add("batch") }
                probe.afterSave = { _ in log.add("save") }
            }
            #expect(log.values == ["index", "index", "batch", "save"], "der erste Stapel bleibt unberührt, der Index wird neu gebaut")
            #expect(report.progressStamped == 1)
            #expect(try fields(world, "501") == [full(world, episode: 4)])
        }

        @Test func nx8KollisionNachDemIndexStempeltNichts() async throws {
            let world = try folgeWorld()
            let first = OnceFlag()
            let report = try await stamp(world) { probe, _ in
                probe.afterIndex = {
                    if first.take() { try? self.replaceList(world, parent: "P2", episodes: [(501, 3)], bump: true) }
                }
            }
            #expect(report.progressStamped == 0, "die neue Liste macht aus der Folge eine Kollision")
            #expect(try fields(world, "501") == [.none])
        }

        @Test func nx8AendertSichDieWeltWeiterEndetDerLaufNachZweiNeubauten() async throws {
            let world = try folgeWorld()
            let builds = NachstempelLog<Int>()
            let report = try await stamp(world) { probe, _ in
                probe.afterIndex = {
                    builds.add(1)
                    try? self.replaceList(world, parent: "P1", episodes: [(501, 3)], bump: true)
                }
            }
            #expect(builds.values.count == 3, "ein Bau und höchstens zwei Neubauten")
            #expect(report.ended == .lists)
            #expect(report.progressStamped == 0)
            #expect(try fields(world, "501") == [.none])
        }

        // MARK: - NX9: Deckel

        @Test func nx9ListenDeckelDekodiertNurDieJuengstenUndMeldetEsOhneRestZuStempeln() async throws {
            #expect(TitleStamping.Limits().listDecodeCap == 300)
            let world = try TitleWorld(kind: .xtream)
            try edit(world) { context in
                for number in 1...301 {
                    let item = #"{"id":\#(500 + number),"episodeNum":1}"#
                    context.insert(CachedSeriesEpisodeList(
                        sourceID: world.source, seriesID: "P\(number)",
                        payload: Data(WatchProgressTitleStamp.list(item).utf8),
                        fetchedAt: Date(timeIntervalSince1970: Double(number))
                    ))
                }
            }
            for number in [1, 2, 301] {
                try world.channel("P\(number)", kind: .series)
                try world.progress("\(500 + number)", kind: .series)
            }
            let capped = try await stamp(world)
            #expect(capped.cappedEarly)
            #expect(capped.progressStamped == 2, "nur die beiden Kandidaten unter den 300 jüngsten Listen")
            #expect(try fields(world, "501") == [.none], "die älteste Liste wurde nicht dekodiert")
            let again = try await stamp(world) { probe, _ in probe.limits = TitleStamping.Limits(listDecodeCap: 301) }
            #expect(again.progressStamped == 1, "nichts wurde als „ohne Beleg“ festgehalten: ein späterer Lauf holt den Rest")
            #expect(try fields(world, "501") == [full(world, season: 2, episode: 1, parent: "P1")])
        }

        // MARK: - NX10: Prüfung an der Schreibstelle

        @Test func nx10ListeGespeichertZwischenBelegUndSpeichernOhneZaehlerStempeltDieNeueListe() async throws {
            let world = try folgeWorld()
            let first = OnceFlag()
            let report = try await stamp(world) { probe, _ in
                // Das Speichern ist geschrieben, der Zähler zählt noch nicht (er zählt erst danach): die Revision gilt schon.
                probe.afterList = {
                    if first.take() { try? self.replaceList(world, parent: "P1", episodes: [(501, 4)], bump: false) }
                }
            }
            #expect(report.ended == .catalog)
            #expect(try fields(world, "501") == [.none])
            _ = try await stamp(world)
            #expect(try fields(world, "501") == [full(world, episode: 4)])
        }

        // MARK: - NX11: Unicode-Formen der Stream-Kennung

        @Test func nx11DuplikatInAndererUnicodeFormGehoertZurSelbenIdentitaet() async throws {
            let composed = "caf\u{E9}", decomposed = "cafe\u{301}"
            #expect(composed == decomposed && !composed.utf8.elementsEqual(decomposed.utf8))
            let world = try TitleWorld(kind: .xtream)
            try world.channel(composed, kind: .vod)
            try world.progress(composed, kind: .vod, updated: 1)
            try world.progress(decomposed, kind: .vod, updated: 0)
            let report = try await stamp(world)
            #expect(report.progressStamped == 2, "beide Zeilen der Identität, auch die in der anderen Form")
            #expect(try world.progressRows().allSatisfy { $0.titleKey == world.key })
        }

        /// Setzt Staffel und Folge einer Zeile (die Setter sind modulintern).
        func setNumbers(_ world: TitleWorld, progress id: String, season: Int, episode: Int) throws {
            try edit(world) { context in
                for row in try context.fetch(FetchDescriptor<WatchProgress>()) where row.streamID == id {
                    TitleGroupingReleaseGate.$testOverride.withValue(true) {
                        _ = SyncedTitleFields.fill(row, seasonNumber: season, episodeNumber: episode)
                    }
                }
            }
        }
    }
}

/// Wahr genau beim ersten Aufruf (ein Haken, der nur einmal eingreifen soll).
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func take() -> Bool { lock.withLock { defer { used = true }; return !used } }
}
#endif
