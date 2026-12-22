import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
extension StageSeriesPlayHostedTests {
    // MARK: - Koordinator: Auftrag, Entwertung, Schreibstellen

    /// Ein Prüfstand für Aufträge: zählt Übernahmen und die gerade gehaltenen Rotationssperren je Besitzer.
    @MainActor final class Rig {
        let coordinator = StageSeriesPlayCoordinator()
        var adopted: [StageSeriesPlayCoordinator.Outcome] = []
        var held: Set<UUID> = []
        var discarded = 0
        var permitted = true

        var callbacks: StageSeriesPlayCoordinator.Callbacks {
            StageSeriesPlayCoordinator.Callbacks(
                permits: { [self] _ in permitted },
                hold: { [self] owner, on in if on { held.insert(owner) } else { held.remove(owner) } },
                discardChoice: { [self] in discarded += 1 },
                adopt: { [self] in adopted.append($0) }
            )
        }

        func capture(_ slide: String = "a") -> StageSeriesPlayCapture {
            StageSeriesPlayCapture(slideID: slide, sourceID: Fixtures.sourceID, lockEpoch: .off)
        }

        @discardableResult
        func start(
            _ slide: String = "a", _ dependencies: StageSeriesPlayCoordinator.Dependencies = Fixtures.dependencies()
        ) -> Bool {
            coordinator.start(
                Fixtures.xtreamRequest, capture: capture(slide), dependencies: dependencies, callbacks: callbacks
            )
        }

        func settle(_ timeout: Int = 300) async throws {
            for _ in 0..<timeout where coordinator.isResolving && adopted.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    func blocked() -> (StageSeriesPlayProbeBox, StageSeriesPlayCoordinator.Dependencies) {
        let box = StageSeriesPlayProbeBox()
        box.close()
        return (box, Fixtures.dependencies(box: box))
    }

    @Test func aSecondTapDuringResolutionDoesNothingAndTheHoldIsBalanced() async throws {
        let rig = Rig()
        let (box, dependencies) = blocked()
        #expect(rig.start("a", dependencies))
        #expect(!rig.start("a", dependencies), "Doppeltipp startet nicht zweimal")
        #expect(rig.held.count == 1)
        box.open()
        try await rig.settle()
        #expect(rig.adopted.count == 1 && rig.held.isEmpty && rig.coordinator.lastEnd == .adopted)
        #expect(!rig.coordinator.isResolving)
        #expect(rig.start("a"), "nach dem Ende ist ein neuer Tipp wieder möglich")
    }

    @Test func cancelEndsTheOrderAtOnceAndReleasesItsRotationHoldBeforeTheLoaderReturns() async throws {
        let rig = Rig()
        let (box, dependencies) = blocked()
        rig.start("a", dependencies)
        rig.coordinator.cancel()
        #expect(rig.held.isEmpty && !rig.coordinator.isResolving && rig.coordinator.lastEnd == .cancelled, "sofort frei")
        box.open()
        try await Task.sleep(for: .milliseconds(150))
        #expect(rig.adopted.isEmpty, "abgebrochen: weder Player noch Detail")
    }

    @Test func aNoLongerPermittedContextDropsPlayerAndDetailAlike() async throws {
        for dependencies in [Fixtures.dependencies(), Fixtures.dependencies(list: nil)] {
            let rig = Rig()
            rig.permitted = false
            rig.start("a", dependencies)
            try await rig.settle(60)
            #expect(rig.adopted.isEmpty && rig.held.isEmpty && rig.coordinator.lastEnd == .dropped)
        }
    }

    @Test func aTapOnAnotherSlideReplacesTheOldOrderAndALateReturnKeepsTheNewHold() async throws {
        let rig = Rig()
        let (oldBox, oldDependencies) = blocked()
        let (newBox, newDependencies) = blocked()
        rig.start("a", oldDependencies)
        let oldOwner = try #require(rig.held.first)
        rig.start("b", newDependencies)
        #expect(rig.coordinator.lastEnd == .replaced && !rig.held.contains(oldOwner) && rig.held.count == 1, "alter frei, neuer gehalten")
        oldBox.open()
        try await Task.sleep(for: .milliseconds(150))
        #expect(rig.adopted.isEmpty && rig.held.count == 1, "Rücklauf des alten Auftrags: nichts übernommen, neue Sperre bleibt")
        newBox.open()
        try await rig.settle()
        #expect(rig.adopted.count == 1 && rig.held.isEmpty)
    }

    @Test func showingAnotherSlideEndsTheOrderButTheSameSlideDoesNot() async throws {
        let rig = Rig()
        let (box, dependencies) = blocked()
        rig.start("a", dependencies)
        rig.coordinator.slideShown("a")
        #expect(rig.coordinator.isResolving)
        rig.coordinator.slideShown("b")
        #expect(!rig.coordinator.isResolving && rig.held.isEmpty)
        box.open()
        try await Task.sleep(for: .milliseconds(150))
        #expect(rig.adopted.isEmpty)
    }

    @Test func aToBToAKeepsTheOldOrderInvalid() async throws {
        let rig = Rig()
        let (oldBox, oldDependencies) = blocked()
        rig.start("a", oldDependencies)
        rig.coordinator.slideShown("b")
        rig.coordinator.slideShown("a")
        let (newBox, newDependencies) = blocked()
        rig.start("a", newDependencies)
        oldBox.open()
        try await Task.sleep(for: .milliseconds(150))
        #expect(rig.adopted.isEmpty && rig.held.count == 1, "Identität statt Folie/Quelle: der alte Auftrag bleibt tot")
        newBox.open()
        try await rig.settle()
        #expect(rig.adopted.count == 1)
    }

    @Test func theTimeLimitReturnsTheDetailAndFreesTheRotationBeforeTheLoaderReturns() async throws {
        let rig = Rig()
        let latch = StageSeriesPlayProbeBox()
        latch.close()
        let source = SourceSnapshot(copying: Source(kind: .xtream, displayName: "X", credentialRef: UUID()))
        let request = StageSeriesPlayCoordinator.Request(series: Fixtures.xtreamRequest.series, sourceID: Fixtures.sourceID, source: source)
        // Ein Lader, der Abbruch ignoriert und erst nach der zweiten Freigabe zurückkehrt.
        let dependencies = Fixtures.dependencies(
            list: nil, loadList: { await latch.pass(); return Fixtures.info() }, timeout: .milliseconds(80)
        )
        _ = rig.coordinator.start(request, capture: rig.capture(), dependencies: dependencies, callbacks: rig.callbacks)
        try await rig.settle(100)
        #expect(rig.adopted == [.openDetail], "Detail-Rückfall nach dem Zeitdeckel: \(rig.adopted)")
        #expect(rig.held.isEmpty, "Rotation frei, obwohl der Lader noch hängt")
        latch.open()
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.adopted == [.openDetail], "der späte Rücklauf präsentiert nichts")
    }

