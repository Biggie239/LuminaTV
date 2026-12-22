import Foundation

/// **Was ein Fassungswechsel einer Xtream-Serie mitnimmt** (B-908 P4c-1, Plan §26.3, Entscheide F1/F2): nur Zahlen,
/// nie Zustand der alten Seite. Die gewählte Staffel (Nummer), die in A angebotene Folge (Staffel und Nummer) und
/// der Sperrzähler der Erfassung. Ein Fortschritt, ein Titel, eine Kennung oder ein Text wandert nicht mit
/// (Titelstand für Folgen ist P5).
public struct SeriesVersionCarry: Sendable, Equatable {
    /// Staffel und Folgennummer — beide bekannt, sonst gibt es keine Zielfolge.
    public struct EpisodeNumber: Sendable, Equatable {
        public let season: Int
        public let episode: Int

        public init(season: Int, episode: Int) {
            self.season = season
            self.episode = episode
        }
    }

    /// Die Nummer der Staffel, die in A sichtbar war; `nil` bei flacher Liste oder ohne Nummer.
    public let seasonNumber: Int?
    /// Die Folge, auf die der Abspielen-Knopf in A zielte (F2).
    public let targetEpisode: EpisodeNumber?
    /// `ParentalControlModel.revision` im Moment der Erfassung: Steigt der Zähler bis zum Anwenden, verfällt die
    /// Übernahme (S5).
    public let lockRevision: Int

    /// **Woher Knopfziel und Staffel stammen** (B-908 P5d, Plan §29.29.2 A, Befund F3): Ein aus einem **fremden
    /// Titelstand** abgeleitetes Ziel oder eine so gewählte Staffel gilt nur, solange dieser Stand gilt. Die Zielseite
    /// hält ein solches Ziel nur als Pin der Überlagerung und nie im eigenen Ergebnis; ihr eigener Rückfall bleibt damit
    /// nach einer späteren Sperre frei von einem fremden Ziel. Ohne Angabe gilt `.own` (alle bisherigen Aufrufer).
    public enum Origin: Sendable, Equatable {
        case own
        case titleStand
    }

    /// Herkunft der Zielfolge (`targetEpisode`).
    public let targetOrigin: Origin
    /// Herkunft der Staffel (`seasonNumber`).
    public let seasonOrigin: Origin

    public init(
        seasonNumber: Int?, targetEpisode: EpisodeNumber?, lockRevision: Int,
        targetOrigin: Origin = .own, seasonOrigin: Origin = .own
    ) {
        self.seasonNumber = seasonNumber
        self.targetEpisode = targetEpisode
        self.lockRevision = lockRevision
        self.targetOrigin = targetOrigin
        self.seasonOrigin = seasonOrigin
    }
}

/// **Die Rechnung der Übernahme** — rein, ohne Oberfläche und Speicher. Alle Staffelnummern stammen aus den
/// Folgen (`Episode.seasonNumber`), nie aus dem lokalisierten Staffeltext.
public enum SeriesVersionCarryResolution {
    public typealias Episode = SeriesEpisodeProgressResolver.Episode

    /// Die Nummer der sichtbaren Staffel: die der ersten Folge, die die Seite zeigt. Bei einer Staffel oder flacher
    /// Liste sind alle Folgen sichtbar (wie `episodeBrowser`), sonst die Folgen der gewählten Staffel.
    public static func visibleSeasonNumber(episodes: [Episode], selectedSeasonLabel: String?) -> Int? {
        let labels = Set(episodes.map(\.seasonLabel))
        let visible = episodes.filter { labels.count <= 1 || $0.seasonLabel == selectedSeasonLabel }
        return visible.first?.seasonNumber
    }

