import SwiftUI
import IPTVPlayerSession
import IPTVModels
import IPTVSync

/// Direct-Play-Ziel inkl. optionaler Katalogposition für den Live-Zap-Kontext (B-741).
/// Die Position gehört auf denselben Wert wie der Sender: ein paralleler `@State` ist beim
/// `fullScreenCover`-Aufbau noch nicht lesbar, und `streamID` ist keine Zeilenidentität.
struct ChannelPlaybackSelection: Identifiable {
    let channel: CachedChannelSnapshot
    let rawCatalogOffset: Int?
    /// B-903: Die Ordnung der Live-Liste, zu der `rawCatalogOffset` gehört — beim Antippen
    /// festgehalten, aus demselben Grund wie der Versatz (B-741). `nil` außerhalb der Live-Liste.
    let liveSort: LiveChannelSortOrder?

    init(channel: CachedChannelSnapshot, rawCatalogOffset: Int?, liveSort: LiveChannelSortOrder? = nil) {
        self.channel = channel
        self.rawCatalogOffset = rawCatalogOffset
        self.liveSort = liveSort
    }
    var id: String { "\(rawCatalogOffset.map(String.init) ?? "-")|\(channel.id)" }
}

/// Snapshot plus die beim Tap bekannte Katalogposition — der Cover-Inhalt liest den Offset
/// aus diesem Wert, nicht aus einem parallelen `@State`.
struct ChannelPlaybackSelectionPresenter: ViewModifier {
    @Binding var selection: ChannelPlaybackSelection?
    let source: (CachedChannelSnapshot) -> Source?
    let context: ((ChannelPlaybackSelection) -> PlayerOverlayContext?)?

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $selection) { selection in
            if let source = source(selection.channel) {
                PlayerScreen(
                    item: PlayableItem(channelSnapshot: selection.channel, title: selection.channel.name),
                    source: SourceSnapshot(copying: source),
                    context: resolvedOverlayContext(for: selection.channel, supplied: context?(selection))
                )
            } else {
                missingSourcePlayerNotice { self.selection = nil }
            }
        }
    }
}
