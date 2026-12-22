import Foundation
import SwiftData
import IPTVModels

/// Der Austausch der Gruppenzeilen in einem Speichervorgang (B-908 F1a) — ausgelagert aus
/// `ChannelGroupDirectory.swift` (file_length-Cap, T-007-Muster). Genutzt von beiden Heilern
/// (`ChannelGroupHeal.swift`, `SeriesDirectoryReheal.swift`).
extension ChannelCacheRepository {
    /// **Austausch der Gruppenzeilen einer (Quelle, Art, Generation) in EINEM Speichervorgang
    /// (B-908 F1a).** Liest die vorhandenen Zeilen der Generation, merkt sie zum Löschen vor und
    /// fügt die neuen ein. **Es wird hier nicht gespeichert:** Der Aufrufer speichert danach genau
    /// einmal, und erst dieses `save()` macht Löschung und Neuanlage gemeinsam sichtbar. Ein Leser
    /// auf einem anderen Kontext sieht damit entweder den alten oder den neuen Zeilensatz, nie
    /// keinen — und genau „keine Gruppenzeilen" ließe die Erwachsenen-Erkennung des
    /// Generationsfilters stumm offen (B-908 §20, E7). Der frühere Weg löschte auf Store-Ebene
    /// sofort und fügte erst beim nächsten Speichern wieder ein.
    ///
    /// Nur die eigene Generation (B-612 PR 2): Schreiber ohne Schreibtor dürfen nie fremdes
    /// Staging anfassen. `generation == nil` trifft in SwiftData den `IS NULL`-Fall.
    ///
    /// Gibt die **korrigierte Zusammenfassung** zurück, also genau das, was nach dem Speichern aus
    /// dem Store zu lesen ist (inklusive `adultChannelCount`, siehe `carriedAdultCounts`).
    ///
    /// **Fehlerpfad (B-908 A3):** Das Lesen steht vor der ersten Vormerkung und wirft folgenlos;
    /// danach gibt es hier nichts Werfendes mehr. Wer zwischen diesem Aufruf und dem `save()` noch
    /// etwas Werfendes tut, muss bei Fehlern `rollback()` rufen — sonst bliebe die Vormerkung im
    /// langlebigen Kontext liegen und ein sachfremdes `save()` schriebe sie mit.
    func replaceGroupRowsPending(
        sourceID: UUID, kind: ChannelKind, generation: UUID?, counts: [String?: Int]
    ) throws -> [ChannelGroupSummary] {
        let oldRows = try modelContext.fetch(ChannelGroupFetch.ofSource(
            sourceID: sourceID, kind: kind, generation: generation
        ))
        let adult = Self.carriedAdultCounts(oldRows: oldRows, newCounts: counts)
        for row in oldRows { modelContext.delete(row) }
        for (groupTitle, count) in counts {
            modelContext.insert(CachedChannelGroup(
                sourceID: sourceID, kind: kind, groupTitle: groupTitle, channelCount: count,
                generation: generation, adultChannelCount: adult[groupTitle] ?? 0
            ))
        }
        return Self.groupSummaries(sourceID: sourceID, counts: counts, adult: adult)
    }

    /// Dieselbe korrigierte Zusammenfassung **ohne** Vormerkung — für die Ausweichpfade der
    /// Heiler, die nicht schreiben (Import dazwischen), aber dasselbe Ergebnis liefern sollen.
    func correctedGroupSummaries(
        sourceID: UUID, kind: ChannelKind, generation: UUID?, counts: [String?: Int]
    ) throws -> [ChannelGroupSummary] {
        let oldRows = try modelContext.fetch(ChannelGroupFetch.ofSource(
            sourceID: sourceID, kind: kind, generation: generation
        ))
        return Self.groupSummaries(
            sourceID: sourceID, counts: counts,
            adult: Self.carriedAdultCounts(oldRows: oldRows, newCounts: counts)
        )
    }

    private static func groupSummaries(
        sourceID: UUID, counts: [String?: Int], adult: [String?: Int]
    ) -> [ChannelGroupSummary] {
        counts.map { groupTitle, count in
            ChannelGroupSummary(
                sourceID: sourceID, groupTitle: groupTitle, channelCount: count,
                adultChannelCount: adult[groupTitle] ?? 0
            )
        }
    }

    /// Das Erkennungs-Urteil wandert über den Austausch mit (B-908 A2). Ein Kanal trägt kein
    /// eigenes Anbieter-Kennzeichen, neu zählen geht also nicht:
    /// - **Unveränderte Gruppengröße:** der genaue Altwert bleibt.
    /// - **Sonst:** Mehrheitsregel des Klassifizierers — war die Kategorie vorher über das
    ///   Kennzeichen erkannt (`adult * 2 > count`), zählt jetzt jeder Kanal, sonst keiner.
    /// - **Alt-Dubletten** (doppelte Zeilen derselben Kategorie): Eine erkannte Zeile genügt.
    /// - Neue Kategorie ohne Altzeile: 0 („unbekannt").
    static func carriedAdultCounts(
        oldRows: [CachedChannelGroup], newCounts: [String?: Int]
    ) -> [String?: Int] {
        func recognized(_ row: CachedChannelGroup) -> Bool {
            row.channelCount > 0 && row.adultChannelCount * 2 > row.channelCount
        }
        var rowsByTitle: [String?: [CachedChannelGroup]] = [:]
        for row in oldRows { rowsByTitle[foldEmptyGroupTitle(row.groupTitle), default: []].append(row) }
        var result: [String?: Int] = [:]
        for (title, count) in newCounts {
            guard let rows = rowsByTitle[title],
                  let representative = rows.first(where: recognized) ?? rows.first else {
                result[title] = 0
                continue
            }
            if representative.channelCount == count {
                result[title] = representative.adultChannelCount
            } else {
                result[title] = recognized(representative) ? count : 0
            }
        }
        return result
    }
}
