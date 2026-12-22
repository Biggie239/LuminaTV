import Foundation
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import IPTVTopShelf
@testable import IPTVPlayer_iOS

/// B-908 P6-5-2b (Plan §30.d TS5, TS6, §30.e R9): Der Ablauf eines Bühnenlaufs (`TopShelfStageMapping.settle`) ohne tvOS.
/// Die Hände sind Haken, die **zwischen** den Wartepunkten eingreifen (Wieder-Sperren während der Bilder oder des Nachweises,
/// Abbruch, andere Marke); jede Aussage hängt an Zählern und Ergebnissen, nie an Wartezeiten. Alle Fixtures sind erfunden.
@MainActor
@Suite struct TopShelfStageSettleHostedTests {
    private let source = UUID()
    private let policy = EnrichmentPolicy.standard
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    let imageFile = TopShelfImageFile(
        name: TopShelfImageFile.name(for: URL(string: "https://anbieter.example/cover.jpg")!)
    )!

    private func card(_ streamID: String) -> HomeCard {
        HomeCard(
            id: streamID,
            target: .channel(CachedChannel(
                streamID: streamID, name: "Film \(streamID)", logoURL: "https://anbieter.example/cover.jpg", kind: .vod, sourceID: source
            )),
            item: CatalogItem(
                title: "Film \(streamID)", year: "", genre: "", kind: .film, gradientTop: .black, gradientBottom: .black,
                watchProgress: nil, posterURLString: "https://anbieter.example/cover.jpg"
            )
        )
    }

    private func link(_ streamID: String) -> TopShelfDeepLink { TopShelfDeepLink(kind: .vod, sourceID: source, streamID: streamID)! }

    private func capture(lock: Int = 0) -> TitleListCapture {
        TitleListCapture(
            mode: TitleListMode(isGrouping: true, gate: .init(isOpen: true, generation: 0)),
            lockRevision: lock, catalogEpoch: 0, catalogGeneration: 0
        )
    }

    /// Ein greifender Sperrstand (damit der Nachweis überhaupt läuft und gezählt wird).
    private var enforcing: ContentLockSnapshot {
        .enforced(ContentLockList(locksRecognizedAdult: false, lockedGroups: [], exemptGroups: [], lockedChannels: [
            LockedChannelKey(sourceID: source, kind: .vod, streamID: "zzz")
        ])!)
    }

