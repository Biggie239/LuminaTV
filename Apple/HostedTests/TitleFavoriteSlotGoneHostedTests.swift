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
/// Die Welt des Stern-Platzes im Einzel-Fall (B-908 P6-7b-2): ein Deck mit **einer** Fassung (keine Darstellung, `current` bleibt
/// leer, `single` liefert das Deck), das kommt und geht, und der Stand von jetzt.
@MainActor @Observable private final class SlotGoneWorld {
    let source: UUID
    var deck: TitleVersionDeck?
    var token: DetailVersionToken
    let lockBox: ContentLockSnapshotBox
    var appeared = 0
    /// Ob die Seite eine Fassungsdarstellung zeigt (mindestens zwei freie Fassungen): dann liefert `current` das Deck.
    var presentation = false

    init(source: UUID, token: DetailVersionToken, lockBox: ContentLockSnapshotBox) {
        self.source = source
        self.token = token
        self.lockBox = lockBox
    }

    func current() -> TVTitleFavorite.Current? { presentation ? single() : nil }

    func single() -> TVTitleFavorite.Current? {
        deck.map { TVTitleFavorite.Current(deck: .stream($0), token: token, origin: .film(sourceID: source, streamID: "a")) }
    }

    func now() -> TitleFavoriteNow? {
        deck.map { TitleFavoriteNow(deck: .stream($0), token: token, lockBox: lockBox) }
    }
}

private struct SlotGoneHost: View {
    let world: SlotGoneWorld
    let base: TVTitleFavorite.Base
    let recorder: TitleFavoriteRecorder
    let log: GoneReadLog

    var body: some View {
        TitleFavoriteSlot(TVTitleFavorite(
            base: base, current: { world.current() }, now: { world.now() }, alive: { true }, rounds: TitleFavoriteRounds(), probe: recorder,
            onAppear: { world.appeared += 1 }, single: { world.single() }, readGone: log.reader
        ))
    }
}

