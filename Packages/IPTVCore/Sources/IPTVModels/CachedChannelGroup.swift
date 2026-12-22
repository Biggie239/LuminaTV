import Foundation
import SwiftData

/// Lokaler Aggregat-Cache: vorberechnete Kanal-Anzahl je (sourceID, kind, groupTitle) —
/// Grundlage der LiveTV-Gruppen-Navigation (B-415). Wird beim Schreiben in
/// `ChannelCacheRepository.replaceChannels(...)` aus den ohnehin im Speicher vorliegenden DTOs
/// mitgepflegt (kein Extra-Scan über den vollen Kanal-Bestand) — der teure Read-Time-Scan über
/// zehntausende `CachedChannel`-Zeilen entfällt dadurch auf dem Lesepfad (`liveGroups`), der nur
/// noch die (kleine) Gruppen-Tabelle liest.
///
/// NICHT über CloudKit synchronisiert — reiner, aus `CachedChannel` ableitbarer Cache (Quelle der
/// Wahrheit bleibt `CachedChannel`; diese Tabelle ist jederzeit neu berechenbar, siehe
/// Selbstheilungs-Pfad in `ChannelGroupDirectory.liveGroups`).
@Model
public final class CachedChannelGroup {
    // Bewusst OHNE Index, auch nach B-612: Diese Tabelle hält eine Zeile je Gruppe, nicht je
    // Kanal — sie ist um Größenordnungen kleiner als der Kanalbestand, und der zusätzliche
    // Generations-Filter ist auf ihr ein billiger Rest-Filter. Ein Index würde hier nur den
    // Schreibvorgang verteuern, den das Umschalten ohnehin verdoppelt.
    public var sourceID: UUID?
    /// Gespeicherte Roh-Form von `kind` — analog zu `CachedChannel.kindRawValue` (`#Predicate`
    /// kann keine Enums vergleichen, daher wird per `kindRawValue` gefiltert).
    public var kindRawValue: String = ChannelKind.live.rawValue
    /// `nil` = „Ohne Gruppe"-Sammel-Bucket.
    public var groupTitle: String?
    public var channelCount: Int = 0
    /// Wie viele Einträge der Anbieter als Erwachsenen-Inhalt kennzeichnet (Xtream `is_adult`).
    /// Additiv mit Vorgabe 0: Zeilen aus M3U, aus der Selbstheilung und aus älteren Importen
    /// kennen das Kennzeichen nicht — dort trägt allein der Gruppenname
    /// (`AdultGroupClassifier`). Gefüllt wird das Feld erst mit der nächsten Aktualisierung.
    public var adultChannelCount: Int = 0
    /// Generation dieser Zeile (B-612) — Bedeutung wie `CachedChannel.generation`.
    ///
    /// **Warum diese Tabelle die Generation zwingend mitträgt:** Der Schreibpfad pflegt sie im
    /// selben Vorgang wie die Kanäle. Bliebe sie beim Ersetzen an Ort und Stelle, gäbe es weiterhin
    /// ein Fenster, in dem frische Kanäle neben alten Gruppenzeilen sichtbar sind — und genau das
    /// ist der Fehler aus B-611 ①, den das Umschalten beseitigen soll. Erst wenn Kanäle, Gruppen
    /// und Serien am selben Marker hängen, ist der Umschwenk über den ganzen sichtbaren Katalog
    /// unteilbar.
    public var generation: UUID?

    public var kind: ChannelKind {
        get { ChannelKind(rawValue: kindRawValue) ?? .live }
        set { kindRawValue = newValue.rawValue }
    }

    public init(
        sourceID: UUID?, kind: ChannelKind = .live, groupTitle: String? = nil, channelCount: Int = 0,
        generation: UUID? = nil, adultChannelCount: Int = 0
    ) {
        self.adultChannelCount = adultChannelCount
        self.sourceID = sourceID
        self.kindRawValue = kind.rawValue
        self.groupTitle = groupTitle
        self.channelCount = channelCount
        self.generation = generation
    }
}
