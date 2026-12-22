import Foundation
import SwiftData

/// B-503: Merkt sich pro Quelle, mit welcher Version der Serien-Ableitung (`SeriesGrouping`)
/// der lokale Serienbestand (Kanal-Felder + `CachedSeries`-Verzeichnis) gebaut wurde. Ist die
/// gespeicherte Version veraltet, leitet die nächste angestoßene Heilung einmalig neu ab — so
/// heilen Bestände, deren Schlüssel mit einer älteren (z. B. `S01 E01`-blinden) Erkennung
/// entstanden sind. **Angestoßen wird sie nicht vom Lesen** (B-615), sondern vom
/// `SeriesDirectoryHealCoordinator` oder ausdrücklich über `healSeriesDirectoryIfNeeded`.
///
/// Eigenes Modell statt Feld auf `CachedSourceMeta`: dessen Zeilen-EXISTENZ trägt die
/// „auf diesem Gerät zuletzt aktualisiert"-Semantik — ein Versionsstempel dürfte dort keine
/// Zeile miterzeugen. Rein lokal (nie CloudKit), jederzeit aus dem Kanalbestand ableitbar.
@Model
public final class CachedSeriesDerivation {
    public var sourceID: UUID = UUID()
    public var version: Int = 0

    public init(sourceID: UUID, version: Int) {
        self.sourceID = sourceID
        self.version = version
    }
}
