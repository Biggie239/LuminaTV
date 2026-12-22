import Foundation

/// Hält die Home-Bereitschaft aller offenen Szenen an eine konkrete Vorbereitungsgeneration.
/// Szenen im Hintergrund zählen nicht mit — sie bauen Home nicht zuverlässig weiter.
public struct SourceSwitchSceneReadinessRegistry: Sendable {
    private var registeredSceneIDs: Set<UUID> = []
    private var backgroundSceneIDs: Set<UUID> = []
    private var readySceneIDs: Set<UUID> = []
    private var generation: Int?

    public init() {}

    public var isReady: Bool {
        // Leere Menge ist keine Zustimmung. Ohne aktive Szene gibt es keinen Home-Snapshot.
        generation != nil
            && hasParticipants
            && participatingSceneIDs.isSubset(of: readySceneIDs)
    }

    public var hasParticipants: Bool { !participatingSceneIDs.isEmpty }

    /// Arbeit, die für sichtbare Szenen existiert, darf ohne Teilnehmer nicht weiterlaufen.
    public var shouldAbortInFlightWork: Bool { !hasParticipants }

    private var participatingSceneIDs: Set<UUID> {
        registeredSceneIDs.subtracting(backgroundSceneIDs)
    }

    public func isCurrent(generation: Int) -> Bool {
        self.generation == generation
    }

    @discardableResult
    public mutating func register(sceneID: UUID) -> Bool {
        registeredSceneIDs.insert(sceneID).inserted
    }

    @discardableResult
    public mutating func remove(sceneID: UUID) -> Bool {
        readySceneIDs.remove(sceneID)
        backgroundSceneIDs.remove(sceneID)
        return registeredSceneIDs.remove(sceneID) != nil
    }

    /// Hintergrund-Fenster bleiben bekannt, zählen aber nicht zur Runde.
    @discardableResult
    public mutating func setActive(_ isActive: Bool, sceneID: UUID) -> Bool {
        if isActive {
            let leftBackground = backgroundSceneIDs.remove(sceneID) != nil
            let registered = register(sceneID: sceneID)
            return leftBackground || registered
        } else {
            return backgroundSceneIDs.insert(sceneID).inserted
        }
    }

    public mutating func begin(generation: Int) {
        self.generation = generation
        readySceneIDs.removeAll(keepingCapacity: true)
    }

    @discardableResult
    public mutating func publish(sceneID: UUID, generation: Int) -> Bool {
        guard self.generation == generation,
              registeredSceneIDs.contains(sceneID) else { return false }
        readySceneIDs.insert(sceneID)
        return true
    }
}
