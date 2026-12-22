import Foundation
import Testing
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

/// **Das Fach der Gone-Menge einer Detailseite** (B-908 P6-7b-1, Plan §30.q.7 GS4, GS5, GS1b, GS13), reine Werte: Schlüssel,
/// `begin`, `finish`, `applies`. Alle Titel und Kennungen sind erfunden.
@Suite struct TitleFavoriteGoneHoldHostedTests {
    private let source = UUID()
    private let generation = UUID()

    private func deck(key: String = "t:1", generation: UUID? = nil) -> TitleFavoriteDeck {
        let rows = [CachedChannelSnapshot(streamID: "a", name: "Film a", groupTitle: nil, kind: .vod, sourceID: source)]
        return .stream(TitleVersionDeck(
            entry: .film(sourceID: source, streamID: "a"),
            scope: TitleVersionLookup.Scope(sourceID: source, kind: .vod, titleKey: key),
            generation: generation ?? self.generation, versions: rows
        ))
    }

    private func key(
        visit: Int = 1, run: Int = 1, revision: Int = 0, epoch: Int = 0, titleKey: String = "t:1", generation: UUID? = nil,
        rows: [FavoriteChannel] = [], user: Bool = true, gate: Int = 0
    ) -> TitleFavoriteGoneKey {
        let stamp = TitleDeckStamp(entry: .film(sourceID: source, streamID: "a"), revision: revision, catalogEpoch: epoch)
        return TitleFavoriteGoneKey(
            token: DetailVersionToken(visit: visit, run: run, stamp: stamp), deck: deck(key: titleKey, generation: generation),
            rows: rows, userEnabled: user, writeGateGeneration: gate
        )
    }

    private func favorite(_ id: String, key: String?) -> FavoriteChannel {
        let row = FavoriteChannel(channelStreamID: id, sourceID: source, kind: .vod)
        row.titleKey = key
        return row
    }

    // MARK: - finish: je Wächter ein Test

    @Test func gs4FinishNimmtUnterDemSelbenSchluesselAn() {
        var hold = TitleFavoriteGoneHold()
        let run = hold.begin(key())
        #expect(hold.finish(run: run, now: key(), result: TitleFavoriteGone.none, isCancelled: false) == .adopted)
    }

    @Test(arguments: ["visit", "deckRun", "revision", "epoch", "titleKey", "generation", "foreign", "user", "writeGate"])
    func gs4gs5gs1bFinishVerwirftBeiJederAnderenGroesse(field: String) {
        var hold = TitleFavoriteGoneHold()
        let run = hold.begin(key())
        let other: TitleFavoriteGoneKey = switch field {
        case "visit": key(visit: 2)
        case "deckRun": key(run: 2)
        case "revision": key(revision: 1)
        case "epoch": key(epoch: 1)
        case "titleKey": key(titleKey: "t:2")
        case "generation": key(generation: UUID())
        case "foreign": key(rows: [favorite("x", key: "t:1")])
        case "user": key(user: false)
        default: key(gate: 1)
        }
        #expect(other != key(), "\(field) gehört zum Schlüssel")
        #expect(hold.finish(run: run, now: other, result: TitleFavoriteGone.none, isCancelled: false) == .discarded)
    }

    @Test func gs5FinishVerwirftEinenErsetztenLauf() {
        var hold = TitleFavoriteGoneHold()
        let old = hold.begin(key())
        _ = hold.begin(key())
        #expect(hold.finish(run: old, now: key(), result: TitleFavoriteGone.none, isCancelled: false) == .discarded)
    }

    @Test func gs5FinishVerwirftEinenAbgebrochenenLauf() {
        var hold = TitleFavoriteGoneHold()
        let run = hold.begin(key())
        #expect(hold.finish(run: run, now: key(), result: TitleFavoriteGone.none, isCancelled: true) == .discarded)
    }

    @Test func gs5FinishOhneSchluesselVonJetztVerwirft() {
        var hold = TitleFavoriteGoneHold()
        let run = hold.begin(key())
        #expect(hold.finish(run: run, now: nil, result: TitleFavoriteGone.none, isCancelled: false) == .discarded)
    }

    @Test func gs6EinLesefehlerIstNurDerEigeneStand() {
        var hold = TitleFavoriteGoneHold()
        let run = hold.begin(key())
        #expect(hold.finish(run: run, now: key(), result: nil, isCancelled: false) == .failed)
        #expect(hold.applies(now: key(), deck: deck()).isEmpty)
    }

    @Test func gs6bNichtLesbareZeilenSindFuerDenJuengstenLaufEinFehlerSonstVerworfen() {
        var hold = TitleFavoriteGoneHold()
        let old = hold.begin(key())
        let run = hold.begin(key())
        #expect(hold.finishUnreadable(run: run, isCancelled: false) == .failed, "der jüngste Lauf: nur der eigene Stand")
        #expect(hold.finishUnreadable(run: old, isCancelled: false) == .discarded, "ein ersetzter Lauf bleibt verworfen")
        #expect(hold.finishUnreadable(run: run, isCancelled: true) == .discarded, "ein abgebrochener Lauf bleibt verworfen")
    }

    @Test func beginZaehltDenLaufHochUndLeertDasFach() {
        var hold = TitleFavoriteGoneHold()
        #expect(hold.begin(key()) == 1)
        #expect(hold.begin(key()) == 2)
    }

    // MARK: - Signatur der fremden Zeilen (GS13)

    @Test func gs13OhneFremdeZeileIstDieSignaturLeer() {
        #expect(key().foreign.isEmpty)
        #expect(key(rows: [favorite("a", key: "t:1")]).foreign.isEmpty, "Zeile auf einer Fassung des Decks: Mitglied, nicht fremd")
        #expect(key(rows: [favorite("x", key: "t:2")]).foreign.isEmpty, "fremde Kennung")
        #expect(key(rows: [favorite("x", key: nil)]).foreign.isEmpty, "leere gespeicherte Kennung")
    }

    @Test func gs13EineFremdeZeileMitDerKennungDesTitelsStehtInDerSignatur() {
        let row = favorite("x", key: "t:1")
        #expect(key(rows: [row]).foreign.count == 1)
        #expect(key(rows: [row]).foreign.first?.contains(row.id.uuidString) == true)
    }

    @Test func gs9bEineGeaenderteKennungAendertDieSignatur() {
        let row = favorite("x", key: "t:1")
        let before = key(rows: [row])
        row.titleKey = "t:2"
        #expect(key(rows: [row]) != before)
    }
}
