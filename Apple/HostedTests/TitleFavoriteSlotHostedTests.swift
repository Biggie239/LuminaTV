import Foundation
import Observation
import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Die Welt des Stern-Platzes: ein Deck, das kommt und geht, und die Stände von jetzt, die die Seite dem Platz gibt.
@MainActor @Observable final class TitleFavoriteSlotWorld {
    let source: UUID
    var deck: TitleVersionDeck?
    var token: DetailVersionToken
    let lockBox: ContentLockSnapshotBox
    var appeared = 0
    /// Lebt die Seite noch (Besuch und Einstieg)? Tests schalten es aus, um eine ersetzte Seite nachzustellen.
    var alive = true

    init(source: UUID, token: DetailVersionToken, lockBox: ContentLockSnapshotBox) {
        self.source = source
        self.token = token
        self.lockBox = lockBox
    }

    func current() -> TVTitleFavorite.Current? {
        deck.map { TVTitleFavorite.Current(deck: .stream($0), token: token, origin: .film(sourceID: source, streamID: "a")) }
    }

    func now() -> TitleFavoriteNow? {
        deck.map { TitleFavoriteNow(deck: .stream($0), token: token, lockBox: lockBox) }
    }
}

/// Die Ansicht, die der Platz in der Knopfreihe bekommt: Jeder Wechsel des Decks baut den Wert neu (wie die Seite).
private struct TitleFavoriteSlotHost: View {
    let world: TitleFavoriteSlotWorld
    let base: TVTitleFavorite.Base
    let rounds: TitleFavoriteRounds
    let recorder: TitleFavoriteRecorder

    var body: some View {
        TitleFavoriteSlot(TVTitleFavorite(
            base: base, current: { world.current() }, now: { world.now() }, alive: { world.alive }, rounds: rounds, probe: recorder,
            onAppear: { world.appeared += 1 }
        ))
    }
}