    /// **Erfassen** (synchron im Tipp). Gibt es in der Seite keine geladene Folgenliste (`episodes` leer: Laden,
    /// Fehler, offline, keine Folgen), reicht sie die **empfangene** Übernahme unverändert weiter (A→B→A trägt so
    /// die Übernahme von B). Sonst zählt, was die Seite jetzt zeigt.
    public static func capture(
        episodes: [Episode], selectedSeasonLabel: String?, buttonEpisode: Episode?,
        received: SeriesVersionCarry?, lockRevision: Int,
        targetOrigin: SeriesVersionCarry.Origin = .own, seasonOrigin: SeriesVersionCarry.Origin = .own
    ) -> SeriesVersionCarry? {
        guard !episodes.isEmpty else { return received }
        let season = visibleSeasonNumber(episodes: episodes, selectedSeasonLabel: selectedSeasonLabel)
        let target = buttonEpisode.flatMap { episode in
            episode.seasonNumber.flatMap { season in
                episode.episodeNumber.map { SeriesVersionCarry.EpisodeNumber(season: season, episode: $0) }
            }
        }
        guard season != nil || target != nil else { return nil }
        return SeriesVersionCarry(
            seasonNumber: season, targetEpisode: target, lockRevision: lockRevision,
            targetOrigin: targetOrigin, seasonOrigin: seasonOrigin
        )
    }

    /// **Prüfung an der Schreibstelle (S5):** Die Übernahme gilt nur beim Sperrzähler ihrer Erfassung.
    public static func applicable(_ carry: SeriesVersionCarry?, lockRevision: Int) -> SeriesVersionCarry? {
        guard let carry, carry.lockRevision == lockRevision else { return nil }
        return carry
    }

    /// Das Staffel-Etikett der übernommenen Nummer in der Liste der Zielfassung; `nil`, wenn es die Staffel dort
    /// nicht gibt (dann gilt die Kette des Resolvers wie beim direkten Öffnen, F1).
    public static func seasonLabel(for carry: SeriesVersionCarry, episodes: [Episode]) -> String? {
        guard let number = carry.seasonNumber else { return nil }
        return episodes.first { $0.seasonNumber == number }?.seasonLabel
    }

    /// Die Zielfolge in der Zielfassung — nur bei **genau einem** Treffer (fehlt sie oder ist die Nummer doppelt,
    /// gilt B's normale Regel, F2).
    public static func targetEpisode(for carry: SeriesVersionCarry, episodes: [Episode]) -> Episode? {
        guard let target = carry.targetEpisode else { return nil }
        let hits = episodes.filter { $0.seasonNumber == target.season && $0.episodeNumber == target.episode }
        return hits.count == 1 ? hits[0] : nil
    }
}

public extension SeriesEpisodeProgressResolver {
    /// **Das Knopfziel auf eine übernommene Folge richten** (F2): Für die Folge gilt der **eigene** Stand der
    /// Fassung — Teilstand ergibt Fortsetzen, sonst von vorn; ist sie hier beendet, gilt die nächste nicht beendete
    /// Folge danach. Gibt es sie nicht, bleibt B's normale Regel (`result` unverändert).
    static func retargeted(
        _ result: Result, to episode: Episode, snapshots: [String: WatchProgressSnapshot]
    ) -> Result {
        guard let index = result.rows.firstIndex(where: { $0.episode.id == episode.id }) else { return result }
        let chosen: Int
        if snapshots[episode.streamID]?.finished == true {
            guard let next = result.rows.indices.dropFirst(index + 1).first(where: { !result.rows[$0].isFinished })
            else { return result }
            chosen = next
        } else {
            chosen = index
        }
        let target = result.rows[chosen].episode
        let snapshot = snapshots[target.streamID]
        let cta: CallToAction
        if PlaybackStartDecision.requiresChoice(for: snapshot) {
            let remaining = snapshot.flatMap { $0.durationSeconds > 0 ? max($0.durationSeconds - $0.positionSeconds, 0) : nil }
            cta = CallToAction(episode: target, action: .resume, remainingSeconds: remaining)
        } else {
            cta = CallToAction(episode: target, action: .play, remainingSeconds: nil)
        }
        return Result(rows: result.rows, cta: cta, initialSeasonLabel: target.seasonLabel)
    }
}