    private func key(_ group: String) -> HiddenGroupKey { HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: group) }

    func order(
        capture: TitleListCapture? = nil, mark: Set<HiddenGroupKey>? = nil, identities: [TopShelfDeepLink: TitleListIdentity] = [:]
    ) -> TopShelfStageMapping.Order {
        TopShelfStageMapping.Order(
            continueCards: [card("a")], discoverCards: [card("x"), card("y")], identities: identities, capture: capture,
            hiddenMark: mark,
            basis: TopShelfStageBasis(continueCards: [card("b1")], discoverCards: [card("b2")])
        )
    }

    /// Ein Lauf mit zählbaren Händen. Die Haken `duringImages` und `duringProof` laufen mitten im jeweiligen Wartepunkt.
    @MainActor
    final class Rig {
        var captureNow: TitleListCapture?
        var markNow: Set<HiddenGroupKey>?
        var locks: ContentLockSnapshot = .off
        var cancelled = false
        var duringImages: (() -> Void)?
        var duringProof: (() -> Void)?
        /// Hält den Lauf mitten im Bildabruf an (asynchroner Wartepunkt).
        var imageGate: (() async -> Void)?
        /// Wahr: die eingebaute Abbruchprüfung von `Hands` (Abbruch und Laufmarke) statt des Zählers `cancelled`.
        var usesBuiltInCancellation = false
        /// Läuft beim Lesen des Sperrstands: nach der ersten und vor der zweiten Prüfstelle.
        var duringLocks: (() -> Void)?
        private(set) var proofCalls = 0
        private(set) var captureReads = 0
        private(set) var markReads = 0
        private(set) var requested: [[TopShelfDeepLink]] = []
        let file: TopShelfImageFile

        init(file: TopShelfImageFile, captureNow: TitleListCapture?, markNow: Set<HiddenGroupKey>?) {
            self.file = file
            self.captureNow = captureNow
            self.markNow = markNow
        }

        var hands: TopShelfStageMapping.Hands {
            var hands = TopShelfStageMapping.Hands(
                ensureImages: { [self] requests in
                    requested.append(requests.map(\.link))
                    duringImages?()
                    await imageGate?()
                    return Dictionary(uniqueKeysWithValues: requests.map { ($0.link, file) })
                },
                captureNow: { [self] in
                    captureReads += 1
                    return captureNow
                },
                markNow: { [self] in
                    markReads += 1
                    return markNow
                },
                locksNow: { [self] in
                    duringLocks?()
                    return locks
                },
                prove: { [self] _, _, ids, _ in
                    await MainActor.run {
                        proofCalls += 1
                        duringProof?()
                    }
                    return Set(ids)
                }
            )
            if !usesBuiltInCancellation { hands.isCancelled = { [self] in cancelled } }
            return hands
        }
    }

    func run(_ order: TopShelfStageMapping.Order, _ rig: Rig) async -> TopShelfStageMapping.LockOutcome {
        await TopShelfStageMapping.settle(order: order, policy: policy, now: now, hands: rig.hands)
    }

    func titles(_ outcome: TopShelfStageMapping.LockOutcome) -> [String] {
        if case let .write(file) = outcome { return file.entries.map(\.link.streamID) }
        return []
    }

    // MARK: - Grundlauf

    /// Ohne Betriebsart (kein Erfassungs-Auftrag) gilt der heutige Ablauf: Bilder, Datei, Nachweis, Schreiben.
    @Test func aPlainOrderWritesTheShownCards() async {
        let rig = Rig(file: imageFile, captureNow: nil, markNow: nil)
        let outcome = await run(order(), rig)
        #expect(titles(outcome) == ["a", "x", "y"])
        #expect(rig.proofCalls == 0, "ohne greifende Sperre kein Nachweis (wie heute)")
        // Ohne Betriebsart wird weder Erfassung noch Marke frisch gelesen (wörtlich der heutige Ablauf).
        #expect(rig.captureReads == 0)
        #expect(rig.markReads == 0)
    }

    /// Gleiche Erfassung und Marke: Der Auftrag wird geschrieben; der Nachweis läuft unter dem Sperrstand von jetzt.
    @Test func theSameCaptureAndMarkWrite() async {
        let rig = Rig(file: imageFile, captureNow: capture(), markNow: [key("A")])
        #expect(titles(await run(order(capture: capture(), mark: [key("A")]), rig)) == ["a", "x", "y"])
    }

    /// Die Titel-Identität des Auftrags geht in die Bildanfragen: Zwei Karten desselben Titels ergeben eine Kachel.
    /// Rot, wenn `settle` die Identitäten nicht an `imageRequests` gibt.
    @Test func theOrdersIdentitiesReachTheImageRequests() async {
        let title = TitleListIdentity(sourceID: source, kind: .vod, titleKey: "t:1")!
        let rig = Rig(file: imageFile, captureNow: capture(), markNow: [])
        let outcome = await run(order(capture: capture(), mark: [], identities: [link("x"): title, link("y"): title]), rig)
        #expect(titles(outcome) == ["a", "x"])
    }

    // MARK: - TS5, TS6

    /// TS5 (K9): Wieder-Sperren **während der Bildbeschaffung**: Dieser Lauf schreibt nichts, und der Nachweis läuft gar nicht
    /// erst. Rot, wenn nach den Bildern nicht geprüft wird.
    @Test func ts5RelockingDuringTheImagesWritesNothingAndSkipsTheProof() async {
        let rig = Rig(file: imageFile, captureNow: capture(), markNow: [])
        rig.locks = enforcing
        rig.duringImages = { rig.captureNow = capture(lock: 1) }
        let outcome = await run(order(capture: capture(), mark: []), rig)
        #expect(outcome == .skip)
        #expect(rig.proofCalls == 0)
    }

    /// TS6: Die Erfassung wechselt **während des Nachweises**: nichts geschrieben. Rot, wenn die zweite Prüfung fehlt.
    @Test func ts6ACaptureChangeDuringTheProofWritesNothing() async {
        let rig = Rig(file: imageFile, captureNow: capture(), markNow: [])
        rig.locks = enforcing
        rig.duringProof = { rig.captureNow = capture(lock: 1) }
        let outcome = await run(order(capture: capture(), mark: []), rig)
        #expect(outcome == .skip)
        #expect(rig.proofCalls >= 1)
    }

    /// Die Ausblendungsmarke wechselt während der Bilder: nichts geschrieben, kein Nachweis. Rot, wenn die Marke nicht
    /// verglichen wird.
    @Test func aMarkChangeDuringTheImagesWritesNothing() async {
        let rig = Rig(file: imageFile, captureNow: capture(), markNow: [key("A")])
        rig.locks = enforcing
        rig.duringImages = { rig.markNow = [key("A"), key("B")] }
        #expect(await run(order(capture: capture(), mark: [key("A")]), rig) == .skip)
        #expect(rig.proofCalls == 0, "kein Nachweis für einen überholten Lauf")
    }

    /// Die Marke wird **mitten im Lauf** unlesbar (nach den Bildern): Anders als am Anfang kein Rückfall, sondern nichts
    /// geschrieben (`.skip`), kein Nachweis. Rot, wenn `mayWrite` die unlesbare Marke durchlässt.
    @Test func anUnreadableMarkMidRunWritesNothing() async {
        let rig = Rig(file: imageFile, captureNow: capture(), markNow: [key("A")])
        rig.locks = enforcing
        rig.duringImages = { rig.markNow = nil }
        #expect(await run(order(capture: capture(), mark: [key("A")]), rig) == .skip)
        #expect(rig.proofCalls == 0)
    }

    /// Die Marke wechselt **während des Nachweises**: zweite Prüfstelle, nichts geschrieben.
    @Test func aMarkChangeDuringTheProofWritesNothing() async {
        let rig = Rig(file: imageFile, captureNow: capture(), markNow: [key("A")])
        rig.locks = enforcing
        rig.duringProof = { rig.markNow = [key("B")] }
        #expect(await run(order(capture: capture(), mark: [key("A")]), rig) == .skip)
        #expect(rig.proofCalls >= 1)
    }

    // MARK: - Alles gesperrt: Bühne leeren

    /// Der Sperrstand wird **während der Bilder** zu „alles gesperrt“: Er wird erst danach gelesen, also leert der Lauf die
    /// Bühne (`.clear`), ohne Nachweis. Rot, wenn `locksNow` vor den Bildern gelesen wird.
    @Test func lockEverythingDuringTheImagesClearsTheStage() async {
        let rig = Rig(file: imageFile, captureNow: capture(), markNow: [])
        rig.duringImages = { rig.locks = .lockEverything }
        #expect(await run(order(capture: capture(), mark: []), rig) == .clear)
        #expect(rig.proofCalls == 0)
    }

    /// Dasselbe mit gleichzeitig geänderter Erfassung während der Bilder: nicht leeren, sondern nichts tun (`.skip`). Rot,
    /// wenn die **erste** Prüfung nach den Bildern fehlt (die zweite Stelle belegt der Test darunter).
    @Test func lockEverythingWithAChangedCaptureSkipsInsteadOfClearing() async {
        let rig = Rig(file: imageFile, captureNow: capture(), markNow: [])
        rig.duringImages = {
            rig.locks = .lockEverything
            rig.captureNow = capture(lock: 1)
        }
        #expect(await run(order(capture: capture(), mark: []), rig) == .skip)
    }

    /// `.lockEverything`, und die Erfassung ändert sich **zwischen** den Prüfstellen (beim Lesen des Sperrstands, nach der
    /// ersten und vor der zweiten): nicht leeren, sondern nichts tun. Belegt die zweite Prüfstelle auf dem `.clear`-Weg
    /// eigenständig. Rot, wenn die zweite Prüfung nach dem Nachweis fehlt.
    @Test func lockEverythingWithACaptureChangeAfterTheFirstCheckSkips() async {
        let rig = Rig(file: imageFile, captureNow: capture(), markNow: [])
        rig.locks = .lockEverything
        rig.duringLocks = { rig.captureNow = capture(lock: 1) }
        #expect(await run(order(capture: capture(), mark: []), rig) == .skip)
    }

    // MARK: - Abbruch

    /// Abbruch **während der Bilder**: keine Veröffentlichung, kein Nachweis. Rot, wenn der Abbruch dort nicht geprüft wird.
    @Test func cancellationDuringTheImagesPublishesNothing() async {
        let rig = Rig(file: imageFile, captureNow: nil, markNow: nil)
        rig.locks = enforcing
        rig.duringImages = { rig.cancelled = true }
        #expect(await run(order(), rig) == .skip)
        #expect(rig.proofCalls == 0)
    }

    /// Abbruch **während des Nachweises**: keine Veröffentlichung. Rot, wenn der Abbruch nach dem Nachweis nicht geprüft wird.
    @Test func cancellationDuringTheProofPublishesNothing() async {
        let rig = Rig(file: imageFile, captureNow: nil, markNow: nil)
        rig.locks = enforcing
        rig.duringProof = { rig.cancelled = true }
        #expect(await run(order(), rig) == .skip)
    }

    // MARK: - Marke nicht lesbar (Nutzerentscheid)

    /// Ist die frische Marke nicht lesbar, gilt der Rückfall ohne Bündelung: Es werden die Basis-Karten veröffentlicht, nicht
    /// der gebündelte Auftrag. Rot, wenn `settle` den Rückfall nicht anwendet.
    @Test func anUnreadableMarkPublishesTheUnbundledBasis() async {
        let rig = Rig(file: imageFile, captureNow: capture(), markNow: nil)
        let outcome = await run(order(capture: capture(), mark: [key("A")]), rig)
        #expect(titles(outcome) == ["b1", "b2"])
    }

    /// Auch im Rückfall wird die Sperre weiter geprüft: Wechselt die Erfassung, schreibt der Lauf nichts.
    @Test func theFallbackStillChecksTheCapture() async {
        let rig = Rig(file: imageFile, captureNow: capture(lock: 1), markNow: nil)
        #expect(await run(order(capture: capture(), mark: [key("A")]), rig) == .skip)
    }
}

