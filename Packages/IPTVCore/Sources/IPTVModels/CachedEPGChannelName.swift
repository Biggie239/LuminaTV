import Foundation
import SwiftData

/// **Der Sendername des Programmführer-Feeds, als Weg zu seiner Kennung** (B-707).
///
/// **Warum es diese Tabelle gibt.** Sender und Sendungen finden sich über eine Kennung, die der
/// Anbieter vergibt. Bei einer der Testquellen fanden damit nur 364 von 3.010 Sendern ihr Programm
/// (12,1 %), bei der Kontrollquelle 96,5 % — der Anbieter vergibt seine Kennungen schlicht
/// unsauber. Der Anzeigename ist dann das Einzige, worüber sich beide Seiten noch zusammenführen
/// lassen. Bis B-707 hat die App diesen Namen nicht einmal gelesen.
///
/// **Warum eine eigene Tabelle und nicht ein Feld am Kanal.** Eine beim Import aufgelöste Zuordnung
/// am Kanal veraltete beim nächsten EPG-Umschwenk und verschwände beim nächsten Katalog-Umschwenk —
/// die beiden schwenken getrennt um. Sie müsste außerdem beim EPG-Import quer durch die
/// Schreibtore sechsstellige Kanalzeilen anfassen. Hier dagegen entsteht sie **im selben
/// Umschwenk wie die Sendungen**, die sie erschließt: Ein Marker schaltet beides gemeinsam um, und
/// die Zuordnung kann nie zu einer anderen Generation gehören als die Sendungen dahinter.
///
/// **Rein lokal, nie über CloudKit** — wie der gesamte Programmführer-Cache (Regel 3).
@Model
public final class CachedEPGChannelName {

    /// Der Anzeigename aus dem Feed, kanonisiert: Rand-Leerraum entfernt, Unicode-Normalform NFC.
    ///
    /// **Beides ist keine inhaltliche Bereinigung.** Der XMLTV-Standard behandelt umgebenden
    /// Leerraum als bedeutungslos, und Swift hält zwei Schreibweisen desselben Buchstabens ohnehin
    /// für gleich — ohne NFC wäre ausgerechnet die Datenbank strenger als die Sprache. Alles
    /// andere bleibt streng: keine Groß-/Kleinschreibung, keine HD-Zusätze, keine Ländervorsätze
    /// (Nutzerentscheid 2026-08-11, „ein falsches Programm ist ärgerlicher als gar keines").
    public var displayName: String = ""

    /// Die Kennung, unter der die Sendungen dieses Senders im Feed stehen — kanonisiert wie überall
    /// über `EPGChannelID.normalized`.
    public var channelTvgID: String = ""

    public var sourceID: UUID?

    /// Dieselbe Generation wie die Sendungen desselben Umschwenks (siehe Typ-Doku).
    public var generation: UUID?

    /// Drei Gleichheitsspalten für die Punktabfrage des Lesepfads; das Präfix `[sourceID,
    /// generation]` deckt zugleich die Löschwege des Generationen-Rezepts.
    ///
    /// **Ein Index auf einer neuen, leeren Tabelle kostet nichts** — anders als eine zusätzliche
    /// Spalte an `CachedChannel`, die den Aufbau über einen sechsstelligen Bestand auslöste und
    /// jeden Import-Insert verteuerte. Genau deshalb liegt die Zuordnung hier und nicht dort.
    #Index<CachedEPGChannelName>([\.sourceID, \.generation, \.displayName])

    public init(
        displayName: String, channelTvgID: String, sourceID: UUID?, generation: UUID?
    ) {
        self.displayName = displayName
        self.channelTvgID = channelTvgID
        self.sourceID = sourceID
        self.generation = generation
    }

    /// Die kanonische Form eines Feed-Namens — die einzige Stelle, an der sie entsteht.
    ///
    /// Schreib- und Lesepfad müssen buchstäblich dieselbe Form bilden; zwei Fassungen davon wären
    /// ein Fehler, der sich als „findet nichts" zeigt und an dem nichts kaputt aussieht.
    public static func canonical(_ rawName: String) -> String? {
        let getrimmt = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !getrimmt.isEmpty else { return nil }
        return getrimmt.precomposedStringWithCanonicalMapping
    }
}
