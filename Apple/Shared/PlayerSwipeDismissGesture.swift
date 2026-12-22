import SwiftUI
import IPTVPlayback

extension View {
    /// B-505: Ein entschlossener Wisch nach unten schließt den Player — nur iOS/iPadOS,
    /// tvOS behält `.onExitCommand`. Die Entscheidung trifft `SwipeDismissDecision`
    /// (gemeinsame Regel mit dem AVKit-Pan im `AVPlayerViewControllerRepresentable`).
    /// `simultaneousGesture` + Mindestdistanz: Tipp/Doppeltipp und Scrubbing bleiben unberührt.
    @ViewBuilder
    func playerSwipeDownToDismiss(_ action: @escaping () -> Void) -> some View {
        #if os(iOS)
        simultaneousGesture(
            DragGesture(minimumDistance: 30)
                .onEnded { value in
                    let shouldDismiss = SwipeDismissDecision.shouldDismiss(
                        translation: CGVector(dx: value.translation.width, dy: value.translation.height),
                        velocity: CGVector(dx: value.velocity.width, dy: value.velocity.height)
                    )
                    if shouldDismiss {
                        action()
                    }
                }
        )
        #else
        self
        #endif
    }

    /// B-562: eine gemeinsame Geste für Schließen und Seitwärts-Zappen.
    @ViewBuilder
    func playerSurfaceGesture(
        allowsZap: Bool,
        onDecision: @escaping (PlayerSurfaceGestureDecision) -> Void
    ) -> some View {
        #if os(iOS)
        simultaneousGesture(
            DragGesture(minimumDistance: 30)
                .onEnded { value in
                    let decision = PlayerSurfaceGestureDecision.decide(
                        translation: CGVector(dx: value.translation.width, dy: value.translation.height),
                        velocity: CGVector(dx: value.velocity.width, dy: value.velocity.height),
                        allowsZap: allowsZap
                    )
                    onDecision(decision)
                }
        )
        #else
        self
        #endif
    }
}

struct ZapAccessibilityActions: ViewModifier {
    let enabled: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content
                .accessibilityAction(named: Text("Vorheriger Sender"), onPrevious)
                .accessibilityAction(named: Text("Nächster Sender"), onNext)
        } else {
            content
        }
    }
}
