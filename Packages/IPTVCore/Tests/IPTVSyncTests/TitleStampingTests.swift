#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// B-908 P7-3a-1 (Plan §31.8, NS1 bis NS7, NS10, NS12, NS16, NS18): Tore, Beleg und Zuweisen des Nachstempelns für Filme und
/// Stream-Favoriten. Alle Namen und Kennungen sind erfunden. Läuft unter der seriellen Stempel-Gruppe (ein Test legt das
/// Schreib-Tor um).
extension WatchProgressTitleStamp {
    @Suite("Nachstempeln: Tore und Beleg (B-908 P7-3a-1)") struct Nachstempeln: NachstempelBed {
        // MARK: - Tore und Schalter (NS1, NS1b, NS1c)

        @Test func ns1SchreibTorZuHeisstKeinZugriff() async throws {
            let world = try filmWorld()
            let reads = DeckReadCounter()
            let report = try await stamp(world, write: false) { probe, _ in probe.fetched = { _ in reads.hit() } }
            #expect(report.ended == .gate)
            #expect(reads.value == 0, "kein Zugriff, auch nicht auf die Quelle")
            #expect(try key(world, progress: "11") == nil)
        }

        @Test func ns1bNachstempelTorZuHeisstKeinZugriff() async throws {
            let world = try filmWorld()
            let reads = DeckReadCounter()
            let report = try await stamp(world, stampGate: false) { probe, _ in probe.fetched = { _ in reads.hit() } }
            #expect(report.ended == .gate)
            #expect(reads.value == 0)
            #expect(try key(world, progress: "11") == nil)
        }

        @Test func ns1cSchalterAusHeisstKeinZugriff() async throws {
            let world = try filmWorld()
            let reads = DeckReadCounter()
            let report = try await stamp(world, switchOn: false) { probe, _ in probe.fetched = { _ in reads.hit() } }
            #expect(report.ended == .switchOff, "E42: ausgeschaltet heißt kein Nachstempeln")
            #expect(reads.value == 0)
            #expect(try key(world, progress: "11") == nil)
        }

        // MARK: - Film (NS2 bis NS7)

        @Test func ns2FilmMitEindeutigemAnkerBekommtDieKennung() async throws {
            let world = try filmWorld()
            let report = try await stamp(world)
            #expect(report.progressStamped == 1)
            #expect(report.ended == nil)
            #expect(try key(world, progress: "11") == world.key)
            let row = try #require(try world.progressRows().first)
            #expect(row.seasonNumber == nil && row.episodeNumber == nil && row.parentSeriesStreamID == nil)
        }

        @Test func ns3FehlenderAnkerStempeltNicht() async throws {
            let world = try TitleWorld()
            try world.progress("11")
            let report = try await stamp(world)
            #expect(report.progressStamped == 0)
            #expect(try key(world, progress: "11") == nil)
        }

        @Test func ns4ZweiKennungenAmAnkerStempelnNicht() async throws {
            let world = try filmWorld()
            try world.channel("11", key: "t:zweite")
            let report = try await stamp(world)
            #expect(try key(world, progress: "11") == nil, "nicht die erste Kennung nehmen")
            #expect(report.progressStamped == 0)
        }

        @Test func ns5KennungsStempelNichtAktuellVorherStempeltNicht() async throws {
            let world = try TitleWorld(stamped: false)
            try world.channel("11")
            try world.progress("11")
            let report = try await stamp(world)
            #expect(try key(world, progress: "11") == nil)
            #expect(report.progressStamped == 0)
        }

        @Test func ns5bKennungsStempelKipptInDerLesungStempeltNicht() async throws {
            let world = try filmWorld()
            let (container, source) = (world.container, world.source)
            let report = try await stamp(world) { probe, _ in
                probe.afterAnchor = {
                    let context = ModelContext(container)
                    for meta in (try? context.fetch(FetchDescriptor<CachedSourceMeta>())) ?? [] where meta.sourceID == source {
                        meta.setTitleKeyVersion(0, for: .vod)
                    }
                    try? context.save()
                }
            }
            #expect(try key(world, progress: "11") == nil, "ein Stempel, der in der Lesung abweicht, belegt nichts")
            #expect(report.progressStamped == 0)
        }

        @Test func ns6GenerationWechseltInDerKlammerWirftUndNichtsWirdGeschrieben() async throws {
            let world = try filmWorld()
            let marker = NachstempelFlippingMarker()
            await #expect(throws: ChannelCacheError.self) {
                try await stamp(world) { probe, _ in probe.generationReader = marker.reader }
            }
            #expect(try key(world, progress: "11") == nil)
        }