/// B-984: Ein Bühnenlauf aus einem ersetzten `restartingTask` schreibt nichts, auch solange SwiftUI ihm den
/// Abbruch noch nicht zugestellt hat. Der Lauf steckt dafür in einem unstrukturierten `Task`: Er erbt die Laufmarke, aber keinen
/// Abbruch, so dass allein die Marke ihn aufhalten kann. Der Auftrag ist ungebündelt (keine Erfassung), also ohne den
/// zusätzlichen Schutz über Erfassung und Marke.
@MainActor
@Suite(.serialized) struct TopShelfReplacedRunHostedTests {
    @MainActor @Observable final class Model {
        var value = 0
        @ObservationIgnored var startedValues: [Int] = []
        @ObservationIgnored var outcome: TopShelfStageMapping.LockOutcome?
        @ObservationIgnored var gate: CheckedContinuation<Void, Never>?
        @ObservationIgnored var gateEnabled = false
        func openGate() { gate?.resume(); gate = nil }
    }

    private struct RunView: View {
        let model: Model
        let start: @MainActor () async -> TopShelfStageMapping.LockOutcome

        var body: some View {
            let value = model.value
            Color.clear.restartingTask(id: value) {
                model.startedValues.append(value)
                guard value == 0 else { return }
                let detached = Task { await start() }
                model.outcome = await detached.value
            }
        }
    }

