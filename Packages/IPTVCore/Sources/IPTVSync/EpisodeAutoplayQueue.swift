import Foundation
import IPTVModels

/// Die geordnete Folgenliste einer Serie, aus der Autoplay die nächste Folge zieht (B-604).
///
/// **Das Wissen kommt vom Aufrufer:** Der Player kennt nur das laufende `PlayableItem` — welche
/// Folgen es gibt und in welcher Reihenfolge, weiß ausschließlich die Detailseite. Sie baut diese
/// Queue aus ihren bereits sortierten Episodeneinträgen und gibt sie dem Player mit. Der seltene
/// Direkt-Einstieg ohne Detailseite (Home-Notfallpfad) übergibt keine Queue — dort gibt es
/// schlicht kein Autoplay (dokumentierte Degradation).
///
/// **Produktentscheide (2026-07-30):** Am Staffelende hält Autoplay an (`next` liefert `nil`,
/// keine automatische nächste Staffel). Bei Lücken im Bestand ist die nächste **vorhandene**
/// Folge dran — `next` liefert schlicht den nächsten Listeneintrag derselben Staffel, die
/// Folgennummer im Countdown macht den Sprung sichtbar. Der Gesehen-Status spielt keine Rolle:
/// Autoplay ist lineares Schauen, kein „nächste ungesehene"-Springen.
public struct EpisodeAutoplayQueue: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public let item: PlayableItem
        public let seasonNumber: Int?
        public let episodeNumber: Int?
        /// Anzeigetext für den Countdown, z. B. „S02 E07 · Titel" — die Detailseite baut ihn mit
        /// ihrem bestehenden Prefix-Muster, damit Countdown und Folgenliste identisch beschriften.
        public let displayLabel: String

        public init(item: PlayableItem, seasonNumber: Int?, episodeNumber: Int?, displayLabel: String) {
            self.item = item
            self.seasonNumber = seasonNumber
            self.episodeNumber = episodeNumber
            self.displayLabel = displayLabel
        }

        /// Baut dieselbe Wiedergabeauswahl wie ein Episoden-Tap: Eine fertige lokale Datei mit
        /// exakt passender Inhaltsidentität gewinnt, ansonsten bleibt der Online-Eintrag erhalten.
        public init(
            onlineItem: PlayableItem,
            preferredDownload: DownloadSnapshot?,
            seasonNumber: Int?,
            episodeNumber: Int?,
            displayLabel: String
        ) {
            self.init(
                item: PlayableItem.preferredPlaybackItem(
                    onlineItem: onlineItem, download: preferredDownload
                ),
                seasonNumber: seasonNumber,
                episodeNumber: episodeNumber,
                displayLabel: displayLabel
            )
        }
    }

    public let entries: [Entry]

    public init(entries: [Entry]) {
        self.entries = entries
    }

    /// Die nächste Folge nach der laufenden — oder `nil`, wenn Autoplay anhalten soll.
    ///
    /// `nil` bei: Stream-ID nicht in der Liste (der Player spielt etwas, das die Queue nicht
    /// kennt), letzte Folge der Liste, **Staffelwechsel** zwischen den beiden Einträgen oder einer
    /// reinen Offline-Sitzung vor einem nicht heruntergeladenen Nachfolger.
    /// „Gleiche Staffel" heißt Wertgleichheit der Staffelnummern — zwei Einträge OHNE
    /// Staffelnummer gelten als dieselbe (flache Listen ohne Staffel-Metadaten sind bei M3U
    /// normal und bilden eine durchgehende Staffel); der Übergang von bekannter zu unbekannter
    /// Staffel gilt dagegen als Grenze.
    public func next(after streamID: String, requiresLocalPlayback: Bool = false) -> Entry? {
        guard let index = entries.firstIndex(where: { $0.item.streamID == streamID }),
              entries.indices.contains(index + 1) else { return nil }
        let current = entries[index]
        let candidate = entries[index + 1]
        guard candidate.seasonNumber == current.seasonNumber else { return nil }
        guard !requiresLocalPlayback || candidate.item.localDownloadID != nil else { return nil }
        return candidate
    }
}