    @Test func cancellingWhileTheStoredListIsReadNeverCallsTheNetworkLoader() async throws {
        let rig = Rig()
        let cacheBox = StageSeriesPlayProbeBox()
        cacheBox.close()
        let loadBox = StageSeriesPlayProbeBox()
        let source = SourceSnapshot(copying: Source(kind: .xtream, displayName: "X", credentialRef: UUID()))
        let request = StageSeriesPlayCoordinator.Request(series: Fixtures.xtreamRequest.series, sourceID: Fixtures.sourceID, source: source)
        // Fehltreffer im Speicher, aber erst nach dem Abbruch.
        let dependencies = Fixtures.dependencies(list: nil, loadList: { Fixtures.info() }, box: loadBox, cacheBox: cacheBox)
        _ = rig.coordinator.start(request, capture: rig.capture(), dependencies: dependencies, callbacks: rig.callbacks)
        rig.coordinator.cancel()
        cacheBox.open()
        try await Task.sleep(for: .milliseconds(250))
        #expect(loadBox.loadCount == 0, "der Netzlader wurde trotz Abbruch gestartet")
        #expect(rig.adopted.isEmpty && rig.held.isEmpty)
        // Ein schon abgebrochener Aufrufer startet den Lader ebenso wenig.
        let task = Task { await StageSeriesPlayCoordinator.outcome(for: request, dependencies: dependencies) }
        task.cancel()
        _ = await task.value
        try await Task.sleep(for: .milliseconds(100))
        #expect(loadBox.loadCount == 0)
    }

    @Test func anOpenStartChoiceKeepsTheOrderAndTheHoldUntilItsAnswer() async throws {
        let rig = Rig()
        let progress = ["102": Fixtures.snapshot("102", position: 400)]
        rig.start("a", Fixtures.dependencies(progress: progress))
        try await rig.settle()
        let id = try #require(rig.adopted.compactMap { if case .play(let t) = $0 { t.item.id } else { nil } }.first)
        #expect(rig.coordinator.isResolving && rig.held.count == 1, "Auftrag und Sperre bleiben bis zur Antwort")
        #expect(rig.coordinator.settleChoice(targetID: "fremd", permits: { _ in true }) == nil, "fremdes Ziel (Weiterschauen): unberührt")
        #expect(rig.coordinator.isResolving)
        #expect(rig.coordinator.settleChoice(targetID: id, permits: { _ in false }) == false, "Kontext gilt nicht mehr: kein Start")
        #expect(!rig.coordinator.isResolving && rig.held.isEmpty && rig.discarded == 0)
    }

    @Test func closingTheStartChoiceEndsTheOrderDiscardsTheTargetAndAllowsANewTap() async throws {
        let rig = Rig()
        let progress = ["102": Fixtures.snapshot("102", position: 400)]
        rig.start("a", Fixtures.dependencies(progress: progress))
        try await rig.settle()
        rig.coordinator.choiceClosed()
        #expect(!rig.coordinator.isResolving && rig.held.isEmpty && rig.discarded == 1 && rig.coordinator.lastEnd == .dialogClosed)
        rig.adopted = []
        #expect(rig.start("a", Fixtures.dependencies(progress: progress)), "erneuter Tipp funktioniert")
        try await rig.settle()
        #expect(rig.adopted.count == 1)
    }
}
#endif
