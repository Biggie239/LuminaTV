import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-710: Das Abräumen der Bildstufe. Nach Ablauf der Frist läuft die Vorwärmung unter
/// `imagePrefetchTask` weiter — jeder Neustart und jeder Abbruch muss **beide** Griffe treffen.
/// Genau das war zuvor auf zwei Neustartpfade verteilt und dort unvollständig.
///
/// Hosted, weil der Koordinator im App-Ziel lebt. Geprüft wird die Methode, über die seit dem
/// Fix jeder Abbruch- und Neustartweg läuft; keine andere Stelle räumt die Griffe noch einzeln.
@Suite @MainActor struct SourceSwitchImageStageHostedTests {
    /// Läuft, bis jemand sie abbricht — steht für eine Vorwärmung, die den Fristablauf überlebt.
    private func makeRunningTask() -> Task<Void, Never> {
        Task { try? await Task.sleep(for: .seconds(30)) }
    }

    @Test func cancelsBothHandlesAndClearsThem() async {
        let coordinator = SourceSwitchCoordinator.shared
        let visible = makeRunningTask()
        let prefetch = makeRunningTask()
        coordinator.imageTask = visible
        coordinator.imagePrefetchTask = prefetch

        coordinator.cancelImageStage()

        #expect(visible.isCancelled)
        #expect(prefetch.isCancelled)
        #expect(coordinator.imageTask == nil)
        #expect(coordinator.imagePrefetchTask == nil)
        await visible.value
        await prefetch.value
    }

    /// Der Nachlauf allein — der Fall nach Fristablauf, in dem die sichtbare Stufe schon
    /// zurückgekehrt ist und nur noch die Vorwärmung läuft.
    @Test func cancelsTheRemainingPrefetchAfterTheDeadline() async {
        let coordinator = SourceSwitchCoordinator.shared
        let prefetch = makeRunningTask()
        coordinator.imageTask = nil
        coordinator.imagePrefetchTask = prefetch

        coordinator.cancelImageStage()

        #expect(prefetch.isCancelled)
        #expect(coordinator.imagePrefetchTask == nil)
        await prefetch.value
    }

    // MARK: - B-877 §3.3: Quellenwechsel ohne Startseite

    /// **Der Kernfall von B-877.** Ist der Start ausgeblendet, entsteht keine `HomeContent` und
    /// meldet nie die Bereitschaft; die Bereitschaftsrunde hat keine Frist, das Vollbild stünde für
    /// immer. Hier meldet die Szene ersatzweise, genau wie `AppRootView` es über
    /// `HeadlessHomeReadiness` tut — ohne Bilder. Der Wechsel muss bis zum Abschluss laufen und die
    /// Zielquelle festschreiben.
    ///
    /// **Grenze:** Die View (`.task(id:)` in `AppRootView+HeadlessHome`) wird nicht gehostet; geprüft
    /// ist die Kette Regel → `homeDidPrepare` → Bildstufe → Abschluss am echten Koordinator.
    @Test func switchCompletesWhenTheSceneReportsWithoutHomeAndWithoutImages() async throws {
        let coordinator = SourceSwitchCoordinator.shared
        coordinator.cancelPreparationWork()
        _ = coordinator.finishSwitch(targetID: UUID())
        let defaults = UserDefaults.standard
        let previousStored = defaults.object(forKey: ActiveSourceStore.defaultsKey)
        let sceneID = UUID()
        // Der App-Host kann eigene Szenen im geteilten Koordinator führen, die hier nie melden —
        // die Runde soll ausschließlich an der Szene dieses Tests hängen.
        let hostRegistry = coordinator.sceneReadinessRegistry
        coordinator.sceneReadinessRegistry = SourceSwitchSceneReadinessRegistry()
        defer {
            coordinator.cancelPreparationWork()
            _ = coordinator.finishSwitch(targetID: UUID())
            coordinator.removeWindowProfile(id: sceneID)
            coordinator.sceneReadinessRegistry = hostRegistry
            if let previousStored {
                defaults.set(previousStored, forKey: ActiveSourceStore.defaultsKey)
            } else {
                defaults.removeObject(forKey: ActiveSourceStore.defaultsKey)
            }
        }

        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = Source(kind: .xtream, displayName: "Ziel ohne Start")
        container.mainContext.insert(source)
        try container.mainContext.save()
        let target = SourceSnapshot(copying: source)

        coordinator.updateWindowProfile(id: sceneID, width: 400, height: 800, displayScale: 2)
        coordinator.setWindowActive(id: sceneID, isActive: true)
        let completionBefore = coordinator.completionGeneration
        coordinator.request(authorization: .system(.activeSourceReconciliation), target: target, committedSourceID: UUID(), container: container)
        #expect(coordinator.isPreparing)

        let sourceID = try #require(HeadlessHomeReadiness.sourceIDToReport(
            phase: coordinator.state.phase,
            targetID: coordinator.state.targetSourceID,
            previousID: coordinator.state.previousSourceID,
            homeVisible: false
        ))
        #expect(sourceID == target.id)
        coordinator.homeDidPrepare(
            sceneID: sceneID, generation: coordinator.preparationGeneration,
            sourceID: sourceID, artwork: []
        )

        // Höchstens zehn Sekunden: Kategorien lesen und leere Bildstufe laufen asynchron.
        for _ in 0..<200 where coordinator.completionGeneration == completionBefore {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(
            coordinator.completionGeneration == completionBefore + 1,
            "Phase \(coordinator.state.phase), Fehler \(coordinator.errorMessage ?? "-")"
        )
        // **Bewusst keine Aussage über Fehlertext, Zustand oder die gespeicherte aktive Quelle nach
        // dem Abschluss:** Die Abgleich-Aufgabe des App-Hosts kennt die Test-Quelle nicht und
        // schreibt alles davon sofort um. Belegt ist: Der Wechsel kommt ohne Startseite zum Commit.
    }
}
