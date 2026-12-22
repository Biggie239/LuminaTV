import Foundation
import SwiftData
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync

/// Paketgrenze zur Downloadverwaltung. Ein Lease bleibt ein Besitzobjekt und wird nie über eine ID
/// rekonstruiert, damit parallele Ladeversuche einander nicht freigeben können.
public protocol PlaybackFileLeasing: Sendable {
    func acquirePlaybackLease(_ downloadID: UUID) async -> DownloadLeaseOutcome
    func releasePlaybackLease(_ downloadID: UUID) async
}

/// Paketgrenze zur Wiedergabe-Sperre (B-859 PR 2): Solange ein Player eine Quelle über das Netz
/// spielt, pausieren deren eigene Downloads. `begin` kehrt zurück, sobald der laufende Transfer
/// dieser Quelle abgebrochen ist — erst danach darf die Engine laden. `false` heißt: Die Pause
/// ließ sich nicht sicher ausführen und es besteht keine Sperre; es gibt dann nichts freizugeben.
///
/// **Startfreigabe (B-907 PR 3b / B-931):** Jeder Port, der etwas bewirkt, bekommt die widerrufbare
/// `PlaybackStartPermit` des Versuchs (Serien, Filme und Live) und wirkt nur atomar unter ihr (`performIfValid`).
/// Die Freigabe hat **keinen Vorgabewert**: Jede Aufrufstelle muss sie ausdrücklich benennen.
public protocol PlaybackSourceHolding: Sendable {
    func beginPlaybackHold(sourceID: UUID, permit: PlaybackStartPermit) async -> Bool
    func endPlaybackHold(sourceID: UUID) async
    /// Liest, ob ein eigener Download desselben Kontos läuft und ob eine Pause ihn verlöre. Pausiert
    /// nichts; Grundlage von `PlaybackStartGate`.
    func playbackStartAssessment(sourceID: UUID, permit: PlaybackStartPermit) async -> PlaybackStartAssessment
    /// B-860 PR 2c: Meldet, wenn ein **anderes Gerät** dasselbe Konto mit Vorfahrt abspielt. Der
    /// aktuelle Stand kommt zuerst; `nil` heißt „keine Verdrängung (mehr)“. Das Paket kennt die
    /// Präsenz nicht — die App liefert den Strom hinter diesem Port.
    func displacementUpdates(sourceID: UUID) async -> AsyncStream<PlaybackDisplacement?>
    /// B-860 PR 3b: Bittet das andere Gerät, das die Quelle (das Konto) belegt, im lokalen Netz um Vorfahrt.
    /// Die Antwortfrist ist höchstens 3 s; der Port wartet nie länger. Das Ziel ist das Gerät, das der
    /// letzte `playbackStartAssessment` als Belegenden gemeldet hat.
    func requestYield(sourceID: UUID, permit: PlaybackStartPermit) async -> PlaybackYieldOutcome
}

/// Antwort des anderen Geräts auf die Bitte um Vorfahrt (B-860 PR 3b).
public enum PlaybackYieldOutcome: Sendable, Equatable {
    /// Das andere Gerät hat seine Wiedergabe beendet (oder seinen Download pausiert).
    case granted
    /// Das andere Gerät kann nicht weichen (etwa Bild-in-Bild) oder war zu langsam.
    case refused
    /// Kein Weg zum Gerät (kein lokales Netz, nicht verbunden, Frist). Der iCloud-Weg bleibt.
    case unreachable
}

extension PlaybackSourceHolding {
    /// Ohne Netz-Anbindung (Tests, Vorschauen, Apple TV ohne Link) ist niemand erreichbar.
    public func requestYield(sourceID: UUID, permit: PlaybackStartPermit) async -> PlaybackYieldOutcome { .unreachable }

    /// Ohne Präsenz-Anbindung (Tests, Vorschauen) gibt es nie eine Verdrängung: ein sofort beendeter Strom.
    public func displacementUpdates(sourceID: UUID) async -> AsyncStream<PlaybackDisplacement?> {
        AsyncStream { $0.finish() }
    }
}

