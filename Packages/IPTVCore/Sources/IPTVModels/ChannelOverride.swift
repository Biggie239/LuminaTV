import Foundation
import SwiftData

@Model
public final class ChannelOverride {
    public var id: UUID = UUID()
    public var channelStreamID: String = ""
    public var customName: String?
    public var isHidden: Bool = false
    public var sortIndex: Int = 0

    public init(channelStreamID: String, customName: String? = nil, isHidden: Bool = false, sortIndex: Int = 0) {
        self.channelStreamID = channelStreamID
        self.customName = customName
        self.isHidden = isHidden
        self.sortIndex = sortIndex
    }
}
