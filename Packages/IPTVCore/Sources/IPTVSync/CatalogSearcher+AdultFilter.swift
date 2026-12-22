import Foundation
import SwiftData
import IPTVModels

extension CatalogSearcher {
    /// Erwachsenen-Kategorien der Quellen. Die Suche und alle Lesewege der Sperre fällen ihr
    /// Urteil in der Klammer ihrer Zeilen (`GenerationLockFilter`); diese Menge fließt in keine
    /// Filterung (B-876 PR 7a).
    ///
    /// **Je Kategorie, nicht je Titel.** Ein Kennzeichen pro Titel wird nirgends gespeichert; die
    /// Erkennung (`AdultGroupClassifier`: Mehrheit `is_adult` laut Xtream oder eindeutiger Name)
    /// arbeitet auf den Gruppenzeilen. Die Abfrage ist klein — `CachedChannelGroup` hält eine Zeile
    /// je Kategorie, nicht je Kanal (Regel 7: keine Mehrkosten pro Treffer).
    ///
    /// **Faltung wie bei `HiddenGroupKey`:** Ein leerer Gruppentitel ist derselbe Eimer wie `nil`
    /// (`isVisibleEntry` faltet die Zeilenseite genauso). Sonst gilt der Titel unverändert —
    /// Groß-/Kleinschreibung und Leerraum entscheidet allein der Klassifizierer, der den Namen
    /// faltet; der Schlüssel selbst bleibt der Originaltitel, damit er die Zeilen der Kategorie
    /// exakt trifft.
    ///
    /// **Konsistenz-Klammer wie bei `ChannelGroupDirectory.groups`:** Die Gruppenzeilen werden in
    /// der sichtbaren Generation gelesen; ein Umschalten mitten im Lesen wiederholt die Abfrage.
    ///
    /// **Grenze:** Kategorien ohne Gruppenzeilen (Altbestand vor B-415, noch nicht geheilt) kennt
    /// die Suche hier nicht — die Heilung läuft beim ersten Öffnen einer Kategorieliste.
    func adultGroupKeys(visibleSourceIDs: [UUID]) throws -> Set<HiddenGroupKey> {
        var keys = Set<HiddenGroupKey>()
        for sourceID in visibleSourceIDs {
            for kind in ChannelKind.allCases {
                let rows = try ChannelFetch.readConsistently(
                    sourceID: sourceID, kind: kind, in: modelContext
                ) { activeGeneration in
                    try modelContext.fetch(ChannelGroupFetch.ofSource(
                        sourceID: sourceID, kind: kind, generation: activeGeneration
                    ))
                }
                keys.formUnion(AdultGroupKeys.adultKeys(from: rows, sourceID: sourceID, kind: kind))
            }
        }
        return keys
    }
}
