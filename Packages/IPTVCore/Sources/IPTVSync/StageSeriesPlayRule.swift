import Foundation
import IPTVModels
import IPTVProviders

/// **Welche Folge „Abspielen“ auf einer Serien-Folie der Start-Bühne startet** (B-979 PR 3, Nutzerentscheid E13) — als reine,
/// testbare Regel. **Sie weicht bewusst von den Detailseiten ab** (die unverändert `SeriesEpisodeProgressResolver` nutzen):
/// Maßgeblich ist die **jüngste Aktivität**.
///
/// - Der jüngste Stand (nach Datum) einer Folge der Serie entscheidet. Ist sie angefangen, wird sie fortgesetzt — auch wenn
///   eine ältere Folge ebenfalls angefangen ist.
/// - Ist die jüngste Folge fertig geschaut, startet die Folge danach (Staffel, Folge); auch wenn davor eine ungesehene oder
///   eine ältere angefangene Folge liegt. Gibt es keine Folge danach, ist das Ergebnis `nil` — die Bühne öffnet dann das
///   Seriendetail.
/// - Ohne Fortschritt startet die erste Folge: kleinste Staffel ab 1, kleinste Folge.
/// - Specials (Staffel 0) zählen nicht, weder als Ziel noch als Aktivität.
public enum StageSeriesPlayRule {
    /// Die Wahl: die Folge (Kennung aus der übergebenen Liste), was mit ihr geschieht und, bei „Fortsetzen“, die Restzeit.
    public struct Pick: Sendable, Equatable {
        public let episode: SeriesEpisodeProgressResolver.Episode
        /// `.resume` (offener Stand, Startwahl) oder `.play` (von vorn).
        public let action: SeriesEpisodeProgressResolver.Action
        public let remainingSeconds: Double?

        public init(
            episode: SeriesEpisodeProgressResolver.Episode, action: SeriesEpisodeProgressResolver.Action, remainingSeconds: Double?
        ) {
            self.episode = episode
            self.action = action
            self.remainingSeconds = remainingSeconds
        }
    }

    /// Wählt die Folge. `nil`, wenn es keine zu spielende Folge gibt (leere Serie, Serie zu Ende gesehen).
    public static func pick(
        episodes: [SeriesEpisodeProgressResolver.Episode], snapshots: [String: WatchProgressSnapshot]
    ) -> Pick? {
        let ordered = ordered(episodes)
        guard let first = ordered.first else { return nil }
        // Jüngste Aktivität: ein fortsetzbarer oder fertiger Stand (ein paar Sekunden Anspielen zählen nicht); bei Gleichstand
        // gewinnt die spätere Folge.
        var latest: (index: Int, snapshot: WatchProgressSnapshot)?
        for (index, episode) in ordered.enumerated() {
            guard let snapshot = snapshots[episode.streamID], isActivity(snapshot) else { continue }
            if let current = latest, snapshot.updatedAt < current.snapshot.updatedAt { continue }
            latest = (index, snapshot)
        }
        guard let latest else { return Pick(episode: first, action: .play, remainingSeconds: nil) }
        if PlaybackStartDecision.requiresChoice(for: latest.snapshot) {
            let duration = latest.snapshot.durationSeconds
            let remaining = duration.isFinite && duration > 0 ? max(duration - max(latest.snapshot.positionSeconds, 0), 0) : nil
            return Pick(episode: ordered[latest.index], action: .resume, remainingSeconds: remaining)
        }
        guard ordered.indices.contains(latest.index + 1) else { return nil }
        return Pick(episode: ordered[latest.index + 1], action: .play, remainingSeconds: nil)
    }

    /// Fertig geschaut (Kennzeichen oder praktisch zu Ende) oder fortsetzbar.
    private static func isActivity(_ snapshot: WatchProgressSnapshot) -> Bool {
        if snapshot.finished || PlaybackStartDecision.requiresChoice(for: snapshot) { return true }
        // Kein Kennzeichen, aber weder fortsetzbar noch kurz angespielt: praktisch zu Ende (ab 95 %).
        return snapshot.positionSeconds.isFinite && snapshot.positionSeconds > 10
    }

