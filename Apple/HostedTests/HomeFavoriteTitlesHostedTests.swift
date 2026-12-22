import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVPlayer_iOS
@testable import IPTVSync

#if DEBUG
/// B-908 P6-3c (Plan §30.d HF1 und die Regeln der Faltung): Die statische Faltung der Favoriten der Startseite, direkt aus
/// der Test-Task mit gezählten Händen. Alle Fixtures sind erfunden.
@MainActor
@Suite struct HomeFavoriteTitlesHostedTests {
    private let source = UUID()

    private func channel(_ id: String, kind: ChannelKind = .vod) -> HomeContent.HomeFavoriteEntry {
        .channel(CachedChannel(streamID: id, name: "Film \(id)", groupTitle: "G", kind: kind, sourceID: source, generation: UUID()))
    }

    private func candidate(
        _ entry: HomeContent.HomeFavoriteEntry, id: String, at seconds: TimeInterval, stored: String? = nil, directory: Bool = false
    ) -> HomeFavoriteTitles.Candidate {
        HomeFavoriteTitles.Candidate(
            entry: entry, favoriteID: UUID(uuidString: "00000000-0000-0000-0000-\(String(format: "%012d", Int(id) ?? 0))") ?? UUID(),
            addedAt: Date(timeIntervalSince1970: seconds), storedTitleKey: stored, isDirectoryForm: directory
        )
    }

    private func makeHands(
        identities: [String: String] = [:], marked: Bool = true, fails: Bool = false,
        directoryIdentities: [SeriesDirectoryRef: TitleListIdentity] = [:]
    ) -> (HomeFavoriteTitles.Hands, Box) {
        let box = Box()
        let directory = TitleListAnchors.DirectoryReading(identities: directoryIdentities, generation: nil, hiddenMark: marked ? [] : nil)
        let source = source
        return (HomeFavoriteTitles.Hands(
            channels: { rows, _, kind in
                box.channelRows.append(rows.map(\.streamID))
                if fails { throw CancellationError() }
                let found = rows.compactMap { row in identities[row.streamID].flatMap {
                    TitleListIdentity(sourceID: source, kind: kind, titleKey: $0)
                }.map { (row.streamID, $0) } }
                return TitleListAnchors.Reading(
                    identities: Dictionary(uniqueKeysWithValues: found), generation: nil, hiddenMark: marked ? [] : nil
                )
            },
            directories: { _, _ in box.directoryCalls += 1; return directory }
        ), box)
    }

    @MainActor final class Box { var channelRows: [[String]] = []; var directoryCalls = 0 }

    private func ids(_ entries: [HomeContent.HomeFavoriteEntry]) -> [String] {
        entries.map { if case .channel(let channel) = $0 { channel.streamID } else { "series" } }
    }

    private var world: [HomeFavoriteTitles.Candidate] {
        [candidate(channel("3"), id: "3", at: 300), candidate(channel("2"), id: "2", at: 200), candidate(channel("1"), id: "1", at: 100)]
    }

    /// Eine Betriebsart „an“ für die statische Faltung (sie liest Tor und Schalter nie selbst).
    private var mode: TitleListMode { TitleListMode(isGrouping: true, gate: TitleGroupingReadGate.snapshot) }

    private let two = ["1": "t:1", "2": "t:1", "3": "t:2"]

    /// HF1: Ohne Betriebsart: dieselben Karten in derselben Reihenfolge, **kein** Abruf (Zählnaht 0). Rot, wenn der Ankerabruf
    /// vor der Betriebsart steht.
    @Test func hf1WithoutAModeTheFoldIsTheBaseAndCallsNothing() {
        let (hands, box) = makeHands(identities: two)
        #expect(ids(HomeFavoriteTitles.fold(world, mode: nil, hands: hands)) == ["3", "2", "1"])
        #expect(box.channelRows.isEmpty && box.directoryCalls == 0)
    }

    /// Zwei Fassungen eines Titels: eine Karte, der Vertreter ist die Fassung des frühesten Sterns, und sie steht an dessen
    /// Stelle. Rot, wenn der späteste Stern gilt.
    @Test func twoVersionsFoldToTheEarliestStar() {
        let (hands, box) = makeHands(identities: two)
        #expect(ids(HomeFavoriteTitles.fold(world, mode: mode, hands: hands)) == ["3", "1"])
        #expect(box.channelRows == [["3", "2", "1"]], "ein Abruf je (Quelle, Art), alle drei Zeilen")
    }

