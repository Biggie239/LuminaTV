import Foundation
import IPTVModels

/// Einzelsperre eines Senders (B-876). Dieselbe Identität wie `FavoriteChannel`: Xtream vergibt
/// Live-, VOD- und Serien-IDs in getrennten Nummernkreisen, `streamID` allein kollidiert also
/// über die Arten hinweg. Die Einzelsperre ist produktseitig auf Live-Sender begrenzt; das
/// erzwingt die Oberfläche, nicht dieser Wert.
public struct LockedChannelKey: Sendable, Hashable, Codable {
    public let sourceID: UUID
    public let kind: ChannelKind
    public let streamID: String

    public init(sourceID: UUID, kind: ChannelKind, streamID: String) {
        self.sourceID = sourceID
        self.kind = kind
        self.streamID = streamID
    }
}
