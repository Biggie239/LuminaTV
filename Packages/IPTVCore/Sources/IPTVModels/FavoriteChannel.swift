import Foundation
import SwiftData

@Model
public final class FavoriteChannel {
    public var id: UUID = UUID()
    public var channelStreamID: String = ""
    public var sourceID: UUID?             // ID-Verweis statt @Relationship
    /// Teil der Favoriten-Identität: Xtream vergibt Live-/VOD-/Serien-IDs
    /// in GETRENNTEN Nummernkreisen — `streamID` allein kollidiert quer über die Kinds
    /// (Kanal 42, Film 42 und Serie 42 können koexistieren). Raw-String statt Enum wegen der
    /// `#Predicate`-Enum-Limitation (Muster `CachedChannel.kindRawValue`); additiv mit Default
    /// (synced Modell — CloudKit erlaubt nur additive Änderungen); echte Altdaten existieren
    /// nicht, die Favoriten-Bedienung entsteht erst mit PR #24.
    public var kindRawValue: String = ChannelKind.live.rawValue
    public var sortIndex: Int = 0
    public var addedAt: Date = Date()
    /// B-463: M3U-Serienfavorit — referenziert eine SERIE innerhalb der Quelle über den
    /// normalisierten Serienschlüssel plus Gruppen-Scope statt einer Episoden-`streamID`
    /// (`channelStreamID` bleibt dann leer; es existiert kein Kanal-Datensatz). Beide Felder
    /// additiv mit Default `nil` (synced Modell — CloudKit erlaubt nur additive Änderungen);
    /// Kanal-/Film-/Episoden- und Xtream-Serienfavoriten tragen weiterhin `nil`.
    public var seriesKey: String?
    /// Gruppen-Scope des Serienfavoriten — Sprach-/Qualitätsvarianten in verschiedenen Gruppen
    /// bleiben getrennte Favoriten (Identitäts-Konzept B-463).
    public var seriesGroupTitle: String?
    /// B-614: Rückverweis auf die Episoden-`streamID`, aus der `migrateLegacyEpisodeFavorites`
    /// diese Serien-Identität abgeleitet hat.
    ///
    /// **Warum das aufgehoben wird.** Die Migration löscht `channelStreamID` beim Umschreiben —
    /// genau daran erkannte sie ihre Kandidaten. Ohne Rückverweis war eine umgeschriebene Zeile
    /// endgültig: Benennt der Anbieter später eine Gruppe um oder ändert sich die Ableitung des
    /// Serienschlüssels, zeigt der Favorit ins Leere, fällt aus der Anzeige und **nichts** holt
    /// ihn zurück. Das passiert ohne jede Nebenläufigkeit, allein durch Zeitablauf.
    ///
    /// Mit dem Rückverweis kann die Migration eine solche Zeile wiederfinden und nachziehen. Das
    /// macht auch das Import-Rennen harmlos: Eine gegen einen veralteten Bestand aufgelöste Zeile
    /// korrigiert sich beim nächsten Lauf selbst, statt dauerhaft falsch zu bleiben.
    ///
    /// Additiv mit Default `nil` (synced Modell — CloudKit erlaubt nur additive Änderungen). Echte
    /// `toggleSeries`-Favoriten tragen `nil` und werden von der Migration nie angefasst. **Kein
    /// Lesepfad wertet dieses Feld aus** — es dient allein der Migration.
    public var migratedFromStreamID: String?
    /// DEPRECATED (B-440, PR #66): Profil-Scoping ist durch die aktive Quelle abgelöst — nicht mehr
    /// gelesen/geschrieben (immer `nil`). Bleibt nur, damit das CloudKit-synced Schema gegenüber
    /// Bestands-Stores unverändert bleibt (wie `Source.lastRefreshedAt`).
    public var profileID: UUID?
    /// **Titel-Kennung** (B-908 P3, Plan 3.5/§19 K1): die Kennung des Titels, zu dem dieser Favorit
    /// gehört. Additiv und optional (synced Modell, Regel 5); alte Builds ignorieren das Feld und
    /// sehen den Favoriten weiter als Fassung (`channelStreamID` bzw. Serienschlüssel = Anker).
    /// Nur leere Kennungen werden gestempelt, eine gesetzte wird nie überschrieben.
    /// Schreibzugriff nur über den Trichter `SyncedTitleFields` (Plan §21.2).
    public internal(set) var titleKey: String?

    public var kind: ChannelKind {
        get { ChannelKind(rawValue: kindRawValue) ?? .live }
        set { kindRawValue = newValue.rawValue }
    }

    public init(
        channelStreamID: String,
        sourceID: UUID? = nil,
        kind: ChannelKind = .live,
        sortIndex: Int = 0,
        seriesKey: String? = nil,
        seriesGroupTitle: String? = nil
    ) {
        self.channelStreamID = channelStreamID
        self.sourceID = sourceID
        self.kindRawValue = kind.rawValue
        self.sortIndex = sortIndex
        self.addedAt = Date()
        self.seriesKey = seriesKey
        self.seriesGroupTitle = seriesGroupTitle
    }
}