    /// Eine Lesung ohne Marke ist nie gebündelt, und ein Lesefehler heißt eigene Karten (der heutige Weg).
    @Test func aReadingWithoutAMarkAndAReadFailureStayOwnCards() {
        let (noMark, _) = makeHands(identities: two, marked: false)
        #expect(ids(HomeFavoriteTitles.fold(world, mode: mode, hands: noMark)) == ["3", "2", "1"])
        let (failing, _) = makeHands(identities: two, fails: true)
        #expect(ids(HomeFavoriteTitles.fold(world, mode: mode, hands: failing)) == ["3", "2", "1"])
    }

    /// Live fragt nie nach einer Identität; Kennungen gleicher Nummer in anderer Art gelten nicht als Dublette.
    @Test func liveAsksNoAnchorsAndTheSameNumberInAnotherKindIsNoDuplicate() {
        let candidates = [
            candidate(channel("1", kind: .live), id: "1", at: 300), candidate(channel("1", kind: .vod), id: "2", at: 200),
            candidate(channel("1", kind: .series), id: "3", at: 100),
        ]
        let (hands, box) = makeHands()
        #expect(HomeFavoriteTitles.fold(candidates, mode: mode, hands: hands).count == 3)
        #expect(box.channelRows.count == 2, "nur Film und Serie, nie Live")
    }

    /// Der Deckel der Identitäts-Abrufe: höchstens 500 Zeilen; die übrigen bleiben eigene Karten.
    @Test func atMostFiveHundredFavoritesAskForAnIdentity() {
        let many = (1...501).map { candidate(channel("\($0)"), id: "\($0)", at: Double(1_000 - $0)) }
        let (hands, box) = makeHands()
        #expect(HomeFavoriteTitles.fold(many, mode: mode, hands: hands).count == 501)
        #expect(box.channelRows.first?.count == HomeFavoriteTitles.lookupCap)
    }
    /// M3U-Verzeichnis: Zwei Fassungen derselben Serie falten zu einer Karte (frühester Stern). Die gespeicherte Kennung der
    /// Zeile entscheidet die eine Regel `TitleFavoriteMembership.storedKeyAgrees`: gleiche Kennung bündelt, eine fremde
    /// Kennung (Stream-Kennung wiederverwendet) macht die Zeile zur eigenen Karte.
    @Test func directoryRowsFoldAndAForeignStoredKeyMakesAnOwnCard() throws {
        func series(_ key: String, group: String) -> CachedSeriesSnapshot {
            CachedSeriesSnapshot(sourceID: source, groupTitle: group, seriesKey: key, displayTitle: "Serie", logoURL: nil, episodeCount: 1)
        }
        let (first, second) = (series("k1", group: "A"), series("k2", group: "B"))
        func ref(_ snapshot: CachedSeriesSnapshot) -> SeriesDirectoryRef { SeriesDirectoryRef(snapshot)! }
        let identity = try #require(TitleListIdentity(sourceID: source, kind: .series, titleKey: "t:9"))
        let directory = [ref(first): identity, ref(second): identity]
        func fold(storedFirst: String?) -> [HomeContent.HomeFavoriteEntry] {
            let (hands, _) = makeHands(directoryIdentities: directory)
            return HomeFavoriteTitles.fold(
                [candidate(.series(second), id: "2", at: 200, directory: true),
                 candidate(.series(first), id: "1", at: 100, stored: storedFirst, directory: true)],
                mode: mode, hands: hands
            )
        }
        for stored in [nil, "", "t:9"] {
            let folded = fold(storedFirst: stored)
            #expect(folded.count == 1, "leer oder gleich: gebündelt (\(stored ?? "nil"))")
            if case .series(let shown) = folded[0] { #expect(shown.seriesKey == "k1", "der früheste Stern vertritt") }
        }
        #expect(fold(storedFirst: "t:other").count == 2, "fremde gespeicherte Kennung: eigene Karte")
    }
}

#endif
