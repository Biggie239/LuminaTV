import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P7-3a-0: `TitleProof` lehnt jede Eingabe selbst ab, die der alte Abspiel-Stempel
/// im Ergebnis ebenfalls ablehnte — vor allem die **leere** M3U-Verzeichniskennung. Alles andere verhält sich wörtlich wie der
/// alte Stempel plus Vergleich und wie `EpisodeListEvidence` (Paritätstests unten): Folgen-Kennungen 0 und negativ, Leerraum-
/// Werte und leere Stream-/Elternkennungen sind kein Sonderfall des Bausteins. Die Tests rufen den Baustein direkt auf.
/// Hängt unter `WatchProgressTitleStamp` (serialisiert), weil die Stempel-Vergleiche den gerätelokalen Schalter lesen.
extension WatchProgressTitleStamp {
    @Suite struct TitleProofInputTests: StampTestBed {
        private func m3uProof(
            _ world: TitleWorld, streamID: String = "e1", expected: EpisodeNumbering? = nil
        ) throws -> (titleKey: String, numbering: EpisodeNumbering)? {
            try TitleProof.m3uEpisode(
                sourceID: world.source, streamID: streamID, expected: expected, in: ModelContext(world.container)
            )
        }

        // MARK: - M3U-Verzeichniskennung (der Befund)

        @Test func eineGueltigeVerzeichniskennungBelegtMitNummernAusDemKatalog() throws {
            let found = try #require(try m3uProof(try m3uWorld()))
            #expect(found.titleKey == "t:603")
            #expect(found.numbering == EpisodeNumbering(season: 2, episode: 3))
        }

        @Test func eineLeereKennungDerVerzeichniszeileIstKeinBeleg() throws {
            let key = ""
            #expect(try m3uProof(try m3uWorld(directoryKey: key)) == nil)
            #expect(try m3uProof(try m3uWorld(directoryKey: key), expected: EpisodeNumbering(season: 2, episode: 3)) == nil)
        }

        @Test func eineLeereKennungNebenEinerGueltigenIstKeinBeleg() throws {
            let world = try m3uWorld(directoryKey: "t:603")
            try world.directory(seriesKey: "serie", group: "Frei", key: "")
            #expect(try m3uProof(world) == nil)
        }

        @Test func zweiVerschiedeneGueltigeKennungenDerVerzeichniszeilenSindKeinBeleg() throws {
            let world = try m3uWorld(directoryKey: "t:603")
            try world.directory(seriesKey: "serie", group: "Frei", key: "t:604")
            #expect(try m3uProof(world) == nil)
        }

        @Test func ohneVerzeichniszeileGibtEsKeinenBeleg() throws {
            let world = try TitleWorld()
            try world.channel("e1", kind: .series, key: "", seriesKey: "serie", season: 2, episode: 3)
            #expect(try m3uProof(world) == nil)
        }

        // MARK: - Nummern

        @Test(arguments: [(0, 3), (2, 0), (-1, 3), (2, -4)])
        func nummernUnterEinsAusDemKatalogSindKeinBeleg(_ pair: (Int, Int)) throws {
            #expect(try m3uProof(try m3uWorld(season: pair.0, number: pair.1)) == nil, "ohne Erwartung")
        }

        @Test func fehlendeNummernAusDemKatalogSindKeinBeleg() throws {
            let world = try TitleWorld()
            try world.channel("e1", kind: .series, key: "", seriesKey: "serie", season: nil, episode: nil)
            try world.directory(seriesKey: "serie", group: "Frei")
            #expect(try m3uProof(world) == nil)
            #expect(try m3uProof(world, expected: EpisodeNumbering(season: 2, episode: 3)) == nil)
        }

        @Test func nummernAbweichendVonDerErwartungSindKeinBeleg() throws {
            #expect(try m3uProof(try m3uWorld(), expected: EpisodeNumbering(season: 2, episode: 4)) == nil)
        }

        // MARK: - Quelle

        @Test func eineUnbekannteQuelleIstKeinBeleg() throws {
            let world = try TitleWorld()
            try world.channel("11")
            let context = ModelContext(world.container)
            #expect(try TitleProof.anchorKey(sourceID: UUID(), kind: .vod, anchorStreamID: "11", in: context) == nil)
            #expect(try TitleProof.m3uEpisode(sourceID: UUID(), streamID: "e1", expected: nil, in: context) == nil)
        }

        // MARK: - Folgenliste

