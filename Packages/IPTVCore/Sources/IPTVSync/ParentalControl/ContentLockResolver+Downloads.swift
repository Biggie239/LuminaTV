import Foundation
import IPTVModels

extension ContentLockTarget {
    /// Das Sperr-Ziel eines Downloads (B-876 PR 8) — **dasselbe** wie beim Abspielen
    /// (`PlayerScreen+Gate`), damit Liste und Wiedergabe nie verschieden urteilen.
    ///
    /// - Die Kategorie kommt aus der Katalogzeile (Quelle, Art, Kennung), aus dem beim Einreihen
    ///   festgehaltenen Gruppentitel (`DownloadSnapshot.groupTitle`) und bei einer Xtream-Folge aus
    ///   ihrer Serie (über den Serientitel).
    /// - `allowsMissingRow` (Nutzerentscheid 5): Ein alter Download ohne Katalogzeile, ohne Gruppentitel
    ///   und ohne auffindbare Serie **bleibt sichtbar und spielbar**. Eine gesperrte Kategorie, die
    ///   sich über irgendeinen dieser Wege ergibt, sperrt ihn trotzdem.
    public static func download(_ download: DownloadSnapshot) -> ContentLockTarget {
        .playable(
            sourceID: download.sourceID, kind: download.kind, streamID: download.streamID,
            groupTitle: download.groupTitle, seriesTitle: download.episodeSeriesTitle,
            allowsMissingRow: true, parentSeriesStreamID: download.parentSeriesStreamID,
            isXtreamEpisode: isXtreamEpisode(download)
        )
    }
}

extension ContentLockTarget {
    /// Eine heruntergeladene Xtream-Folge: Serientitel, aber kein tokenstabiler Katalogschlüssel.
    static func isXtreamEpisode(_ download: DownloadSnapshot) -> Bool {
        isXtreamEpisode(
            kind: download.kind, seriesTitle: download.episodeSeriesTitle,
            normalizedStreamKey: download.normalizedStreamKey,
            parentSeriesStreamID: download.parentSeriesStreamID
        )
    }
}

extension ContentLockResolver {
    /// Welche Downloads unter dem Sperrstand sichtbar sind. **Ohne greifende Sperre** (`.off`,
    /// `.unlocked`) sind es alle, ohne jeden Katalogzugriff. Sonst entscheidet das Urteil je Zeile in
    /// der Klammer des Resolvers (Generationsmodell PR 7); ein Lesefehler sperrt die Zeile
    /// (fail-closed). Eine Downloads-Liste ist klein — jede Zeile ist eine Datei auf dem Gerät.
    public func allowedDownloadIDs(
        _ downloads: [DownloadSnapshot], snapshot: ContentLockSnapshot
    ) -> Set<UUID> {
        guard snapshot.isEnforcing else { return Set(downloads.map(\.id)) }
        var allowed = Set<UUID>()
        for download in downloads where verdict(for: .download(download), snapshot: snapshot) == .allowed {
            allowed.insert(download.id)
        }
        return allowed
    }

    /// **Das Urteil für die Downloads-Liste unter einer Lese-Epoche** (B-919).
    ///
    /// - Greifende Sperre: sichtbar ist, was erlaubt ist; der Rest ist gesperrt (verborgen). Daraus
    ///   entsteht „Gesperrte Inhalte anzeigen" am Listenende — ohne Namen oder Zahlen.
    /// - Offene Sitzung mit Markierungsliste (`ContentLockScope.marking`): alles ist sichtbar, und die
    ///   Zeilen, die die Liste sperren würde, tragen ein Schloss — dasselbe Muster wie die Kategorien.
    /// - Sonst (`nil`): kein Jugendschutz, keine Abfrage.
    public func downloadLockVerdicts(
        _ downloads: [DownloadSnapshot], epoch: ContentLockEpoch
    ) -> DownloadLockVerdicts? {
        let all = Set(downloads.map(\.id))
        if epoch.snapshot.isEnforcing {
            let allowed = allowedDownloadIDs(downloads, snapshot: epoch.snapshot)
            return DownloadLockVerdicts(epoch: epoch, allowedIDs: allowed, lockedIDs: all.subtracting(allowed))
        }
        guard let marking = epoch.scope.marking else { return nil }
        let markingSnapshot = ContentLockSnapshot.enforced(marking)
        var locked = Set<UUID>()
        for download in downloads where verdict(for: .download(download), snapshot: markingSnapshot) != .allowed {
            locked.insert(download.id)
        }
        return DownloadLockVerdicts(epoch: epoch, allowedIDs: all, lockedIDs: locked)
    }
}

/// Die Urteile über die Downloads-Liste, **gebunden an die Lese-Epoche**, für die sie gelesen wurden
/// (B-876 PR 8, Generationsmodell PR 7): Unter greifender Sperre gelten sie nur bei gleichem Sperrstand
/// **und** gleichem Katalog-Zähler.
public struct DownloadLockVerdicts: Sendable, Equatable {
    public let epoch: ContentLockEpoch
    public let allowedIDs: Set<UUID>
    /// Die Zeilen, die die Sperre trifft (B-919): unter greifender Sperre die verborgenen, in offener
    /// Sitzung die mit Schloss markierten. Nur für genau die Zeilen, über die geurteilt wurde — eine
    /// später hinzugekommene Zeile zählt bis zum nächsten Urteil weder als erlaubt noch als gesperrt.
    public let lockedIDs: Set<UUID>