        @Test func ns7GesetzteKennungBleibtUndDieLeereDerIdentitaetWirdNichtErgaenzt() async throws {
            let world = try filmWorld()
            try world.progress("22", key: "t:fremd")
            try world.channel("22")
            let report = try await stamp(world)
            #expect(try key(world, progress: "22") == "t:fremd", "K1: nie überschreiben")
            #expect(report.progressStamped == 1)
        }

        // MARK: - Stream-Favorit (NS10)

        @Test func ns10StreamFavoritBekommtDieKennungUndGesetztesBleibt() async throws {
            let world = try TitleWorld()
            try world.channel("11")
            try world.channel("12")
            try world.favorite("11")
            try world.favorite("12", key: "t:fremd")
            let report = try await stamp(world)
            #expect(try key(world, favorite: "11") == world.key)
            #expect(try key(world, favorite: "12") == "t:fremd")
            #expect(report.favoritesStamped == 1)
        }

        @Test func ns10bXtreamSerieAlsStreamFavoritIstEinAnker_M3USerieOhneVerzeichnisNicht() async throws {
            let xtream = try TitleWorld(kind: .xtream)
            try xtream.channel("P1", kind: .series)
            try xtream.favorite("P1", kind: .series)
            let report = try await stamp(xtream)
            #expect(try key(xtream, favorite: "P1") == xtream.key)
            #expect(report.favoritesStamped == 1)

            let m3u = try TitleWorld()
            try m3u.channel("P1", kind: .series)
            try m3u.favorite("P1", kind: .series)
            let none = try await stamp(m3u)
            #expect(try key(m3u, favorite: "P1") == nil, "M3U-Serien hängen am Verzeichnis (3a-2)")
            #expect(none.scanned == 0)
        }

        // MARK: - Fremde Arten (NS12)

        @Test func ns12LiveZeilenWerdenNieGeplant() async throws {
            let world = try TitleWorld()
            try world.channel("L1", kind: .live)
            try world.progress("L1", kind: .live)
            try world.favorite("L1", kind: .live)
            let report = try await stamp(world)
            #expect(report.scanned == 0)
            #expect(try key(world, progress: "L1") == nil)
            #expect(try key(world, favorite: "L1") == nil)
        }

        // MARK: - NS16, NS18, Prädikat

        @Test func ns16UpdatedAtAddedAtUndSortIndexBleibenUnveraendert() async throws {
            let world = try filmWorld()
            try world.favorite("11", added: 5)
            let progress = try #require(try world.progressRows().first)
            let favorite = try #require(try world.favoriteRows().first)
            let before = (progress.updatedAt, favorite.addedAt, favorite.sortIndex)
            _ = try await stamp(world)
            let after = (
                try #require(try world.progressRows().first).updatedAt,
                try #require(try world.favoriteRows().first).addedAt, try #require(try world.favoriteRows().first).sortIndex
            )
            #expect(after == before)
            #expect(try key(world, favorite: "11") == world.key, "gestempelt wurde")
        }

        @Test func ns18ZweiterLaufIstIdempotentUndEineGeleerteKennungWirdErneutGestempelt() async throws {
            let world = try filmWorld()
            let first = try await stamp(world)
            let second = try await stamp(world)
            #expect(first.progressStamped == 1)
            #expect(second.progressStamped == 0)
            #expect(second.scanned == 0, "nichts Unvollständiges mehr")
            try setKey(world, progress: "11", nil)
            let third = try await stamp(world)
            #expect(third.progressStamped == 1, "ein alter Build hat die Kennung geleert: nur Leeres erneut")
        }

        @Test func dasPlanPraedikatBildetIsCompleteAbNilUndLeerGeltenAlsLeer() async throws {
            let values: [String?] = [nil, "", "t:x"]
            for (index, value) in values.enumerated() {
                let world = try TitleWorld()
                let id = "s\(index)"
                try world.channel(id)
                try world.progress(id)
                try setKey(world, progress: id, value)
                let row = try #require(try world.progressRows().first)
                let claim = try #require(TitleGroupingReleaseGate.$testOverride.withValue(true) {
                    ProgressTitleClaim(item: PlayableItem(streamID: id, title: "", kind: .vod, sourceID: world.source, titleKey: "t:x"))
                })
                let report = try await stamp(world)
                #expect(report.scanned == (TitleProof.isComplete(row, claim: claim) ? 0 : 1), "Kennung \(String(describing: value))")
            }
        }
    }
}
#endif
