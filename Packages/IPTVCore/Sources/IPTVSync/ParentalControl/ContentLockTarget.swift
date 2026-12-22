import Foundation
import IPTVModels

/// Wofür die harte Grenze (B-876, Schicht A) eine Entscheidung braucht: ein Ziel, dessen Kategorie
/// erst aus dem Katalog ermittelt wird. Reine Werte, damit Ansichten sie als Aufgaben-Kennung
/// verwenden können (`Hashable`).
public enum ContentLockTarget: Sendable, Hashable {
    /// Eine Kategorie (Gruppenansichten). Die Kategorie ist bekannt, es braucht keine Zeile.
    case group(HiddenGroupKey)
    /// Ein Katalogeintrag (Film, Serie, Sender), dessen Kategorie nur über seine Zeile bekannt ist
    /// (Detailseiten — auch über Top-Shelf-Link, Trend- und Weiterschauen-Routing erreichbar).
    case channel(LockedChannelKey)
    /// Alles, was der Player bekommt: Er kennt Quelle, Art und Kennung, bei Sendern und Filmen
    /// meist auch den Gruppentitel. Eine Xtream-Episode hat keine Katalogzeile unter ihrer eigenen
    /// Kennung; ihre Serie wird über den Serientitel gefunden.
    ///
    /// `isXtreamEpisode` (B-876 PR 8): Die Kennung ist die einer **Xtream-Folge**. Sie lebt in einem anderen
    /// Nummernraum als die Serienzeilen des Katalogs (`.series` hält dort die Serien, nach Serien-Kennung
    /// geschlüsselt) und wird **nie** als Zeilenschlüssel nachgeschlagen — eine zufällig gleiche Zahl
    /// lieferte sonst die Kategorie einer fremden Serie. Die Kategorie kommt nur aus der Elternserie
    /// (`parentSeriesStreamID`), einem festgehaltenen Gruppentitel oder — nur bei alten Downloads — dem
    /// Serientitel. Ohne all das gilt „keine Zuordnung": online gesperrt, bei alten Downloads
    /// (Nutzerentscheid 5) erlaubt. Reine M3U-Folgen sind eigene Katalogzeilen und bleiben `false`.
    ///
    /// `resolvesSeriesByTitle`: Für eine Xtream-Folge, die nur ihren Serientitel kennt (Weiterschauen: der
    /// synced Fortschritt trägt keine Elternkennung). Die Serie wird in der Klammer über den **Titel**
    /// gesucht — eindeutig oder gesperrt —, nie über die Folgen-Kennung.
    ///
    /// `allowsMissingRow`: nur für lokale Downloads (Nutzerentscheid 5): Ein alter Download ohne
    /// Katalogzeile und ohne Gruppentitel bleibt abspielbar. Seit PR 8 tragen neue Downloads den
    /// Gruppentitel (`DownloadSnapshot.groupTitle`), sodass sie der Sperre ihrer Kategorie auch ohne
    /// Katalogzeile folgen. Ein Lesefehler oder eine vorhandene gesperrte Kategorie bleibt davon unberührt.
    ///
    /// `parentSeriesStreamID` (B-876 PR 7b): die Kennung der Elternserie einer Xtream-Folge. Der Resolver
    /// schlägt die Serienzeile **in seiner Klammer** nach und urteilt über deren heutige Kategorie; fehlt
    /// sie, ist die Folge gesperrt.
    case playable(
        sourceID: UUID?, kind: ChannelKind, streamID: String, groupTitle: String?, seriesTitle: String?,
        allowsMissingRow: Bool = false, parentSeriesStreamID: String? = nil, isXtreamEpisode: Bool = false,
        resolvesSeriesByTitle: Bool = false
    )

    /// Die eine Regel, woran eine Xtream-Folge zu erkennen ist: Art `.series` und entweder die Kennung der
    /// Elternserie (online) oder ein Serientitel ohne tokenstabilen Katalogschlüssel (Download; nur der
    /// M3U-Weg trägt ihn, dort ist die Folge selbst eine Katalogzeile).
    public static func isXtreamEpisode(
        kind: ChannelKind, seriesTitle: String?, normalizedStreamKey: String?, parentSeriesStreamID: String?
    ) -> Bool {
        guard kind == .series else { return false }
        return parentSeriesStreamID != nil || (seriesTitle != nil && normalizedStreamKey == nil)
    }
}

/// Antwort der Prüfung. `locked` heißt: kein Inhalt, kein Name, kein Bild.
public enum ContentLockVerdict: Sendable, Equatable {
    case allowed
    case locked
}

extension ContentLockList {
    /// Ob die Liste im gesperrten Zustand überhaupt etwas sperren kann. Ohne das ist keine
    /// Abfrage nötig (Pfad ohne Katalogzugriff).
    var canLockAnything: Bool {
        locksRecognizedAdult || !lockedGroups.isEmpty || !lockedChannels.isEmpty
    }
}
