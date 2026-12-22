import SwiftUI
import Testing
import UIKit
@testable import IPTVPlayer_iOS
@testable import IPTVSync

#if DEBUG
// MARK: - `restartingTask(id:)` (B-984)

@MainActor @Observable private final class RestartModel {
    var value = 0
    var isShown = true
    /// Wenn gesetzt: Der Lauf mit diesem Wert wartet nach dem Start auf `openGate()` (ohne auf einen Abbruch zu reagieren).
    @ObservationIgnored var gatedValue: Int?
    /// Die Kennung, die die Ansicht beim Zeichnen übergab, je Start in Reihenfolge.
    @ObservationIgnored var started: [Int] = []
    @ObservationIgnored var runs: [Int: RestartingTaskRun] = [:]
    /// Starts, bei denen ein älterer Lauf noch als aktuell galt.
    @ObservationIgnored var startsWithACurrentPredecessor: [Int] = []
    @ObservationIgnored var cancelled: [Int] = []
    /// Was der Lauf mit dem gesperrten Wert nach dem Tor über sich wusste.
    @ObservationIgnored var gatedRunWasCurrentAfterTheGate: Bool?
    @ObservationIgnored private var gate: CheckedContinuation<Void, Never>?

    func waitAtGate() async { await withCheckedContinuation { gate = $0 } }
    var isWaitingAtGate: Bool { gate != nil }
    func openGate() { gate?.resume(); gate = nil }

    private struct Failure: Error {}

    /// Eine gescheiterte Basislesung, deren Schlüssel, Epoche und Marke zu jetzt passen: Ein aktueller Lauf bekommt `.baseFailed`, ein
    /// abgebrochener oder überholter `.cancelled`.
    static func settleProbe() -> TitleFavoriteSettle.Outcome<Bool> {
        TitleFavoriteSettle.settleBase(
            .failure(Failure()), runKey: 1, runEpoch: .off, now: .init(key: { 1 }, lockEpoch: { .off }, mark: { [] }), map: { _ in true }
        )
    }
}

private struct RestartView: View {
    let model: RestartModel

    var body: some View {
        // Beim Zeichnen gelesen: So protokolliert jeder Lauf die Kennung seiner eigenen Identität, nicht den Stand beim Start.
        let value = model.value
        if model.isShown {
            Color.clear.restartingTask(id: value) {
                guard let run = RestartingTaskRun.current else { return }
                if model.runs.values.contains(where: \.isCurrent) { model.startsWithACurrentPredecessor.append(value) }
                model.runs[value] = run
                model.started.append(value)
                if model.gatedValue == value {
                    await model.waitAtGate()
                    model.gatedRunWasCurrentAfterTheGate = RestartingTaskRun.isCurrentRun
                }
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { model.cancelled.append(value) }
            }
        }
    }
}

/// B-991: Ein Inhalt, der zwischen zwei Zweigen wechselt, und eine Aufgabe, die diesen Wechsel selbst auslöst (Laden ↔ Liste, wie die
/// Sendergruppe auf dem Apple TV).
@MainActor @Observable private final class BranchModel {
    var isLoading = true
    @ObservationIgnored var starts = 0
    @ObservationIgnored var cancels = 0
    /// Wenn gesetzt: Der Lauf schaltet nicht selbst um, sondern wartet (der Zweig wechselt von außen).
    @ObservationIgnored var waits = false
    var isShown = true

    func load() async {
        starts += 1
        if waits {
            do { try await Task.sleep(for: .seconds(60)) } catch { cancels += 1 }
            return
        }
        isLoading = true
        try? await Task.sleep(for: .milliseconds(20))
        isLoading = false
    }
}

private enum BranchShape: CaseIterable { case bare, grouped, inset, framed }

private struct BranchView: View {
    let model: BranchModel
    let shape: BranchShape

    @ViewBuilder private var content: some View {
        if model.isLoading { ProgressView() } else { ScrollView { Text(verbatim: "Liste") } }
    }

    var body: some View {
        if model.isShown { shaped }
    }

    @ViewBuilder private var shaped: some View {
        switch shape {
        case .bare: content.restartingTask(id: 0) { await model.load() }
        case .grouped: Group { content }.restartingTask(id: 0) { await model.load() }
        case .inset: content.safeAreaInset(edge: .top) { Text(verbatim: "Kopf") }.restartingTask(id: 0) { await model.load() }
        case .framed: content.frame(maxWidth: .infinity, maxHeight: .infinity).restartingTask(id: 0) { await model.load() }
        }
    }
}

