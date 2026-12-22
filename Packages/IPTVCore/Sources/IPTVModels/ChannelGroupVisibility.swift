import Foundation

/// Sichtbarkeitsregel für Anbieter-Gruppen. Mit mindestens zwei führenden `#` markierte Gruppen bleiben im lokalen
/// Cache erhalten, werden aber in der App nicht als Kategorie oder Inhalt angeboten.
public enum ChannelGroupVisibility {
    /// Anbieter können ganze Kategorien mit mindestens zwei führenden `#` aus der App ausblenden.
    /// Ein einzelnes `#` ist kein Ausblende-Marker und bleibt deshalb sichtbar.
    /// Führende Leerzeichen werden toleriert, weil sie in Playlist-Metadaten häufig unbeabsichtigt
    /// vorkommen und den Marker nicht unwirksam machen sollen.
    public static func isVisibleGroupTitle(_ groupTitle: String?) -> Bool {
        guard let groupTitle else { return true }
        return !groupTitle.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("##")
    }
}