    /// Specials fallen heraus; der Rest steht nach (Staffel, Folge) und bei Gleichstand in der übergebenen Reihenfolge.
    /// Folgen ohne Staffel- oder Folgennummer (M3U ohne Nummern) stehen hinter den nummerierten, in ihrer Reihenfolge.
    static func ordered(_ episodes: [SeriesEpisodeProgressResolver.Episode]) -> [SeriesEpisodeProgressResolver.Episode] {
        episodes.enumerated()
            .filter { $0.element.seasonNumber != 0 }
            .sorted { lhs, rhs in
                let left = (lhs.element.seasonNumber ?? Int.max, lhs.element.episodeNumber ?? Int.max, lhs.offset)
                let right = (rhs.element.seasonNumber ?? Int.max, rhs.element.episodeNumber ?? Int.max, rhs.offset)
                return left < right
            }
            .map(\.element)
    }

    /// Die Folgen einer Xtream-Serie aus ihrer Folgenliste — Kennung der Folge ist die Anbieter-Kennung; Folgen ohne sie sind
    /// nicht spielbar (wie auf der Detailseite). Die Staffel einer Folge ist ihre eigene Angabe, sonst die Staffel der Liste.
    public static func episodes(from info: XtreamSeriesInfo) -> [SeriesEpisodeProgressResolver.Episode] {
        info.episodesBySeasonNumber.keys.sorted().flatMap { seasonNumber in
            (info.episodesBySeasonNumber[seasonNumber] ?? []).compactMap { episode in
                guard let id = episode.id else { return nil }
                let season = episode.season ?? seasonNumber
                return SeriesEpisodeProgressResolver.Episode(
                    streamID: String(id), seasonLabel: "S\(season)", seasonNumber: season,
                    episodeLabel: "E\(episode.episodeNum ?? 0)", episodeNumber: episode.episodeNum
                )
            }
        }
    }

    /// Eine Katalogzeile einer M3U-Serie: Stream-Kennung, Staffel, Folge.
    public struct DirectoryRow: Sendable, Equatable {
        public let streamID: String
        public let season: Int?
        public let number: Int?

        public init(streamID: String, season: Int?, number: Int?) {
            self.streamID = streamID
            self.season = season
            self.number = number
        }
    }

    /// Die Folgen einer M3U-Serie aus den Katalogzeilen. Die Zeilenkennung trägt die Position, weil dieselbe Stream-Kennung
    /// in mehreren Zeilen stehen kann.
    public static func episodes(fromDirectory rows: [DirectoryRow]) -> [SeriesEpisodeProgressResolver.Episode] {
        rows.enumerated().map { index, row in
            SeriesEpisodeProgressResolver.Episode(
                id: "\(index)/\(row.streamID)", streamID: row.streamID, seasonLabel: row.season.map { "S\($0)" } ?? "S",
                seasonNumber: row.season, episodeLabel: "E\(row.number ?? 0)", episodeNumber: row.number
            )
        }
    }
}

/// **Die Prüfung an der Schreibstelle** einer asynchron aufgelösten Serien-Wahl (B-979 PR 3): Sie gilt nur für die Folie, die
/// Quelle und die Sperr-Epoche, unter denen der Tipp fiel. Eine reine Entscheidung, damit jede Abweichung einzeln prüfbar ist.
public struct StageSeriesPlayCapture: Sendable, Equatable {
    public let slideID: String
    public let sourceID: UUID
    public let lockEpoch: ContentLockEpoch

    public init(slideID: String, sourceID: UUID, lockEpoch: ContentLockEpoch) {
        self.slideID = slideID
        self.sourceID = sourceID
        self.lockEpoch = lockEpoch
    }

    /// Ob das Ergebnis jetzt übernommen werden darf: Die Folie steht noch auf der Bühne, die aktive Quelle ist dieselbe, die
    /// Sperr-Epoche hat sich nicht geändert und kein Player (und keine Startwahl) ist offen.
    public func permits(
        slideIsActive: Bool, activeSourceID: UUID?, lockEpoch now: ContentLockEpoch, isPlayerClosed: Bool
    ) -> Bool {
        slideIsActive && activeSourceID == sourceID && now == lockEpoch && isPlayerClosed
    }
}
