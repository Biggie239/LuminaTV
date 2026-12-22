import Foundation

/// Eingaben, aus denen ein vorbereiteter Kategorie-Stand entstanden ist.
/// Der Stand darf nur verwendet werden, solange dieselben Eingaben noch gelten.
public struct SourceSwitchPreparedIdentity: Equatable, Sendable {
    public let favoriteIDs: Set<UUID>
    public let hiddenGroupIDs: Set<UUID>
    /// B-834: Kategorie-Sterne ändern Reihenfolge und Flag eines vorbereiteten Stands.
    public let favoriteGroupIDs: Set<UUID>
    public let seriesHealRevision: Int

    public init(
        favoriteIDs: some Sequence<UUID>,
        hiddenGroupIDs: some Sequence<UUID> = [UUID](),
        favoriteGroupIDs: some Sequence<UUID> = [UUID](),
        seriesHealRevision: Int = 0
    ) {
        self.favoriteIDs = Set(favoriteIDs)
        self.hiddenGroupIDs = Set(hiddenGroupIDs)
        self.favoriteGroupIDs = Set(favoriteGroupIDs)
        self.seriesHealRevision = seriesHealRevision
    }

    public func matches(
        currentFavoriteIDs: some Sequence<UUID>,
        currentHiddenGroupIDs: some Sequence<UUID>,
        currentFavoriteGroupIDs: some Sequence<UUID> = [UUID](),
        seriesHealRevision: Int = 0
    ) -> Bool {
        favoriteIDs == Set(currentFavoriteIDs)
            && hiddenGroupIDs == Set(currentHiddenGroupIDs)
            && favoriteGroupIDs == Set(currentFavoriteGroupIDs)
            && self.seriesHealRevision == seriesHealRevision
    }
}