/// Die Zusagen von `restartingTask(id:)`: jeder Wechsel startet, beim Start eines Laufs ist kein älterer mehr aktuell, der alte
/// Lauf wird abgebrochen, und das Verschwinden beendet alles.
@MainActor
@Suite(.serialized) struct RestartingTaskHostedTests {
    private let model = RestartModel()
    private let window: UIWindow

    init() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: RestartView(model: model))
        window.makeKeyAndVisible()
    }

    private func tearDown() {
        model.openGate()
        window.isHidden = true
        window.rootViewController = nil
    }

    /// Wartet auf eine Bedingung; die Grenze ist nur die Notbremse.
    private func reached(within limit: Duration = .seconds(5), _ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(2))
        }
        return true
    }

    @Test(arguments: [1, 3, 10]) func everyChangeInOneFrameEndsAtTheLastValue(changes: Int) async throws {
        defer { tearDown() }
        #expect(try await reached { model.started == [0] })
        for _ in 0..<changes {
            model.value += 1
            await Task.yield()
        }
        #expect(try await reached { model.started.last == changes }, "gestartet: \(model.started)")
        #expect(model.startsWithACurrentPredecessor.isEmpty, "beim Start galt ein älterer Lauf noch: \(model.startsWithACurrentPredecessor)")
        #expect(model.runs.values.filter(\.isCurrent).count == 1, "genau ein Lauf ist aktuell")
        // Als Menge: SwiftUI bricht die in einem Bild entfernten Identitäten gemeinsam ab, in welcher Reihenfolge sie aufwachen, ist offen.
        #expect(
            try await reached { model.cancelled.sorted() == model.started.dropLast().sorted() },
            "nur der letzte Lauf lebt; gestartet \(model.started), abgebrochen \(model.cancelled)"
        )
    }

    /// Der alte Lauf wartet mitten in seiner Arbeit, die Kennung wechselt. Er gilt sofort nicht mehr als aktuell,
    /// auch bevor er weiterläuft, und erfährt das beim Weiterlaufen, unabhängig davon, wann SwiftUI den Abbruch zustellt.
    @Test func aRunWaitingWhileTheKeyChangesIsNoLongerCurrentWhenItResumes() async throws {
        defer { tearDown() }
        model.gatedValue = 0
        #expect(try await reached { model.isWaitingAtGate })
        let first = try #require(model.runs[0])
        model.value = 1
        #expect(try await reached { model.started == [0, 1] })
        #expect(!first.isCurrent, "der wartende Lauf gilt nach dem Wechsel nicht mehr")
        #expect(model.startsWithACurrentPredecessor.isEmpty)
        model.openGate()
        #expect(try await reached { model.gatedRunWasCurrentAfterTheGate != nil })
        #expect(model.gatedRunWasCurrentAfterTheGate == false)
    }

    /// B-985: Die Übernahme der Gruppenlesung (`TitleFavoriteSettle`, Favoriten-Tab, Raster-Sterne, Kategorie-Zähler) behandelt einen
    /// überholten Lauf wie einen abgebrochenen, auch ohne zugestellten Abbruch: Die Prüfung läuft hier in der (nicht abgebrochenen) Aufgabe
    /// des Tests unter der Marke des überholten Laufs. Gegenproben: ohne Marke und unter der Marke des aktuellen Laufs ein gewöhnlicher
    /// Fehlschlag. Rot: `RestartingTaskRun.isCurrentRun` aus der Abbruchprüfung von `TitleFavoriteSettle` nehmen.
    @Test func anOvertakenRunSettlesAsCancelled() async throws {
        defer { tearDown() }
        #expect(try await reached { model.started == [0] })
        model.value = 1
        #expect(try await reached { model.started == [0, 1] })
        let overtaken = try #require(model.runs[0]), current = try #require(model.runs[1])
        #expect(!Task.isCancelled)
        #expect(RestartModel.settleProbe() == .discard(.baseFailed), "ohne Lauf")
        #expect(RestartingTaskRun.$current.withValue(current) { RestartModel.settleProbe() } == .discard(.baseFailed), "aktueller Lauf")
        #expect(RestartingTaskRun.$current.withValue(overtaken) { RestartModel.settleProbe() } == .discard(.cancelled), "überholter Lauf")
    }

    /// Ein animierter Wechsel: Beim Start des Nachfolgers ist der Vorgänger nicht mehr aktuell, und er wird abgebrochen, ohne das Ende der
    /// Animation (30 s) abzuwarten.
    @Test func anAnimatedChangeEndsTheOldRunAtOnce() async throws {
        defer { tearDown() }
        #expect(try await reached { model.started == [0] })
        withAnimation(.linear(duration: 30)) { model.value = 1 }
        #expect(try await reached { model.started == [0, 1] })
        #expect(model.startsWithACurrentPredecessor.isEmpty)
        #expect(try await reached(within: .seconds(2)) { model.cancelled == [0] })
    }

    /// B-991: Schaltet die Aufgabe den Zweig ihres eigenen Inhalts um, startet sie davon nicht neu.
    @Test(arguments: BranchShape.allCases) private func aBranchChangeOfTheContentIsNoRestart(shape: BranchShape) async throws {
        defer { tearDown() }
        let branch = BranchModel()
        window.rootViewController = UIHostingController(rootView: BranchView(model: branch, shape: shape))
        #expect(try await reached { branch.starts > 0 && !branch.isLoading })
        try await Task.sleep(for: .milliseconds(600))
        #expect(branch.starts == 1, "\(shape): \(branch.starts) Starts")
        #expect(!branch.isLoading)
    }

    /// B-991: Wechselt der Zweig von außen, während der Lauf wartet, läuft genau dieser Lauf weiter; erst das
    /// Verschwinden der ganzen Ansicht bricht ihn ab.
    @Test(arguments: BranchShape.allCases) private func aBranchChangeDoesNotCancelTheWaitingRun(shape: BranchShape) async throws {
        defer { tearDown() }
        let branch = BranchModel()
        branch.waits = true
        window.rootViewController = UIHostingController(rootView: BranchView(model: branch, shape: shape))
        #expect(try await reached { branch.starts == 1 })
        for _ in 0..<6 {
            branch.isLoading.toggle()
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(branch.starts == 1 && branch.cancels == 0, "\(shape): \(branch.starts) Starts, \(branch.cancels) Abbrüche")
        branch.isShown = false
        #expect(try await reached { branch.cancels == 1 }, "\(shape): das Verschwinden bricht ab")
    }

    /// B-991: Ein verspätetes Startsignal einer überholten Kennung lässt den gültigen Lauf unberührt.
    @Test func aLateSignalOfAnOvertakenKeyChangesNothing() async throws {
        defer { tearDown() }
        let runner = RestartingTaskRunner()
        var runs: [String: RestartingTaskRun] = [:], cancelled: [String] = []
        func action(_ name: String) -> @MainActor () async -> Void {
            {
                runs[name] = RestartingTaskRun.current
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { cancelled.append(name) }
            }
        }
        let first = runner.draw()
        runner.start(first, priority: .userInitiated, action: action("A"))
        let second = runner.draw()
        runner.start(second, priority: .userInitiated, action: action("B"))
        #expect(try await reached { cancelled == ["A"] })
        runner.start(first, priority: .userInitiated, action: action("A verspätet"))
        runner.start(second, priority: .userInitiated, action: action("B wiederholt"))
        try await Task.sleep(for: .milliseconds(50))
        #expect(runs.keys.sorted() == ["A", "B"] && cancelled == ["A"])
        #expect(runs["B"]?.isCurrent == true && runs["A"]?.isCurrent == false)
        runner.stop()
    }

    /// B-991: Ein gestoppter Lauf, der nicht auf den Abbruch reagiert, gilt ab dem Stopp nicht mehr als aktuell, auch nicht
    /// nach dem Wiedererscheinen mit derselben Kennung.
    @Test func aStoppedRunLosesItsMarkForGood() async throws {
        defer { tearDown() }
        let runner = RestartingTaskRunner(), gate = RestartModel()
        var runs: [RestartingTaskRun] = [], wasCurrentAfterTheGate: Bool?
        let key = runner.draw()
        runner.start(key, priority: .userInitiated) {
            if let run = RestartingTaskRun.current { runs.append(run) }
            await gate.waitAtGate()
            wasCurrentAfterTheGate = RestartingTaskRun.isCurrentRun
        }
        #expect(try await reached { gate.isWaitingAtGate })
        runner.stop()
        #expect(runs.first?.isCurrent == false, "ab dem Stopp")
        runner.start(key, priority: .userInitiated) { if let run = RestartingTaskRun.current { runs.append(run) } }
        #expect(runs.count == 2 && runs.last?.isCurrent == true && runs.first?.isCurrent == false)
        gate.openGate()
        #expect(try await reached { wasCurrentAfterTheGate != nil })
        #expect(wasCurrentAfterTheGate == false)
    }

    @Test func disappearingCancelsAndReappearingStartsAgain() async throws {
        defer { tearDown() }
        #expect(try await reached { model.started == [0] })
        model.isShown = false
        #expect(try await reached { model.cancelled == [0] })
        model.isShown = true
        #expect(try await reached { model.started == [0, 0] })
    }
}
#endif