    private let base = TopShelfStageSettleHostedTests()
    private let model = Model()
    private let window: UIWindow

    init() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
    }

    private func show(_ rig: TopShelfStageSettleHostedTests.Rig) {
        let (base, model) = (base, model)
        rig.usesBuiltInCancellation = true
        rig.imageGate = {
            guard model.gateEnabled else { return }
            await withCheckedContinuation { model.gate = $0 }
        }
        window.rootViewController = UIHostingController(rootView: RunView(model: model) { await base.run(base.order(), rig) })
        window.makeKeyAndVisible()
    }

    private func tearDown() {
        model.openGate()
        window.isHidden = true
        window.rootViewController = nil
    }

    private func reached(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(2))
        }
        return true
    }

    /// Gegenprobe: Bleibt die Kennung, schreibt der Lauf die gezeigten Karten.
    @Test func aCurrentRunWritesTheStage() async throws {
        defer { tearDown() }
        let rig = TopShelfStageSettleHostedTests.Rig(file: base.imageFile, captureNow: nil, markNow: nil)
        show(rig)
        #expect(try await reached { model.outcome != nil })
        #expect(base.titles(try #require(model.outcome)) == ["a", "x", "y"])
    }

    /// Die Kennung wechselt, während der Lauf im Bildabruf wartet: Er schreibt nichts und leert nichts.
    @Test func aReplacedRunWaitingForImagesPublishesNothing() async throws {
        defer { tearDown() }
        model.gateEnabled = true
        let rig = TopShelfStageSettleHostedTests.Rig(file: base.imageFile, captureNow: nil, markNow: nil)
        show(rig)
        #expect(try await reached { model.gate != nil })
        model.value = 1
        #expect(try await reached { model.startedValues.contains(1) })
        model.openGate()
        #expect(try await reached { model.outcome != nil })
        #expect(model.outcome == .skip, "der ersetzte Lauf hat \(String(describing: model.outcome)) geliefert")
    }
}
