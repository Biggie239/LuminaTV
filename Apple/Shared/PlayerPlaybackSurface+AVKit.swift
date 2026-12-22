import AVKit
import SwiftUI
import IPTVPlayback

/// Die AVKit-Fläche der Wiedergabefläche. Auf Apple TV umschließt sie der Träger der Systemaktionen
/// (`SkipOfferSystemActionsHost`, B-907 PR 4b), auf iOS gibt es ihn nicht.
extension PlayerPlaybackSurface {
    @ViewBuilder
    func avkitSurface(_ avEngine: AVKitPlaybackEngine) -> some View {
        #if os(tvOS)
        // Der Träger steht auf tvOS immer, auch ohne Angebot: So bleibt die Identität der Fläche stabil.
        SkipOfferSystemActionsHost(offer: systemSkipOffer, isPiPActive: isPiPActive) { wiring in
            avkitRepresentable(avEngine, systemActions: wiring)
        }
        #else
        avkitRepresentable(avEngine, systemActions: nil)
        #endif
    }

    private func avkitRepresentable(
        _ avEngine: AVKitPlaybackEngine, systemActions: SkipOfferSystemWiring?
    ) -> some View {
        AVPlayerViewControllerRepresentable(
            engine: avEngine,
            item: item,
            source: source,
            autoplayQueue: autoplayQueue,
            downloadLease: downloadLease,
            holder: holder,
            existingController: existingController,
            videoGravity: videoGravity,
            systemActions: systemActions,
            onPiPActiveChange: { active in
                Self.applyAVKitPiPChange(
                    active: active, current: isPiPActive,
                    resetBar: { systemActions?.resetBar() },
                    onPiPChange: onPiPChange,
                    setState: { isPiPActive = $0 }
                )
            },
            onFitFillToggle: onFitFillToggle,
            onSwipeDismiss: onSwipeDismiss
        )
        .ignoresSafeArea()
    }

    /// **Der produktive PiP-Übergang von AVKit:** setzt Leistenzustand und Film-Angebot synchron zurück,
    /// noch bevor der SwiftUI-Zustand `isPiPActive` geschrieben wird.
    static func applyAVKitPiPChange(
        active: Bool, current: Bool,
        resetBar: () -> Void,
        onPiPChange: (Bool) -> Void,
        setState: (Bool) -> Void
    ) {
        if active != current {
            resetBar()
            onPiPChange(active)
        }
        setState(active)
    }
}