/// **Der Stern-Platz der Apple-TV-Knopfreihe mit entfernter Fassung** (B-908 P6-7b-2, Plan §30.q.7 GT1 bis GT3): Im Einzel-Fall
/// (eine freie Fassung) wechselt der Platz bei geltender Menge in den Titel-Modus — **ohne Neuaufbau** der Ansicht, damit der
/// Fokus bleibt. Der Platz ist nicht antippbar; der Test ruft den Tipp-Weg der Prüfnaht. Ordnung nur über Halter, Quittungen
/// und Zähler. Alle Titel und Kennungen sind erfunden.
@Suite(.serialized) @MainActor struct TitleFavoriteSlotGoneHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private struct Rig: HostedWindowOwner {
        var retainedUntilTeardown: [AnyObject] { [container] }
        let world: SlotGoneWorld
        let recorder: TitleFavoriteRecorder
        let container: ModelContainer
        let window: UIWindow
        let log: GoneReadLog
    }

    private func makeRig(
        gone: [String], ids: [String] = ["a"], rows seeded: [String] = [], base: TVTitleFavorite.Base? = nil
    ) throws -> Rig {
        let box = TitleFavoriteContainerBox()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try favSeed(box, ids: ids, rows: seeded)(container)
        let context = ModelContext(container)
        for id in gone { context.insert(Self.goneRow(id, source: sourceSnapshot.id)) }
        try context.save()
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
        )
        let stamp = TitleDeckStamp(entry: .film(sourceID: sourceSnapshot.id, streamID: "a"), revision: 0, catalogEpoch: 0)
        let world = SlotGoneWorld(
            source: sourceSnapshot.id, token: DetailVersionToken(visit: 1, run: 1, stamp: stamp), lockBox: model.snapshotBox
        )
        let recorder = TitleFavoriteRecorder()
        let log = GoneReadLog()
        let root = SlotGoneHost(
            world: world, base: base ?? .channel(streamID: "a", sourceID: sourceSnapshot.id, kind: .vod), recorder: recorder, log: log
        )
        .modelContainer(container)
        .environment(model)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        window.rootViewController?.view.layoutIfNeeded()
        return Rig(world: world, recorder: recorder, container: container, window: window, log: log)
    }

    private func singleDeck(_ ids: [String] = ["a"]) throws -> TitleVersionDeck {
        guard case .deck(let deck) = favDeck(ids, entry: "a") else { throw SlotGoneTestError.noDeck }
        return deck
    }

    private func tap(_ frame: TitleFavoriteRecorder.Frame?) {
        TitleGroupingReleaseGate.$testOverride.withValue(true) { frame?.tap() }
    }

    private func rows(_ container: ModelContainer) throws -> [FavoriteChannel] {
        try ModelContext(container).fetch(FetchDescriptor<FavoriteChannel>())
    }

    // MARK: - GT1: Modus wechselt ohne Neuaufbau

    @Test func gt1EntfernteFassungWechseltDenModusOhneNeuaufbau() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(gone: ["x"])
            await settle { rig.recorder.favoriteFrames.last != nil }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == false, "ohne Deck gilt die eigene Fassung a: kein Stern")
            rig.world.deck = try singleDeck()
            await settle { rig.recorder.favoriteFrames.last?.isFavorite == true }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == true, "die einzige freie Fassung: Der Titel leuchtet über die entfernte")
            await settle()
            #expect(rig.recorder.goneRuns == [.adopted] && rig.log.calls == 1)
            #expect(rig.world.appeared == 1, "dieselbe Ansicht, nie neu aufgebaut: Der Fokus bleibt")
            await rig.close()
        }
    }

    // MARK: - GT1b: Tipp im Titel-Modus

    @Test func gt1bTippImTitelModusEntferntBeideZeilen() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(gone: ["x"])
            rig.world.deck = try singleDeck()
            await settle { rig.recorder.favoriteFrames.last?.isFavorite == true }
            tap(rig.recorder.favoriteFrames.last)
            await settle { rig.recorder.favoriteOutcomes.count >= 1 }
            #expect(rig.recorder.favoriteOutcomes == [.applied])
            #expect(try rows(rig.container).isEmpty, "auch die Zeile der entfernten Fassung ist weg")
            await settle { rig.recorder.goneRuns.contains(.skipped) }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == false)
            #expect(rig.world.appeared == 1)
            await rig.close()
        }
    }

    // MARK: - GT4: Fassungsdarstellung (mindestens zwei freie Fassungen)

    @Test func gt4ImDarstellungsModusLeuchtetUndEntferntDerPlatzAuchDieEntfernteFassung() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(gone: ["x"], ids: ["a", "b"])
            rig.world.presentation = true
            rig.world.deck = try singleDeck(["a", "b"])
            await settle { rig.recorder.favoriteFrames.last?.isFavorite == true }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == true, "mit zwei Fassungen leuchtet der Titel über die entfernte")
            await quiet()
            #expect(rig.recorder.goneRuns == [.adopted] && rig.log.calls == 1)
            #expect(rig.world.appeared == 1)
            tap(rig.recorder.favoriteFrames.last)
            await settle { rig.recorder.favoriteOutcomes.count >= 1 }
            #expect(rig.recorder.favoriteOutcomes == [.applied])
            #expect(try rows(rig.container).isEmpty, "auch die Zeile der entfernten Fassung ist weg")
            await rig.close()
        }
    }

    // MARK: - GT5: Vorbedingung „Deck und Seite haben dieselbe Quelle und Art“

    @Test func gt5BasisFilterPruefQuelleUndArtDerEigenenFassungMit() async throws {
        try await withDebugGate(true) {
            // Die Basis der Seite zeigt auf eine andere Quelle: Die Zeile `a` der Quelle des Decks gehört nicht zur eigenen Fassung.
            let foreign = TVTitleFavorite.Base.channel(streamID: "a", sourceID: UUID(), kind: .vod)
            let rig = try makeRig(gone: [], rows: ["a"], base: foreign)
            rig.world.deck = try singleDeck()
            await settle { rig.recorder.goneRuns.contains(.skipped) }
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == false, "Basis-Modus zählt nur Zeilen der eigenen Quelle und Art")
            await rig.close()
        }
    }

    // MARK: - GT2: Token wechselt während der Lesung

    @Test func gt2TokenWechselVerwirftDieLesungUndLaeuftNeu() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(gone: ["x"])
            rig.recorder.goneGate.holds = true
            rig.world.deck = try singleDeck()
            await settle { rig.recorder.goneGate.heldCount == 1 }
            #expect(rig.recorder.goneGate.heldCount == 1)
            let stamp = TitleDeckStamp(entry: .film(sourceID: sourceSnapshot.id, streamID: "a"), revision: 1, catalogEpoch: 0)
            rig.world.token = DetailVersionToken(visit: 1, run: 2, stamp: stamp)
            await settle { rig.recorder.goneGate.heldCount == 2 }
            #expect(rig.recorder.goneGate.heldCount == 2, "ein anderes Token startet einen neuen Lauf")
            rig.recorder.goneGate.release()
            await settle { rig.recorder.goneRuns.count == 2 }
            #expect(rig.recorder.goneRuns.filter { $0 == .discarded }.count == 1)
            #expect(rig.recorder.goneRuns.filter { $0 == .adopted }.count == 1)
            #expect(rig.recorder.favoriteFrames.last?.isFavorite == true)
            await rig.close()
        }
    }

    // MARK: - GT3: gemerkte Basis-Aktion nach Gone-Ankunft

    @Test func gt3BasisAktionNachGoneAnkunftSchreibtNichts() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(gone: ["x"])
            await settle { rig.recorder.favoriteFrames.last != nil }
            let staleBase = try #require(rig.recorder.favoriteFrames.last)
            rig.world.deck = try singleDeck()
            await settle { rig.recorder.favoriteFrames.last?.isFavorite == true }
            tap(staleBase)
            await settle()
            #expect(rig.recorder.favoriteTaps == [false], "die alte Basis-Aktion wird abgelehnt: nie beide Wege zugleich")
            #expect(try rows(rig.container).map(\.channelStreamID) == ["x"], "keine Zeile auf a, die entfernte bleibt")
            await rig.close()
        }
    }

    // MARK: - Ohne fremde Zeile

    @Test func ohneFremdeZeileBleibtDerPlatzImBasisModusOhneLesung() async throws {
        try await withDebugGate(true) {
            let rig = try makeRig(gone: [])
            rig.world.deck = try singleDeck()
            await settle { !rig.recorder.goneRuns.isEmpty }
            #expect(rig.recorder.goneRuns.allSatisfy { $0 == .skipped } && rig.log.calls == 0)
            #expect(rig.recorder.baseStarFrames > 0 && rig.recorder.favoriteFrames.last?.isFavorite == false)
            await rig.close()
        }
    }
}

private enum SlotGoneTestError: Error { case noDeck }
#endif