    public init(epoch: ContentLockEpoch, allowedIDs: Set<UUID>, lockedIDs: Set<UUID> = []) {
        self.epoch = epoch
        self.allowedIDs = allowedIDs
        self.lockedIDs = lockedIDs
    }
}

public enum DownloadLockVisibility {
    /// Welche Zeilen die Liste zeigt.
    ///
    /// - Ohne greifende Sperre: alle, ohne dass ein Urteil vorliegen müsste (keine zusätzliche Abfrage).
    /// - Unter greifender Sperre: nur Zeilen mit einem Urteil **dieser** Epoche. Fehlt es oder stammt es
    ///   aus einer anderen Epoche, zeigt die Liste nichts (neutral) — auch eine Zeile, die erst nach dem
    ///   Urteil dazukam, bleibt bis zum nächsten Urteil verborgen.
    public static func visible(
        _ downloads: [DownloadSnapshot], epoch: ContentLockEpoch, verdicts: DownloadLockVerdicts?
    ) -> [DownloadSnapshot] {
        guard epoch.snapshot.isEnforcing else { return downloads }
        return downloads.filter { permitsArtworkHealing(downloadID: $0.id, epoch: epoch, verdicts: verdicts) }
    }

    /// Ob unter diesem Stand noch auf ein Urteil gewartet wird (die Liste zeigt dann eine Ladeanzeige
    /// statt „Keine Downloads").
    public static func isAwaitingVerdict(epoch: ContentLockEpoch, verdicts: DownloadLockVerdicts?) -> Bool {
        epoch.snapshot.isEnforcing && !epoch.permitsData(builtFor: verdicts?.epoch)
    }

    /// Ob unter greifender Sperre etwas verborgen ist (B-919) — Grundlage für „Gesperrte Inhalte
    /// anzeigen". Nur aus einem Urteil **dieser** Epoche und nur für Zeilen, die es noch gibt
    /// (`currentIDs`): Ein entfernter Download bietet bis zum nächsten Urteil keine PIN-Aktion mehr an.
    public static func hasHiddenLocked(
        currentIDs: Set<UUID>, epoch: ContentLockEpoch, verdicts: DownloadLockVerdicts?
    ) -> Bool {
        guard epoch.snapshot.isEnforcing, let verdicts, epoch.permitsData(builtFor: verdicts.epoch) else {
            return false
        }
        return !currentIDs.isDisjoint(with: verdicts.lockedIDs)
    }

    /// Die Zeilen, die in offener Sitzung ein Schloss tragen (B-919). Nur aus einem Urteil genau
    /// dieser Epoche — nach „Wieder sperren" oder einer geänderten Liste markiert ein altes Urteil
    /// nichts mehr. Unter greifender Sperre leer: Gesperrtes ist dann ohnehin verborgen.
    public static func markedLockedIDs(
        currentIDs: Set<UUID>, epoch: ContentLockEpoch, verdicts: DownloadLockVerdicts?
    ) -> Set<UUID> {
        guard !epoch.snapshot.isEnforcing, let verdicts, verdicts.epoch == epoch else { return [] }
        return currentIDs.intersection(verdicts.lockedIDs)
    }

    /// Welche Downloads unter dieser Lese-Epoche ein fehlendes Plakat nachladen oder anreichern
    /// dürfen (B-954): genau die sichtbaren Zeilen. Unter greifender Sperre ohne gültiges Urteil
    /// derselben Epoche ist das leer (fail-closed).
    public static func artworkHealingCandidates(
        _ downloads: [DownloadSnapshot], epoch: ContentLockEpoch, verdicts: DownloadLockVerdicts?
    ) -> [DownloadSnapshot] {
        visible(downloads, epoch: epoch, verdicts: verdicts)
    }

    /// Einzelprüfung unmittelbar vor Netzabruf oder Zustands-Übernahme (B-954): prüft am aktuellen
    /// Epochenstand, ob diese Zeile noch nachladen oder angereichert werden darf. Ein Sperrwechsel
    /// während einer laufenden Schleife entzieht ein älteres Urteil sofort.
    public static func permitsArtworkHealing(
        downloadID: UUID, epoch: ContentLockEpoch, verdicts: DownloadLockVerdicts?
    ) -> Bool {
        guard epoch.snapshot.isEnforcing else { return true }
        guard let verdicts, epoch.permitsData(builtFor: verdicts.epoch) else { return false }
        return verdicts.allowedIDs.contains(downloadID)
    }
}

/// **Ob die Downloads-Liste „Wieder sperren" anbietet, obwohl hier nichts Gesperrtes mehr liegt** (B-919):
/// genau dann, wenn die offene Sitzung **von dieser Liste aus** geöffnet wurde. Wer dort
/// entsperrt und danach den letzten gesperrten Download löscht, behält so den Rückweg — die Freigabe gilt
/// appweit weiter. Jedes Sperren setzt den Zustand zurück.
///
/// Ein abgebrochener PIN-Versuch bleibt vorgemerkt; öffnet sich die Sitzung später anderswo, bietet die
/// Liste ebenfalls „Wieder sperren" an — harmlos, denn die Sitzung ist dann ja offen.
public struct DownloadRelockOffer: Sendable, Equatable {
    public private(set) var offersRelock = false
    private var awaitingUnlock = false

    public init() {}

    /// „Gesperrte Inhalte anzeigen" wurde angetippt.
    public mutating func unlockRequested() { awaitingUnlock = true }

    /// Die Sitzung hat sich geöffnet oder geschlossen.
    public mutating func sessionChanged(isOpen: Bool) {
        offersRelock = isOpen && (awaitingUnlock || offersRelock)
        awaitingUnlock = false
    }
}
