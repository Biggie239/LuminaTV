import IPTVModels

/// Entscheidet, ob ein wiederhergestellter Player sein bereits erreichtes Ende einmalig behandeln
/// muss. `AsyncStream` liefert nur künftige Zustandsänderungen; ein PiP-Restore braucht deshalb
/// diese Nachbedingung für den terminalen Zustand der übernommenen Engine.
public enum PlaybackRestoreEndPolicy {
    public static func shouldHandleEndedState(isRestoring: Bool, state: PlaybackState) -> Bool {
        isRestoring && state == .ended
    }
}
