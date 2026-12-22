import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P7-3a-0 (Plan §31.8 TP2 bis TP4): Der Nachweis ist ein Baustein (`TitleProof`) mit einer einzigen Belegregel;
/// der Abspiel-Stempel delegiert dorthin. Alle Namen und Kennungen sind erfunden.
@Suite("Nachweis als Baustein (B-908 P7-3a-0)") struct TitleProofContractTests: StampTestBed {
    /// Eine Welt mit Behauptung, Identität und dem erwarteten Urteil (`nil` = der Nachweis wirft, also kein Stempel).
    private struct Case {
        var name: String
        var world: TitleWorld
        var claim: ProgressTitleClaim
        var identity: WatchProgressRepository.WriteIdentity
        var kind: SourceKind
        var generationReader: ChannelFetch.GenerationReader?
        var expected: Bool?
    }

    private func film(
        _ name: String, expected: Bool?, prepare: (TitleWorld) throws -> Void = { _ in },
        stamped: Bool = true, reader: ChannelFetch.GenerationReader? = nil
    ) throws -> Case {
        let world = try TitleWorld(stamped: stamped)
        try world.channel("11")
        try prepare(world)
        return Case(
            name: name, world: world, claim: try #require(claim(in: world)),
            identity: .init(streamID: "11", sourceID: world.source, kind: .vod), kind: .m3uURL,
            generationReader: reader, expected: expected
        )
    }

    private func xtream(_ name: String, expected: Bool?, list: String? = nil) throws -> Case {
        let world = try xtreamWorld()
        if let list { try storeList(world, json: list) }
        return Case(
            name: name, world: world, claim: try #require(claim(episode: "501", parent: "P1", in: world)),
            identity: .init(streamID: "501", sourceID: world.source, kind: .series), kind: .xtream,
            generationReader: nil, expected: expected
        )
    }

    private func m3u(_ name: String, expected: Bool?, directoryKey: String? = nil) throws -> Case {
        let world = try m3uWorld(directoryKey: directoryKey)
        return Case(
            name: name, world: world, claim: try #require(claim(episode: "e1", parent: nil, in: world)),
            identity: .init(streamID: "e1", sourceID: world.source, kind: .series), kind: .m3uURL,
            generationReader: nil, expected: expected
        )
    }

    private func cases() throws -> [Case] {
        let flipping = FlippingMarker()
        let episode = WatchProgressTitleStamp.list(#"{"id":501,"episodeNum":3,"season":2}"#)
        return [
            try film("Film, Anker trägt die Kennung", expected: true),
            try film("Film, Anker trägt eine andere Kennung", expected: false) { try $0.rekey("11", to: "t:andere") },
            try film("Film, zwei Kennungen am Anker", expected: false) { try $0.channel("11", key: "t:zweite") },
            try film("Film, Stempel nicht aktuell", expected: false, stamped: false),
            try film("Film, Marker wechselt in der Lesung", expected: nil, reader: flipping.reader),
            try xtream("Xtream-Folge ohne gespeicherte Liste", expected: true),
            try xtream("Xtream-Folge, Liste bestätigt", expected: true, list: episode),
            try xtream(
                "Xtream-Folge, Liste nennt andere Nummern", expected: false,
                list: WatchProgressTitleStamp.list(#"{"id":501,"episodeNum":4,"season":2}"#)
            ),
            try xtream(
                "Xtream-Folge, Liste ohne die Folge", expected: false,
                list: WatchProgressTitleStamp.list(#"{"id":999,"episodeNum":3,"season":2}"#)
            ),
            try xtream("Xtream-Folge, Liste nicht lesbar", expected: false, list: "kein json"),
            try m3u("M3U-Folge, Verzeichniszeile trägt die Kennung", expected: true),
            try m3u("M3U-Folge, Verzeichniszeile trägt eine andere Kennung", expected: false, directoryKey: "t:andere"),
        ]
    }

    /// Was der Baustein selbst belegt, ohne den Aktor: dieselbe Regel, von Hand zusammengesetzt.
    private func proof(_ item: Case) throws -> Bool? {
        let context = ModelContext(item.world.container)
        let hooks = TitleProof.Hooks(generationReader: item.generationReader)
        let source = item.identity.sourceID
        do {
            switch (item.claim.kind, item.kind) {
            case (.vod, _):
                return try TitleProof.anchorKey(
                    sourceID: source, kind: .vod, anchorStreamID: item.identity.streamID, in: context, hooks: hooks
                ) == item.claim.titleKey
            case (.series, .xtream):
                let parent = try #require(item.claim.parentSeriesStreamID)
                return try TitleProof.anchorKey(
                    sourceID: source, kind: .series, anchorStreamID: parent, in: context, hooks: hooks
                ) {
                    TitleProof.episodeListAllows(
                        try TitleProof.episodeListVerdict(
                            streamID: item.identity.streamID, parent: parent, sourceID: source, in: context, hooks: hooks
                        ),
                        claimed: item.claim.episode, requireList: false
                    )
                } == item.claim.titleKey
            default:
                return try TitleProof.m3uEpisode(
                    sourceID: source, streamID: item.identity.streamID, expected: item.claim.episode, in: context, hooks: hooks
                )?.titleKey == item.claim.titleKey
            }
        } catch { return nil }
    }

    // MARK: - TP2: eine Belegregel

    @Test func tp2DerAbspielStempelBelegtGenauDann_wennDerBausteinDieBehauptungBelegt() async throws {
        for item in try cases() {
            let viaRepository: Bool?
            do {
                viaRepository = try await WatchProgressRepository.TitleStampProbe.$current.withValue(
                    .init(generationReader: item.generationReader)
                ) {
                    try await item.world.progressRepository().proves(item.claim, identity: item.identity)
                }
            } catch { viaRepository = nil }
            let viaProof = try proof(item)
            #expect(viaRepository == viaProof, "\(item.name): Stempel \(String(describing: viaRepository)), Baustein \(String(describing: viaProof))")
            #expect(viaRepository == item.expected, "\(item.name): erwartet \(String(describing: item.expected))")
        }
    }

    @Test func tp2DerBausteinLiefertDieKennungDesAnkersNichtDieBehauptung() throws {
        let world = try xtreamWorld()
        let context = ModelContext(world.container)
        #expect(try TitleProof.anchorKey(sourceID: world.source, kind: .series, anchorStreamID: "P1", in: context) == world.key)
        #expect(try TitleProof.anchorKey(sourceID: world.source, kind: .series, anchorStreamID: "fehlt", in: context) == nil)
        let m3uStage = try m3uWorld()
        let m3uContext = ModelContext(m3uStage.container)
        let found = try #require(try TitleProof.m3uEpisode(
            sourceID: m3uStage.source, streamID: "e1", expected: nil, in: m3uContext
        ))
        #expect(found.titleKey == m3uStage.key)
        #expect(found.numbering == EpisodeNumbering(season: 2, episode: 3), "ohne Erwartung liefert der Katalog die Nummern")
        #expect(try TitleProof.m3uEpisode(
            sourceID: m3uStage.source, streamID: "e1", expected: EpisodeNumbering(season: 2, episode: 4), in: m3uContext
        ) == nil, "andere Nummern als erwartet: kein Beleg")
    }

    // MARK: - TP3: Folgenlisten-Regel

    @Test func tp3EpisodeListAllowsBehaeltDasHeutigeUrteilUndVerlangtMitRequireListDieBestaetigung() throws {
        let numbering = try #require(EpisodeNumbering(season: 2, episode: 3))
        let other = try #require(EpisodeNumbering(season: 2, episode: 4))
        // requireList: false = heute (der Abspiel-Stempel): keine Liste ist erlaubt, ein Widerspruch nie.
        #expect(TitleProof.episodeListAllows(.noList, claimed: numbering, requireList: false))
        #expect(!TitleProof.episodeListAllows(.contradicts, claimed: numbering, requireList: false))
        #expect(TitleProof.episodeListAllows(.confirms(numbering), claimed: numbering, requireList: false))
        #expect(!TitleProof.episodeListAllows(.confirms(other), claimed: numbering, requireList: false))
        // requireList: true verlangt .confirms.
        #expect(!TitleProof.episodeListAllows(.noList, claimed: numbering, requireList: true))
        #expect(!TitleProof.episodeListAllows(.contradicts, claimed: numbering, requireList: true))
        #expect(TitleProof.episodeListAllows(.confirms(numbering), claimed: numbering, requireList: true))
        #expect(!TitleProof.episodeListAllows(.confirms(other), claimed: numbering, requireList: true))
        #expect(TitleProof.episodeListAllows(.confirms(numbering), claimed: nil, requireList: true), "ohne Behauptung zählt die Liste")
    }

    @Test func tp3DasListenurteilUnterscheidetKeineListeBestaetigungUndWiderspruch() throws {
        let world = try xtreamWorld()
        let context = ModelContext(world.container)
        func verdict() throws -> TitleProof.ListVerdict {
            try TitleProof.episodeListVerdict(streamID: "501", parent: "P1", sourceID: world.source, in: context)
        }
        #expect(try verdict() == .noList)
        try storeList(world, json: WatchProgressTitleStamp.list(#"{"id":501,"episodeNum":3,"season":2}"#))
        #expect(try verdict() == .confirms(EpisodeNumbering(season: 2, episode: 3)!))
        try storeList(
            world, json: WatchProgressTitleStamp.list(#"{"id":501,"episodeNum":5,"season":2}"#),
            fetchedAt: Date().addingTimeInterval(60)
        )
        #expect(try verdict() == .confirms(EpisodeNumbering(season: 2, episode: 5)!), "die jüngste Liste zählt")
        try storeList(world, json: "kein json", fetchedAt: Date().addingTimeInterval(120))
        #expect(try verdict() == .contradicts)
    }

    // MARK: - TP4: keine Restkopie im Abspiel-Stempel

    @Test func tp4DerAbspielStempelTraegtKeineKlammerKeineAnkerlesungKeineListendekodierung() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/IPTVSync/WatchProgressRepository+TitleStamp.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        // Nur Code zählt: Kommentarzeilen dürfen die Begriffe nennen.
        let code = source.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        for forbidden in [
            "readConsistently", "hasCurrentTitleKeys", "hasCurrentSeriesDirectoryTitleKeys", "TitleAnchorCatalog",
            "SeriesFetch", "rowsByStreamIDs", "JSONDecoder", "CachedSeriesEpisodeList", "SeriesEpisodeListPayload",
        ] {
            #expect(!code.contains(forbidden), "\(forbidden) gehört in TitleProof")
        }
        #expect(code.contains("TitleProof."), "der Abspiel-Stempel delegiert")
    }
}

/// Ein Marker, der bei jeder Lesung wechselt: Die Klammer wird nie stabil.
private final class FlippingMarker: Sendable {
    private let a = UUID(), b = UUID()
    private let count = DeckReadCounter()
    var reader: ChannelFetch.GenerationReader {
        { [self] _, _ in
            count.hit()
            return count.value % 2 == 1 ? a : b
        }
    }
}
