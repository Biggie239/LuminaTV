import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

extension CachedChannelLookup {
    /// Die Fassung ohne Sperre für die Tests des Nachschlags selbst: `locks` ist am Produktivweg
    /// Pflicht, diese Tests prüfen den Zustand ohne greifende Sperre.
    static func withoutLock(
        in context: ModelContext, streamIDs: [String], sourceID: UUID, kind: ChannelKind,
        includingSourceHidden: Bool = false
    ) -> [CachedChannel] {
        (try? channels(
            in: context, streamIDs: streamIDs, sourceID: sourceID, kind: kind, locks: .off,
            includingSourceHidden: includingSourceHidden
        )) ?? []
    }
}
