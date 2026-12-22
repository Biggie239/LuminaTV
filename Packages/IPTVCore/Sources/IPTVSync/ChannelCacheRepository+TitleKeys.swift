import Foundation
import IPTVModels

/// **Die Titel-Kennungen des Imports** (B-908, Plan 3.3) — die Brücke zwischen den Zeilen des
/// Katalogs und der reinen Zuordnung `TitleGrouping.assign`. Import und `TitleKeyReheal` bauen ihre
/// Eingabe über dieselbe Funktion (`groupingEntry`), damit eine Zeile nie je nach Weg eine andere
/// Kennung bekommt.
extension ChannelCacheRepository {

    /// Der Eintrag einer Katalogzeile für die Gruppierung.
    ///
    /// **Die Quellenart ist hier kein Parameter, und das ist Absicht:** `TitleGroupingEntry` lässt
    /// nur bei Xtream eine Nummer gelten. Nur Xtream-Zeilen tragen aber überhaupt eine
    /// `providerTMDBID` — bei M3U ist sie immer `nil`. „Hat eine Nummer" und „ist Xtream" sind
    /// damit gleichwertig, und der Import muss die Quelle dafür nicht nachschlagen.
    ///
    /// `isEpisodeRow` ist die M3U-Folgenzeile einer Serie (`seriesKey != nil`): sie bleibt immer
    /// ohne Kennung (Plan 3.2.5), ihre Serie führt das Verzeichnis.
    static func groupingEntry(
        name: String, providerTMDBID: Int?, kind: ChannelKind, seriesKey: String?
    ) -> TitleGroupingEntry {
        TitleGroupingEntry(
            name: name, number: providerTMDBID, kind: kind,
            sourceKind: providerTMDBID == nil ? .m3uURL : .xtream,
            isEpisodeRow: seriesKey != nil
        )
    }

    /// Je Eintrag genau eine Kennung, in derselben Reihenfolge. Film und Serie werden **getrennt**
    /// zugeordnet: Eine Identität gilt immer je (Quelle, Art), ein Film und eine Serie gleichen
    /// Namens sind nie Fassungen voneinander. Live bleibt leer.
    ///
    /// Reine Rechnung über den im Speicher liegenden Bestand der Lieferung (der Import hält ihn
    /// ohnehin vollständig); kein I/O.
    static func titleKeys(for channels: [CachedChannelDTO]) -> [String] {
        var keys = [String](repeating: TitleIdentity.none, count: channels.count)
        for kind in [ChannelKind.vod, .series] {
            var indices: [Int] = []
            var entries: [TitleGroupingEntry] = []
            for (index, dto) in channels.enumerated() where dto.kind == kind {
                indices.append(index)
                entries.append(groupingEntry(
                    name: dto.name, providerTMDBID: dto.providerTMDBID, kind: kind,
                    seriesKey: dto.seriesKey
                ))
            }
            guard !entries.isEmpty else { continue }
            for (position, key) in TitleGrouping.assign(entries).enumerated() {
                keys[indices[position]] = key
            }
        }
        return keys
    }

    /// Die Kennungen der Zeilen des M3U-Serienverzeichnisses (`CachedSeries.displayTitle`), in der
    /// Reihenfolge der Eingabe. Das Verzeichnis trägt nie eine TMDB-Nummer; es entstehen nur
    /// `n:`-Kennungen, und eine Serie ohne Jahr im Titel bleibt leer (Plan 3.2.5).
    static func directoryTitleKeys(displayTitles: [String]) -> [String] {
        TitleGrouping.assign(displayTitles.map {
            groupingEntry(name: $0, providerTMDBID: nil, kind: .series, seriesKey: nil)
        })
    }
}
