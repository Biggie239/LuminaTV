import Foundation
import IPTVModels

/// **Die Behauptung, mit der ein Fortschrittsschreiber seine Zeile stempeln will** (B-908 P5a, Plan §29.2, F-5):
/// Kennung, bei Folgen Staffel und Nummer **als Paar** und bei Xtream-Folgen die Elternserie.
///
/// Sie entsteht **nur aus dem Item**, das beim Auslöser festgehalten wurde (nie aus dem `currentItem` von jetzt),
/// und ist ein Verweis, kein Beweis: Das Repository stempelt sie erst, wenn der Katalog von jetzt sie im Tor
/// belegt (`WatchProgressRepository+TitleStamp`). Ohne Kennung am Item — also immer bei geschlossenem Build-Gate —
/// gibt es keine Behauptung (`nil`), und der Schreiber läuft wörtlich wie vor P5a.
public struct ProgressTitleClaim: Sendable, Equatable {
    /// Nie leer.
    public let titleKey: String
    /// Nur Folgen; ein Film trägt nie eines. Staffel und Nummer gelten nur zusammen.
    public let episode: EpisodeNumbering?
    /// Nur Xtream-Folgen: Kennung der Serienzeile, die als Anker dient.
    public let parentSeriesStreamID: String?
    public let kind: ChannelKind
    /// Die Generation des Schreib-Tors, als das Item seine Behauptung bekam (`PlayableItem.titleKeyGeneration`).
    public let generation: Int

    /// Film (`.vod`) oder Folge (`.series`, mit gültigem Paar). Live, ein Item ohne Kennung oder eine Folge ohne
    /// Nummern ergibt `nil`: Eine halbe Identität wird nie behauptet.
    public init?(item: PlayableItem) {
        guard let key = item.titleKey, !key.isEmpty else { return nil }
        switch item.kind {
        case .vod:
            self.episode = nil
            self.parentSeriesStreamID = nil
        case .series:
            guard let numbering = item.episodeNumbering else { return nil }
            self.episode = numbering
            self.parentSeriesStreamID = item.parentSeriesStreamID.flatMap { $0.isEmpty ? nil : $0 }
        case .live:
            return nil
        }
        self.titleKey = key
        self.kind = item.kind
        self.generation = item.titleKeyGeneration
    }

    /// Das Ziel der Fabrik zu dieser Behauptung (Gate, Schalter, Kennung, Art); `nil` heißt: der heutige Weg.
    func target(sourceID: UUID, userEnabled: Bool) -> TitleTarget? {
        TitleTarget.make(
            sourceID: sourceID, kind: kind, titleKey: titleKey,
            episode: episode.map { TitleEpisode(season: $0.season, number: $0.episode) }, userEnabled: userEnabled
        )
    }
}