        @Test(arguments: [(0, 3), (2, 0), (-1, 3)])
        func nummernUnterEinsInDerListeBestaetigenNicht(_ pair: (Int, Int)) throws {
            let world = try xtreamWorld()
            try storeList(world, json: WatchProgressTitleStamp.list(#"{"id":501,"episodeNum":\#(pair.1),"season":\#(pair.0)}"#))
            let context = ModelContext(world.container)
            #expect(try TitleProof.episodeListVerdict(streamID: "501", parent: "P1", sourceID: world.source, in: context) == .contradicts)
        }

        @Test func eineFolgeOhneNummerInDerListeBestaetigtNicht() throws {
            let world = try xtreamWorld()
            try storeList(world, json: WatchProgressTitleStamp.list(#"{"id":501}"#))
            let context = ModelContext(world.container)
            #expect(try TitleProof.episodeListVerdict(streamID: "501", parent: "P1", sourceID: world.source, in: context) == .contradicts)
        }

        // MARK: - Parität: kein Sonderfall des Bausteins

        private let paritaetListe = WatchProgressTitleStamp.list(
            #"{"id":0,"episodeNum":3,"season":2},{"id":-5,"episodeNum":3,"season":2},{"id":501,"episodeNum":3,"season":2}"#
        )

        /// Das Urteil der Leserregel für dieselbe gespeicherte Liste (`EpisodeListEvidence`, Politik des Schreibers).
        private func evidence(_ json: String, streamID: String) -> EpisodeListEvidence.Verdict {
            let stored = EpisodeListEvidence.stored(EpisodeListEvidence.newest([EpisodeListEvidence.Row(
                fetchedAt: Date(), payloadVersion: CachedSeriesEpisodeList.currentPayloadVersion, payload: Data(json.utf8)
            )]))
            return EpisodeListEvidence.verdict(stored, episodeStreamID: streamID, episode: TitleEpisode(season: 2, number: 3))
        }

        @Test(arguments: ["0", "-5", "501"])
        func einFolgenKennungDerListeGiltWieInDerLeserregelAuchBeiNullUndNegativ(_ streamID: String) async throws {
            let world = try xtreamWorld()
            try storeList(world, json: paritaetListe)
            let context = ModelContext(world.container)
            let verdict = try TitleProof.episodeListVerdict(streamID: streamID, parent: "P1", sourceID: world.source, in: context)
            #expect(verdict == .confirms(EpisodeNumbering(season: 2, episode: 3)!))
            #expect(evidence(paritaetListe, streamID: streamID) == .confirms, "Leserregel")
            // Der Abspiel-Stempel (alte Regel plus Vergleich) stempelt genau so.
            try await play(world, streamID, .series, claim: claim(episode: streamID, parent: "P1", in: world))
            #expect(try fields(world, streamID) == Fields(key: world.key, season: 2, episode: 3, parent: "P1"))
        }

        @Test func eineLeerraumElternserieGiltWieVorherBeiBausteinLeserregelUndStempel() async throws {
            let world = try xtreamWorld()
            try world.channel(" ", kind: .series)
            let context = ModelContext(world.container)
            let json = WatchProgressTitleStamp.list(#"{"id":501,"episodeNum":3,"season":2}"#)
            context.insert(CachedSeriesEpisodeList(
                sourceID: world.source, seriesID: " ", payload: Data(json.utf8),
                payloadVersion: CachedSeriesEpisodeList.currentPayloadVersion, fetchedAt: Date()
            ))
            try context.save()
            #expect(try TitleProof.episodeListVerdict(streamID: "501", parent: " ", sourceID: world.source, in: context)
                == .confirms(EpisodeNumbering(season: 2, episode: 3)!))
            #expect(evidence(json, streamID: "501") == .confirms, "Leserregel")
            #expect(try TitleProof.anchorKey(sourceID: world.source, kind: .series, anchorStreamID: " ", in: context) == world.key)
            try await play(world, "501", .series, claim: claim(episode: "501", parent: " ", in: world))
            #expect(try fields(world, "501") == Fields(key: world.key, season: 2, episode: 3, parent: " "))
        }

        @Test func eineLeerraumKennungAmAnkerGiltWieImKatalogUndImStempel() async throws {
            let world = try TitleWorld()
            try world.channel("11", key: " ")
            let context = ModelContext(world.container)
            let catalog = try TitleAnchorCatalog.resolve(
                streamIDs: ["11"], scope: ChannelFetch.Scope(
                    sourceID: world.source, kind: .vod, activeGeneration: try ChannelFetch.activeGeneration(
                        sourceID: world.source, kind: .vod, in: context
                    )
                ), filter: .open(sourceID: world.source, kind: .vod), in: context
            )
            #expect(catalog["11"]?.titleKey == " ")
            #expect(try TitleProof.anchorKey(sourceID: world.source, kind: .vod, anchorStreamID: "11", in: context) == " ")
            try await play(world, "11", .vod, claim: claim(in: world, key: " "))
            #expect(try fields(world, "11").key == " ")
        }

        @Test func eineLeereStreamKennungAmAnkerGiltWieImKatalog() throws {
            let world = try TitleWorld()
            try world.channel("")
            let context = ModelContext(world.container)
            #expect(try TitleProof.anchorKey(sourceID: world.source, kind: .vod, anchorStreamID: "", in: context) == world.key)
        }

        @Test func einLeerraumSerienSchluesselUndEineLeereStreamKennungDerM3UFolgeGeltenWieVorher() async throws {
            let world = try TitleWorld()
            try world.channel("e1", kind: .series, key: "", seriesKey: " ", season: 2, episode: 3)
            try world.channel("", kind: .series, key: "", seriesKey: " ", season: 2, episode: 3)
            try world.directory(seriesKey: " ", group: "Frei")
            #expect(try m3uProof(world)?.titleKey == world.key)
            #expect(try m3uProof(world, streamID: "")?.titleKey == world.key)
            try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world))
            #expect(try fields(world, "e1").key == world.key)
        }
    }
}
