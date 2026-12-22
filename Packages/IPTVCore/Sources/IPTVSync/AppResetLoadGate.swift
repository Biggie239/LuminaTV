import Foundation

/// B-897: Darf ein Weg ohne Oberfläche den Container öffnen?
///
/// **Leitsatz:** Das Tor ist genau dann offen, wenn `AppResetController.checkMarkerAtStart()` ohne
/// Arbeit freigäbe. Ein Hintergrund-Neustart (System-Weckruf für Downloads) erreicht diese Prüfung
/// nicht; ohne Tor öffnete er bei liegendem Zettel die Datenbank, schriebe in den halb geräumten
/// Bestand (`ActivityQuiesce` lebt nur im Prozess und ist dort nie gesetzt) und verbaute mit
/// `containerAlreadyLive` das Notlöschen aus B-886.
///
/// Das Tor merkt sich nichts: Es wird bei jedem Erstaufbau frisch aus dem Zettel abgeleitet. Ein
/// Reset, der im selben Prozess beginnt, bleibt Sache von `ActivityQuiesce`.
public enum AppResetLoadGate {
    public enum Reason: String, Sendable, Equatable {
        case running, emergencyWipe, unreadable, identityUnavailable, locationUnavailable
    }

    public enum Decision: Sendable, Equatable {
        case open
        case closed(Reason)
    }

    /// Der Zettel dieser Installation, so wie der Controller ihn liest (`store.load()` mit Kennung).
    public enum OwnedMarker: Sendable, Equatable {
        case state(AppResetPersistedState)
        case unreadable
        case identityUnavailable
        case locationUnavailable
    }

    /// - Liegt keine Datei, ist das Tor offen, ohne die Kennung zu lesen — der Normalstart zahlt
    ///   nur ein `fileExists`.
    /// - Liegt eine Datei, entscheidet der vollständig gelesene Zettel mit Kennungsprüfung: Ein
    ///   fremder Zettel (liest als `.idle`) sperrt nicht, ein unlesbarer oder einer ohne lesbare
    ///   Kennung sperrt fail-closed, wie im Vordergrund. Bewusst auch bei Peek `.notRunning`: Der
    ///   Peek kennt nur `isRunning`, ein Notlösch-Feld daneben sähe er nicht.
    public static func decision(
        peek: FileAppResetStateStore.MarkerFilePeek,
        ownedMarker: () async -> OwnedMarker
    ) async -> Decision {
        if peek == .missing { return .open }
        switch await ownedMarker() {
        case .state(let state):
            if state.emergencyWipe != nil { return .closed(.emergencyWipe) }
            return state.isRunning ? .closed(.running) : .open
        case .unreadable:
            return .closed(.unreadable)
        case .identityUnavailable:
            return .closed(.identityUnavailable)
        case .locationUnavailable:
            return .closed(.locationUnavailable)
        }
    }
}