/// **Der Stern-Platz der Apple-TV-Knopfreihe** (B-908 P5b-3c, Plan §29.23.5 TF-HT1 bis TF-HT4 mit D6): Anzeige und Tipp in beiden Modi,
/// der Wechsel zwischen ihnen in beide Richtungen und das Verhalten gemerkter alter Aktionen. Der Platz ist nicht antippbar; der Test
/// ruft den Tipp-Weg, den der Platz an die Prüfnaht meldet. Schreibende Titel-Tipps laufen innerhalb von `$testOverride` (der Task erbt
/// die Öffnung). Ordnung nur über Zähler und Quittungen, nie über Wartezeiten.
@Suite(.serialized) @MainActor struct TitleFavoriteSlotHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private struct Rig: HostedWindowOwner {
        var retainedUntilTeardown: [AnyObject] { [container] }
        let world: TitleFavoriteSlotWorld
        let recorder: TitleFavoriteRecorder
        let container: ModelContainer
        let window: UIWindow
    }

    private func titleDeck(_ ids: [String] = ["a", "b"]) throws -> TitleVersionDeck {
        guard case .deck(let deck) = favDeck(ids, entry: "a") else { throw TitleFavoriteSlotTestError.noDeck }
        return deck
    }

    private func makeRig(rows: [String] = [], withDeck: Bool, base: TVTitleFavorite.Base? = nil) throws -> Rig {
        let box = TitleFavoriteContainerBox()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try favSeed(box, ids: ["a", "b"], rows: rows)(container)
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
        )
        let stamp = TitleDeckStamp(entry: .film(sourceID: sourceSnapshot.id, streamID: "a"), revision: 0, catalogEpoch: 0)
        let world = TitleFavoriteSlotWorld(
            source: sourceSnapshot.id, token: DetailVersionToken(visit: 1, run: 1, stamp: stamp), lockBox: model.snapshotBox
        )
        if withDeck { world.deck = try titleDeck() }
        let recorder = TitleFavoriteRecorder()
        let root = TitleFavoriteSlotHost(
            world: world, base: base ?? .channel(streamID: "a", sourceID: sourceSnapshot.id, kind: .vod), rounds: TitleFavoriteRounds(),
            recorder: recorder
        )
        .modelContainer(container)
        .environment(model)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        window.rootViewController?.view.layoutIfNeeded()
        return Rig(world: world, recorder: recorder, container: container, window: window)
    }

    /// Löst den Tipp-Weg des jüngsten Bildes aus; mit offenem Test-Schreib-Gate, wie `favTap`.
    private func tap(_ frame: TitleFavoriteRecorder.Frame?) {
        TitleGroupingReleaseGate.$testOverride.withValue(true) { frame?.tap() }
    }

    private func rows(_ container: ModelContainer) throws -> [FavoriteChannel] {
        try ModelContext(container).fetch(FetchDescriptor<FavoriteChannel>())
    }

    // MARK: - TF-HT1, TF-HT4: Basis-Modus (kein Deck)

    @Test func tfHT1PlatzOhneDeckFolgtDerEigenenFassungUndLegtZeileOhneKennungAn() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(rows: ["b"], withDeck: false)
            await settle { rig.recorder.favoriteFrames.last != nil }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == false, "die Zeile liegt auf Fassung b, ohne Deck zählt nur a")
            #expect(rig.recorder.baseStarFrames > 0, "ohne Deck meldet der Platz den Basis-Modus")
            tap(rig.recorder.favoriteFrames.last)
            await settle { (try? rows(rig.container).count) == 2 }
            let all = try rows(rig.container)
            #expect(all.map(\.channelStreamID).sorted() == ["a", "b"], "die Zeile der eigenen Fassung kommt dazu")
            #expect(all.first { $0.channelStreamID == "a" }?.titleKey == nil, "ohne Kennung: Der Basis-Weg ist der heutige Stern")
            #expect(rig.recorder.favoriteTaps == [true])
            await rig.close()
        }
    }

    @Test func tfHT4BasisAktionWirktWieDerHeutigeSternAufDieEigeneFassung() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(rows: ["a"], withDeck: false)
            await settle { rig.recorder.favoriteFrames.last != nil }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == true)
            tap(rig.recorder.favoriteFrames.last)
            await settle { (try? rows(rig.container).isEmpty) == true }
            #expect(try rows(rig.container).isEmpty, "ein zweiter Tipp nimmt die Zeile der eigenen Fassung wieder heraus")
            await settle { rig.recorder.favoriteFrames.last?.isFavorite == false }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == false)
            await rig.close()
        }
    }

    /// Eine gemerkte Basis-Aktion einer **ersetzten** Seite (Besuch oder Einstieg nicht mehr lebend) schreibt nichts.
    @Test func tfHT8BasisAktionEinerErsetztenSeiteSchreibtNichts() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(withDeck: false)
            await settle { rig.recorder.favoriteFrames.last != nil }
            let stale = rig.recorder.favoriteFrames.last
            rig.world.alive = false
            tap(stale)
            await settle()
            #expect(rig.recorder.favoriteTaps == [false], "die ersetzte Seite nimmt den Tipp nicht an")
            #expect(try rows(rig.container).isEmpty, "keine Zeile auf der verworfenen Fassung")
            rig.world.alive = true
            tap(rig.recorder.favoriteFrames.last)
            await settle { (try? rows(rig.container).count) == 1 }
            #expect(try rows(rig.container).count == 1, "die lebende Seite schreibt wie heute")
            await rig.close()
        }
    }

    @Test func tfHT4bBasisSerieLegtDieZeileDerEigenenSerieAn() async throws {
        try await withDebugGate(true) {
            let base = TVTitleFavorite.Base.series(sourceID: sourceSnapshot.id, groupTitle: "DE | Serien", seriesKey: "kaltenbach-de")
            let rig = try makeRig(withDeck: false, base: base)
            await settle { rig.recorder.favoriteFrames.last != nil }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == false)
            tap(rig.recorder.favoriteFrames.last)
            await settle { (try? rows(rig.container).count) == 1 }
            let row = try #require(try rows(rig.container).first)
            #expect(row.seriesKey == "kaltenbach-de" && row.channelStreamID.isEmpty, "wie der heutige M3U-Stern (Identität Quelle, Gruppe, Serienschlüssel)")
            await settle { rig.recorder.favoriteFrames.last?.isFavorite == true }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == true)
            await rig.close()
        }
    }

    // MARK: - TF-HT2: das Deck trifft ein und geht wieder

    @Test func tfHT2DeckTrifftEinDieselbeAnsichtAnzeigeFolgtDerRegel() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(rows: ["b"], withDeck: false)
            await settle { rig.recorder.favoriteFrames.last != nil }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == false)
            let baseFrames = rig.recorder.baseStarFrames
            rig.world.deck = try titleDeck()
            await settle { rig.recorder.favoriteFrames.last?.isFavorite == true }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == true, "mit Deck zählt die Fassung b: Der Titel ist Favorit")
            #expect(rig.recorder.baseStarFrames == baseFrames, "im Titel-Modus meldet der Platz keinen Basis-Stern mehr")
            #expect(rig.world.appeared == 1, "dieselbe Ansicht: Sie erscheint genau einmal, nie neu aufgebaut")
            rig.world.deck = nil
            await settle { rig.recorder.favoriteFrames.last?.isFavorite == false }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == false, "ohne Deck wieder die eigene Fassung")
            #expect(rig.world.appeared == 1, "auch der Rückweg baut die Ansicht nicht neu auf")
            await rig.close()
        }
    }

    // MARK: - Titel-Modus: echter Tipp ändert die richtige Zeile

    @Test func tfHT5TitelTippOhneMitgliedLegtDenUrsprungAn() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(withDeck: true)
            await settle { rig.recorder.favoriteFrames.last != nil }
            tap(rig.recorder.favoriteFrames.last)
            await settle { rig.recorder.favoriteOutcomes.count >= 1 }
            #expect(rig.recorder.favoriteOutcomes == [.applied])
            #expect(try rows(rig.container).map(\.channelStreamID) == ["a"], "der Ursprung der Seite, mit Kennung")
            await rig.close()
        }
    }

    @Test func tfHT5bTitelTippMitMitgliedAufAndererFassungEntferntGenauDieseZeile() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(rows: ["b"], withDeck: true)
            await settle { rig.recorder.favoriteFrames.last != nil }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == true)
            tap(rig.recorder.favoriteFrames.last)
            await settle { rig.recorder.favoriteOutcomes.count >= 1 }
            #expect(rig.recorder.favoriteOutcomes == [.applied])
            #expect(try rows(rig.container).isEmpty, "die Zeile auf Fassung b ist weg; es entsteht keine Zeile auf a")
            await rig.close()
        }
    }

    // MARK: - TF-HT3: Titel-Aktion nach Deckverlust (und D6 Gegenrichtung)

    @Test func tfHT3TitelAktionNachDeckverlustSchreibtNichtsUndSchaltetNichtUm() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(withDeck: true)
            await settle { rig.recorder.favoriteFrames.last != nil }
            let staleTitle = try #require(rig.recorder.favoriteFrames.last)
            rig.world.deck = nil
            await settle { rig.recorder.baseStarFrames > 0 }
            tap(staleTitle)
            await settle()
            #expect(rig.recorder.favoriteTaps == [false], "die alte Titel-Aktion wird abgelehnt (das Deck gilt nicht mehr)")
            #expect(try rows(rig.container).isEmpty, "keine Zeile, kein Umschalten der eigenen Fassung")
            #expect(rig.recorder.favoriteOutcomes.isEmpty)
            await rig.close()
        }
    }

    @Test func tfHT6D6BasisAktionNachDeckankunftSchreibtNichts() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(withDeck: false)
            await settle { rig.recorder.favoriteFrames.last != nil }
            let staleBase = try #require(rig.recorder.favoriteFrames.last)
            let before = rig.recorder.favoriteFrames.count
            rig.world.deck = try titleDeck()
            await settle { rig.recorder.favoriteFrames.count > before }
            tap(staleBase)
            await settle()
            #expect(rig.recorder.favoriteTaps == [false], "die alte Basis-Aktion wird abgelehnt, sobald das Deck gilt: nie beide Wege zugleich")
            #expect(try rows(rig.container).isEmpty, "keine Zeile, kein Umschalten")
            tap(rig.recorder.favoriteFrames.last)
            await settle { rig.recorder.favoriteOutcomes.count >= 1 }
            #expect(rig.recorder.favoriteOutcomes == [.applied], "die neue Aktion im Titel-Modus arbeitet")
            #expect(try rows(rig.container).map(\.channelStreamID) == ["a"])
            await rig.close()
        }
    }

    @Test func tfHT7TitelAktionMitAltemTokenNachDeckwechselSchreibtNichts() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(withDeck: true)
            await settle { rig.recorder.favoriteFrames.last != nil }
            let stale = try #require(rig.recorder.favoriteFrames.last)
            let stamp = TitleDeckStamp(entry: .film(sourceID: sourceSnapshot.id, streamID: "a"), revision: 1, catalogEpoch: 0)
            rig.world.token = DetailVersionToken(visit: 1, run: 2, stamp: stamp)
            await settle()
            tap(stale)
            await settle()
            #expect(rig.recorder.favoriteTaps == [false], "ein anderes Token (neuer Lauf, neuer Stempel) lehnt die alte Aktion ab")
            #expect(try rows(rig.container).isEmpty)
            await rig.close()
        }
    }
}

private enum TitleFavoriteSlotTestError: Error { case noDeck }
#endif
