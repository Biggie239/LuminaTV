import Foundation
import IPTVModels
import IPTVPlayerSession
import IPTVSync

enum LiveZapStartMapping {
    static func rawCatalogOffset(windowIndex: Int?, in channelRawOffsets: [Int]) -> Int? {
        windowIndex.flatMap { channelRawOffsets.indices.contains($0) ? channelRawOffsets[$0] : nil }
    }

    /// B-903: `order` ist die Ordnung, in der die Liste beim Antippen stand (`ChannelPlaybackSelection
    /// .liveSort`) — Versatz und Ordnung kommen vom selben Wert, sonst passte ein Versatz der alten zu
    /// einer neuen Reihenfolge. Ohne Ordnung kein Zap-Kontext.
    static func context( // swiftlint:disable:this function_parameter_count
        kind: ChannelKind, sourceID: UUID, groupTitle: String?, rawCatalogOffset: Int?, totalCount: Int?,
        order: LiveChannelSortOrder?
    ) -> LiveZapContext? {
        guard kind == .live, let startIndex = rawCatalogOffset, let order else { return nil }
        return LiveZapContext(
            sourceID: sourceID, groupTitle: groupTitle, startIndex: startIndex, totalCount: totalCount ?? 0,
            order: order
        )
    }
}

func resolvedOverlayContext(for channel: CachedChannelSnapshot, supplied: PlayerOverlayContext?) -> PlayerOverlayContext? {
    var context = supplied
    guard channel.kind == .live else { return context }
    if context == nil { return PlayerOverlayContext(posterURL: channel.logoURL, categoryLabel: channel.groupTitle) }
    if context?.posterURL == nil { context?.posterURL = channel.logoURL }
    if context?.categoryLabel == nil { context?.categoryLabel = channel.groupTitle }
    return context
}

func resolvedOverlayContext(for channel: CachedChannel, supplied: PlayerOverlayContext?) -> PlayerOverlayContext? {
    resolvedOverlayContext(for: CachedChannelSnapshot(copying: channel), supplied: supplied)
}
