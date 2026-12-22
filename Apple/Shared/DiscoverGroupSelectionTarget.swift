import Foundation
import IPTVModels

/// Welche Startseiten-Oberfläche die Gruppenwahl speichert.
enum DiscoverGroupSelectionSurface: Hashable {
    /// Entdecken-Rails („Filme/Serien entdecken").
    case discover
    /// Start-Bühne — immer Filmgruppen (B-512).
    case heroStage
}

struct DiscoverGroupSelectionTarget: Identifiable, Hashable {
    let sourceID: UUID
    let kind: ChannelKind
    let surface: DiscoverGroupSelectionSurface

    init(
        sourceID: UUID,
        kind: ChannelKind,
        surface: DiscoverGroupSelectionSurface = .discover
    ) {
        self.sourceID = sourceID
        self.kind = kind
        self.surface = surface
    }

    var id: String { "\(sourceID.uuidString)|\(kind.rawValue)|\(surface)" }
}
