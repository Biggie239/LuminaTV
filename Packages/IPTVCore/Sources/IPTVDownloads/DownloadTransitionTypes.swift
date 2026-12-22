import Foundation
import IPTVModels

// Die Werte, mit denen die Übergangstabelle spricht — Artefakte, Kennungs-Aktion, Ergebnis und
// Ablehnungsgrund. Sie liegen seit B-719 neben `DownloadTransition.swift`, weil die Tabelle dort
// ausdrücklich EINE Verzweigung bleiben soll und die Datei sonst nur wegen dieser Deklarationen
// über ihre Längengrenze läuft. Getrennt ist damit nur der Quelltext: Hier stehen die Werte, dort
// die Regel.

/// Eine Datei, die zu einer Download-Zeile gehören kann.
public enum DownloadArtifact: String, Sendable, Equatable, CaseIterable {
    /// Die Zwischenablage-Datei, benannt nach der Versuchskennung.
    case staged
    /// Die fertige Datei unter ihrem Dateinamen.
    case stored
}

/// Was mit der Versuchskennung geschieht.
public enum DownloadAttemptAction: Sendable, Equatable {
    case mint(UUID)
    /// Prägt einen Ersatz und verschiebt eine vorhandene aktuelle Kennung atomar in die
    /// Altversuche. Ohne aktuelle Kennung verhält sich die Aktion wie `mint`.
    case archiveAndMint(UUID)
    /// Gibt den aktuellen Platz frei, hält dessen Kennung aber weiter als Altversuch fest.
    case archiveAndClear
    /// Macht einen bereits gehaltenen Altversuch wieder zum aktuellen Abschlussversuch.
    case adopt(UUID)
    /// Stellt den noch lebenden Ersatz nach einem gescheiterten Altdatei-Kandidaten wieder her.
    /// Die Netzmetadaten gehören demselben Versuch und werden deshalb gemeinsam zurückgespielt.
    case restore(attemptID: UUID?, cellularSynthesized: Bool, cellularStalled: Bool)
    case keep
    case clear
}

/// Das Ergebnis eines angenommenen Übergangs — alles, was der Aufrufer danach tun MUSS.
public struct DownloadTransitionOutcome: Sendable, Equatable {
    public let nextStatus: DownloadStatus
    public let attemptAction: DownloadAttemptAction
    public let failureReason: DownloadFailureReason?
}

/// Warum ein Ereignis nicht ausgeführt wurde.
public enum DownloadTransitionRejection: String, Sendable, Equatable {
    /// Das Ereignis gehört zu einem überholten Versuch — abgebrochen, ersetzt oder längst beendet.
    case staleAttempt
    /// In diesem Zustand ist dieses Ereignis nicht vorgesehen.
    case notApplicable
}

public enum DownloadTransitionResult: Sendable, Equatable {
    case accepted(DownloadTransitionOutcome)
    case rejected(DownloadTransitionRejection)
}
