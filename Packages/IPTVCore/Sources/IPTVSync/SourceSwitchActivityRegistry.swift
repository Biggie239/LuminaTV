import Foundation

/// Prozessweite Buchführung für blockierende Import-Vollbilder in mehreren App-Szenen.
/// Erst wenn jede Szene ihren Import geschlossen hat, darf ein vertagter Quellenwechsel starten.
public struct SourceSwitchActivityRegistry: Sendable {
    private var activeSceneIDs = Set<UUID>()

    public init() {}

    public var hasActiveScene: Bool { !activeSceneIDs.isEmpty }

    @discardableResult
    public mutating func setActive(_ isActive: Bool, sceneID: UUID) -> Bool {
        let wasActive = activeSceneIDs.contains(sceneID)
        if isActive {
            activeSceneIDs.insert(sceneID)
        } else {
            activeSceneIDs.remove(sceneID)
        }
        return wasActive != isActive
    }
}
