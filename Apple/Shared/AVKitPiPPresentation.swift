import AVKit
import IPTVPlayback

/// AVKit-Ausprägung des PiP-Präsentationsvertrags.
///
/// Der Holder speichert diese Präsentation unter `PiPSessionPresentation.avkit`.
@MainActor
final class AVKitPiPPresentation {
    let engine: AVKitPlaybackEngine
    let controller: AVPlayerViewController
    let coordinator: AVPlayerViewControllerRepresentable.Coordinator

    init(
        engine: AVKitPlaybackEngine,
        controller: AVPlayerViewController,
        coordinator: AVPlayerViewControllerRepresentable.Coordinator
    ) {
        self.engine = engine
        self.controller = controller
        self.coordinator = coordinator
    }
}
