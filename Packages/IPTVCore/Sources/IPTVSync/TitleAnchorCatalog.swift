import Foundation
import SwiftData
import IPTVModels

/// Was der Katalog über **eine Stream-Kennung** sagt (B-908 P4a, Plan §21.3 und §22.7).
struct TitleStreamAnchor: Equatable, Sendable {
    /// Die Kennung, **nur wenn alle** Zeilen des Streams dieselbe nicht leere Kennung tragen — sonst
    /// `nil` (uneindeutig oder leer). Ob der Kennungs-Stempel der Quelle aktuell ist, prüft der Aufrufer.
    let titleKey: String?
    /// **Streng frei:** alle Zeilen des Streams — auch die in anderen Kategorien — sind vom Filter der
    /// Klammer erlaubt. Das ist das Eintrags-Urteil des Resolvers („gesperrt, sobald eine Zeile des
    /// Streams gesperrt ist"), nicht das Zeilen-Urteil der Fassungsliste.
    let isFree: Bool
}

/// Die Auflösung von Stream-Kennungen gegen den Katalog — **gebündelt** über `ChannelFetch.rowsByStreamIDs`
/// und **innerhalb** der `LockedRead`-Klammer des Aufrufers, aus deren Generation und Filter.
///
/// Gegenüber der Vorlage im Archivzweig gilt: keine Auflösung je Anker,
/// kein `nil` als Schlüssel einer Menge (eine leere Kennung zählt als „keine Kennung", nicht als
/// zweiter Wert), und ein Stream ohne Zeile steht **nicht** im Ergebnis (er ist nie „frei").
enum TitleAnchorCatalog {
    /// Höchstens so viele Kennungen je Abruf (`rowsByStreamIDs` ist „ungedeckelt, begrenzt durch den
    /// Aufrufer"); die Fassungsliste hat höchstens 24 Einträge plus den Einstieg.
    static let chunkSize = 50

    static func resolve(
        streamIDs: [String], scope: ChannelFetch.Scope, filter: GenerationLockFilter, in context: ModelContext
    ) throws -> [String: TitleStreamAnchor] {
        var unique: [String] = []
        var seen = Set<String>()
        for id in streamIDs where seen.insert(id).inserted { unique.append(id) }
        var rowsByStream: [String: [CachedChannel]] = [:]
        var index = 0
        while index < unique.count {
            try Task.checkCancellation()
            let chunk = Array(unique[index..<min(index + chunkSize, unique.count)])
            for row in try ChannelFetch.rowsByStreamIDs(chunk: chunk, scope: scope, fetch: { try context.fetch($0) }) {
                rowsByStream[row.streamID, default: []].append(row)
            }
            index += chunkSize
        }
        var result: [String: TitleStreamAnchor] = [:]
        for (streamID, rows) in rowsByStream {
            // Eine M3U-Folge trägt ihre Kennung im Verzeichnis (P4c); hier gilt sie als „ohne Kennung".
            let keys = Set(rows.map { $0.seriesKey == nil ? $0.titleKey : "" })
            let key = keys.count == 1 ? keys.first.flatMap { $0.isEmpty ? nil : $0 } : nil
            let free = rows.allSatisfy { filter.allows(streamID: $0.streamID, groupTitle: Self.folded($0.groupTitle)) }
            result[streamID] = TitleStreamAnchor(titleKey: key, isFree: free)
        }
        return result
    }

    /// Ein leerer Gruppentitel ist derselbe Eimer wie `nil` (`GenerationLockFilter.allows` faltet ihn
    /// ebenfalls; hier einmal zentral, wie in `TitleVersionLookup`).
    private static func folded(_ groupTitle: String?) -> String? {
        groupTitle.flatMap { $0.isEmpty ? nil : $0 }
    }
}
