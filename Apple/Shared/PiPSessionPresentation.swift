import AVKit
import IPTVPlayback

/// Konkrete PiP-Präsentation einer Holder-Session (AVKit).
///
/// Der Holder speichert die starken Delegate-/Controller-Referenzen unter `.avkit`.
@MainActor
enum PiPSessionPresentation {
    case avkit(AVKitPiPPresentation)

    var engine: any PlaybackEngine {
        switch self {
        case .avkit(let presentation):
            return presentation.engine
        }
    }
}
