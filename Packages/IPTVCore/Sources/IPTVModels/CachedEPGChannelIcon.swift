import Foundation
import SwiftData

/// **Das Senderlogo aus dem Programmführer-Feed, am Sender festgemacht** (B-904).
///
/// Der XMLTV-Feed beschreibt jeden Sender mit `<channel id=…><icon src=…>`. Diese Tabelle hält die
/// Adresse je Senderkennung, damit das Logo einspringen kann, wenn der Anbieter keines liefert.
///
/// **Warum eine eigene Tabelle und kein Feld an `CachedEPGChannelName` oder am Kanal.** Die
/// Namenstabelle ist nach Namen geschlüsselt, und mehrdeutige Namen werden dort gestrichen — ein
/// Icon hängt aber an der Kennung. Ein Feld am Kanal ließe die Adresse über die Schnappschüsse in
/// die Hero-Datei laufen. Hier dagegen entsteht die Zeile **im selben Umschwenk wie die
/// Sendungen**: Ein Marker schaltet Sendungen, Namen und Icons gemeinsam um.
///
/// **Rein lokal, nie über CloudKit** (Regel 3). Kein `@Attribute(.unique)` — gleiche Linie wie
/// die übrigen Cache-Tabellen; Eindeutigkeit stellt der Sammler vor dem Schreiben her.
///
/// **Lesen nur über `ProgrammeFetch`** und dessen strengen Generationsfilter. Eine Abfrage an ihm
/// vorbei mischt Reste abgebrochener Läufe ins Bild.
@Model
public final class CachedEPGChannelIcon {
    /// Die Senderkennung, kanonisiert über `EPGChannelID.normalized` — dieselbe Form wie bei den
    /// Sendungen.
    public var channelTvgID: String = ""

    /// Die gespeicherte Adresse; beim Sammeln durch `CleanHTTPAddress.sanitized` geprüft.
    public var iconURL: String = ""

    public var sourceID: UUID?

    /// Dieselbe Generation wie die Sendungen desselben Umschwenks.
    public var generation: UUID?

    /// Der Index trägt den Lesepfad (Punktabfrage je Kennung) und zugleich die Löschwege des
    /// Generationen-Rezepts über das Präfix `[sourceID, generation]`. Auf einer neuen, leeren
    /// Tabelle kostet er nichts.
    #Index<CachedEPGChannelIcon>([\.sourceID, \.generation, \.channelTvgID])

    public init(channelTvgID: String, iconURL: String, sourceID: UUID?, generation: UUID?) {
        self.channelTvgID = channelTvgID
        self.iconURL = iconURL
        self.sourceID = sourceID
        self.generation = generation
    }
}