/// Ein anderes Gerät spielt dasselbe Anbieter-Konto mit Vorfahrt (B-860 PR 2c).
public struct PlaybackDisplacement: Sendable, Equatable {
    /// Anzeigename des verdrängenden Geräts („iPad“, „Apple TV“). Nur für den Dialog, nie für Protokolle.
    public let deviceName: String
    public let foreignStartedAt: Date

    public init(deviceName: String, foreignStartedAt: Date) {
        self.deviceName = deviceName
        self.foreignStartedAt = foreignStartedAt
    }
}

/// Die App besitzt die PiP-Übergabe (AVKit). Das Paket kennt ausschließlich Engines —
/// keine AVKit-Typen.
@MainActor
public protocol PiPHandoffHolding: AnyObject {
    func isHolding(_ engine: any PlaybackEngine) -> Bool
    func detachForPiP(engine: any PlaybackEngine, container: ModelContainer) -> Bool
    func release(engine: any PlaybackEngine)
    /// B-876 PR 6: Beendet eine **bereits übergebene** Engine wegen der Jugendschutz-Sperre — der
    /// Holder schließt sie über seinen einen Abschlussweg ab (Engine ab, Anwesenheit ab, Schutz frei).
    /// No-op, wenn er diese Engine nicht (mehr) hält.
    func terminateHeld(engine: any PlaybackEngine)
}

/// Paketgrenze zur Anwesenheitsbuchführung des Players (B-777): Solange ein Player präsent ist,
/// startet keine automatische Aktualisierung.
///
/// Bewusst ein Port mit zwei Rückrufen statt eines Rückgabewerts von `handleDisappear`:
/// Die Zählerdisziplin des `PlayerPresenceTracker` beschreibt einen unausgeglichenen Stand
/// selbst als Programmfehler und sichert ihn mit einem `assert` ab. Hing sie an einem Wahrheitswert,
/// den der Aufrufer korrekt negieren muss, ließe ein zweiter Präsentationsort sie stillschweigend
/// weg — B-777 meldete dann dauerhaft „Player läuft" und blockierte die automatische Aktualisierung
/// für immer. Als Port steht die Verpflichtung an genau einer Stelle im Paket
/// (`PlayerSessionModel.finishOwnership`). Er ist Pflicht im Initializer, weil auch ein Restore-
/// Kandidat vor dem Anhängen der Abhängigkeiten abgemeldet werden können muss.
public struct PlayerPresencePort {
    /// Der Player wird präsent (`handleAppear`, nur ohne bereits geschuldeten Besitz).
    public let began: @MainActor () -> Void
    /// Der Player ist endgültig weg — **nicht** nur an Bild-in-Bild übergeben.
    public let ended: @MainActor () -> Void

    public init(began: @escaping @MainActor () -> Void, ended: @escaping @MainActor () -> Void) {
        self.began = began
        self.ended = ended
    }
}

/// SwiftUIs `ScenePhase` wird am View-Rand in diesen UI-unabhängigen Zustand übersetzt.
public enum PlayerSceneActivity: Sendable {
    case active
    case inactive
    case background
}

/// Fehlergründe bleiben typisiert bis zur App-Grenze, wo die View sie lokalisiert.
public enum PlayerFailure: Sendable {
    case addressUnavailable
    case localFileMissing
    case playbackFailed(PlaybackError?)
    case liveStreamUnavailable
    case providerRefusesTitle
    /// Nach allen Starts (B-863) hat der Anbieter den einzigen Zugang nicht freigegeben.
    case providerStillBlocked
    /// B-891: Der Abschnitt der Sendung „von vorn" kam ohne erstes Bild nicht zustande (Anbieter
    /// antwortet etwa mit 404/5xx) oder ließ sich ohne Fortschritt nicht fortsetzen. Die Ansicht
    /// bietet „Zurück zu Live" (F3); der Sender bietet „Von vorn" bis zum Schließen nicht erneut an.
    case archiveUnavailable
    case resolve(ResolveError)
}
