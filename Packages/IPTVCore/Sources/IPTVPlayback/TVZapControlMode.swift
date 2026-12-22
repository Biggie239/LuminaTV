/// tvOS-spezifischer Modus „Zap-Folge bei weiterhin versteckten Controls" (B-562).
///
/// Der B-603-Zweig blendet bei `.loading` die Knöpfe nur dann **nicht** automatisch ein, wenn
/// diese Folge aktiv und `controlsVisible` weiterhin `false` ist. Initiales Laden, spontanes
/// Puffern und bereits bewusst geöffnete Controls bleiben beim bisherigen Verhalten.
public struct TVZapControlMode: Sendable, Equatable {
    public private(set) var isActive = false

    public init() {}

    /// Schon beim Annehmen eines Richtungskommandos — vor Seiten-Nachladen und Resolve.
    public mutating func beginSequence() {
        isActive = true
    }

    public mutating func revealByUser() {
        isActive = false
    }

    public mutating func reset() {
        isActive = false
    }

    /// `true`, wenn B-603 die Controls jetzt einblenden soll.
    public func shouldAutoRevealControls(
        isLoadingDisplay: Bool,
        controlsAlreadyVisible: Bool
    ) -> Bool {
        guard isLoadingDisplay else { return false }
        if controlsAlreadyVisible { return true }
        if isActive { return false }
        return true
    }

    public mutating func apply(action: LiveZapAttemptFence.Action) {
        switch action {
        case .markPlaying(_, endZapSequence: true),
             .applyEngineFailure,
             .applyStartupTimeout:
            isActive = false
        case .ignore, .publish, .hold, .continueDraining, .markPlaying:
            break
        }
    }

    /// Rand, Lesefehler oder Resolve-Fehler beenden den Modus nur, wenn keine jüngere
    /// Eingabe und kein bestätigter Zap-Load mehr offen sind.
    public mutating func endIfNoOpenWork(_ fence: LiveZapAttemptFence) {
        if !fence.hasOpenZapWork {
            isActive = false
        }
    }
}
