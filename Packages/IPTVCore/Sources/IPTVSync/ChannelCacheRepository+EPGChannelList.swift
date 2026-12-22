import Foundation
import SwiftData
import IPTVModels

/// **Schreib- und Löschseite der Kennungsliste** (B-905 Stufe 2, Plan §21.3 bis §21.4).
///
/// Die Werttypen (Prüfwert, Sammler, Kodierer, Leser) stehen in `EPGChannelListCodec`. Hier liegen
/// die drei Dinge, die den Store anfassen: die **eine** Einfügefunktion für Sendungen (W1), die
/// Listenzeile in Phase ② (W2) und der Löschweg der Zeilen. Gelesen wird die Tabelle hier nie.
extension ChannelCacheRepository {
    /// Test-Naht: ersetzt den Deckel von 20.000 Kennungen, damit ein Überlauf mit wenigen Zeilen
    /// herzustellen ist. Produktiv `nil`.
    @TaskLocal static var channelListLimitForTest: Int?

    /// Der Deckel, mit dem ein Lauf seinen Sammler anlegt.
    static var channelListLimit: Int { channelListLimitForTest ?? EPGChannelListPayload.entryLimit }

    /// **Die einzige Stelle, an der der Import `CachedProgramme` einfügt (W1).** Sie fügt ein und
    /// sammelt im selben Schritt die Kennung und das **geschriebene** Ende. Wer Sendungen anders
    /// einfügt, lässt die Liste hinter den Zeilen zurückbleiben und macht ein „nein" der Liste
    /// falsch — deshalb gibt es keinen zweiten Weg, und der Sammler wird nicht nachträglich gefüttert.
    ///
    /// Gesammelt wird nur, was eingefügt wird: Übersprungene (Duplikat, Aufbewahrung, Deckel,
    /// Vorschau) erreichen diese Funktion nicht. Gesammelt wird der Wert aus der Zeile selbst, also
    /// genau der geschriebene.
    func insertProgramme(_ programme: CachedProgramme, collector: inout EPGChannelListCollector) {
        modelContext.insert(programme)
        collector.note(programme.channelTvgID, stop: programme.stop)
    }

    /// Schreibt die Listenzeile — **am Ende des Schreibblocks von Phase ②**, unter der
    /// Staging-Generation, und danach nie wieder geändert (W2). Auch ohne Sendungen entsteht eine
    /// gültige Liste mit `entryCount` 0. Nach einem Überlauf entsteht **keine** Zeile (W7), nur eine
    /// Logzeile ohne Kennungen.
    ///
    /// Ohne eigenes `save()`: Der Umschwenk speichert unmittelbar danach (`Task.checkCancellation`,
    /// dann `saveUnlessResetting`), und bis dahin räumt `rollback()` bzw. der Löschweg der
    /// Staging-Generation die Zeile mit.
    func insertChannelList(_ collector: EPGChannelListCollector, sourceID: UUID, generation: UUID) {
        guard let payload = collector.payload() else {
            logEPGChannelListOverflow(limit: collector.limit)
            return
        }
        modelContext.insert(
            CachedEPGChannelList(
                sourceID: sourceID, generation: generation, formatVersion: payload.formatVersion,
                entryCount: payload.entryCount, entries: payload.entries
            )
        )
    }

    /// Die Listenzeilen einer Quelle, restlos — für die Quellen-Löschung. Wohnt bei den übrigen
    /// EPG-Löschwegen, damit, wer dort einen Weg ergänzt, die anderen daneben sieht. Kein
    /// Altpool-Prädikat: Der Altpool hat nie eine Liste.
    func deleteEPGChannelLists(sourceID: UUID) throws {
        try modelContext.delete(
            model: CachedEPGChannelList.self, where: #Predicate { $0.sourceID == sourceID }
        )
    }

    /// Die Listenzeilen aller **anderen** Generationen der Quelle — die eine Stelle für Vorlauf (①) und
    /// beide Nachlaufvarianten. Ein Prädikat genügt: `generation` ist nicht optional,
    /// die `NULL != 'G'`-Falle der Sendungen gibt es hier nicht; ein Altpool-Prädikat auch nicht.
    func deleteEPGChannelLists(sourceID: UUID, exceptGeneration generation: UUID) throws {
        try modelContext.delete(
            model: CachedEPGChannelList.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation != generation }
        )
    }

    /// Der Deckel hat gegriffen. Nur Zahlen: Kennungen kommen aus einer fremden Datei und gehören
    /// nicht ins Protokoll (ADR 0002), und die lokale Quellenkennung wird nicht ausgegeben.
    func logEPGChannelListOverflow(limit: Int) {
        epgDiagnosticsLogger.error("epg-channel-list-overflow limit=\(limit, privacy: .public)")
    }
}
