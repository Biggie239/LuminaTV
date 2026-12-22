import Foundation
import IPTVModels

/// **Die eine Identität eines titelweiten Wegs** (B-908 P3, Plan §21.3 A): Quelle, Art, Titel-Kennung
/// und bei Folgen Staffel und Nummer. Tor und Zeilenabruf lesen beide `sourceID` von hier — es gibt
/// keine zweite Eingabe, die davon abweichen könnte.
///
/// Entsteht **nur über die Fabrik** `make`. Liefert sie nichts, ruft der Aufrufer den unveränderten
/// alten Weg; ein `grouping: Bool`-Parameter entfällt damit.
struct TitleTarget: Sendable, Equatable {
    let sourceID: UUID
    /// Nur `.vod` oder `.series`.
    let kind: ChannelKind
    /// Nie leer.
    let titleKey: String
    let episode: TitleEpisode?

    /// Privat: Ein Ziel entsteht ausschließlich über `make`; der sonst
    /// modulweit sichtbare Memberwise-Initialisierer umginge Gate, Schalter, Kennung und Art.
    private init(sourceID: UUID, kind: ChannelKind, titleKey: String, episode: TitleEpisode?) {
        self.sourceID = sourceID
        self.kind = kind
        self.titleKey = titleKey
        self.episode = episode
    }

    /// Prüft Build-Gate, Nutzerschalter, nicht leere Kennung und Art (kein `.live`).
    static func make(
        sourceID: UUID, kind: ChannelKind, titleKey: String, episode: TitleEpisode? = nil, userEnabled: Bool
    ) -> TitleTarget? {
        guard TitleGroupingReleaseGate.isOpen, userEnabled else { return nil }
        guard kind == .vod || kind == .series, !titleKey.isEmpty else { return nil }
        return TitleTarget(sourceID: sourceID, kind: kind, titleKey: titleKey, episode: episode)
    }
}

/// Wo die Nutzeraktion stattfindet: die **eigene Fassung** ist ein Mitglied wie jedes andere und
/// läuft durch dieselbe Ankerauflösung (§21.3 B).
enum TitleOrigin: Sendable, Equatable {
    case stream(String)
    /// M3U-Serie: Anker ist (Serienschlüssel, Gruppe).
    case directory(seriesKey: String, groupTitle: String?)
    /// Xtream-Folge: Eine eigene Katalogzeile gibt es nicht; der Anker ist die Elternserie. Ohne
    /// Elternkennung nichts Titelweites.
    case xtreamEpisode(streamID: String, parentSeriesStreamID: String?)
}

/// Wie ein Weg auf eine Sperre reagiert.
enum TitleRequestLock: Sendable, Equatable {
    /// Nutzergeste: alles oder nichts. `revision` ist der Zähler der Sperrkiste beim Erfassen.
    case gesture(revision: UInt64)
    /// Passiver Schreiber (Player): die eigene Fassung wirkt wie heute, die Ausdehnung nur mit Beleg.
    case passive
}

/// Das, was eine titelweite Repository-Funktion nimmt: genau **ein** Wert, daneben keine Quelle,
/// Art oder Stream-Kennung.
struct TitleRequest: Sendable, Equatable {
    let target: TitleTarget
    let origin: TitleOrigin
    let lock: TitleRequestLock
}
