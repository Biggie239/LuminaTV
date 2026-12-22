import SwiftUI
import IPTVSync

/// B-877: Was `AppRootView` leistet, solange der Start ausgeblendet ist und es keine Startseite gibt.
///
/// **Bereitschaft des Quellenwechsels (§3.3).** Die Bereitschaftsrunde wartet ohne Frist auf die
/// Meldung einer Startseite (`AppRootView.swift`: „Diese Zeile ist tragend"). Ohne Start-Tab
/// entsteht `HomeContent` nie, also meldet die Szene selbst — für die Zielquelle beim Wechsel, für
/// die bisherige beim Rückweg, jeweils ohne Bilder (`HeadlessHomeReadiness`). Danach klemmt der
/// Router auf den ersten sichtbaren Bereich.
///
/// **Top Shelf (nur tvOS).** Die Bühne wird ausschließlich von der Startseite geschrieben
/// (`publishTopShelfStage`). Ohne Start bliebe sie veraltet; Nutzerentscheid 2026-11-14: leeren,
/// das System zeigt dann das statische Bild.
private struct HeadlessHomeModifier: ViewModifier {
    let coordinator: SourceSwitchCoordinator
    let sceneID: UUID
    let homeVisible: Bool

    /// Neu auswerten, sobald sich Phase, Generation oder Sichtbarkeit ändern.
    private struct ReportKey: Equatable {
        let phase: SourceSwitchState.Phase
        let generation: Int
        let homeVisible: Bool
    }

    func body(content: Content) -> some View {
        content
            // `restartingTask` statt `.task(id:)`: Ging ein Neustart verloren, bliebe die Bereitschaftsrunde ohne Meldung stehen (B-985).
            .restartingTask(id: ReportKey(
                phase: coordinator.state.phase,
                generation: coordinator.preparationGeneration,
                homeVisible: homeVisible
            )) {
                guard let sourceID = HeadlessHomeReadiness.sourceIDToReport(
                    phase: coordinator.state.phase,
                    targetID: coordinator.state.targetSourceID,
                    previousID: coordinator.state.previousSourceID,
                    homeVisible: homeVisible
                ) else { return }
                coordinator.homeDidPrepare(
                    sceneID: sceneID,
                    generation: coordinator.preparationGeneration,
                    sourceID: sourceID,
                    artwork: []
                )
            }
            #if os(tvOS)
            .task(id: homeVisible) {
                guard !homeVisible else { return }
                await TopShelfStagePublisher.publishEmpty()
            }
            #endif
    }
}

extension View {
    func headlessHomeReadiness(
        coordinator: SourceSwitchCoordinator, sceneID: UUID, homeVisible: Bool
    ) -> some View {
        modifier(HeadlessHomeModifier(coordinator: coordinator, sceneID: sceneID, homeVisible: homeVisible))
    }
}
