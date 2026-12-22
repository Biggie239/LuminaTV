import Foundation
import SwiftData
import IPTVModels

/// Batch-Lookup für die Dreifach-Filter-Form streamID+sourceID+kind (B-472): EINE `IN`-Abfrage
/// statt N Punktabfragen — zusammen mit dem (sourceID, kind, streamID)-Composite-Index
/// (`CachedChannel`) wird daraus eine Serie von Index-Seeks statt N Teiltabellen-Scans
/// (Beleg: B-471/B-472). Der Index trägt nur,
/// solange die Generation nicht im Prädikat steht (B-934): `ChannelFetch.rowsByStreamIDs` filtert sie danach.
///
/// Synchron auf dem Kontext des AUFRUFERS — MainActor-Views übergeben ihren `modelContext`
/// (die Home-Joins laufen im Body-Pfad), Aktoren ihren eigenen Kontext (`FavoriteChannelLookup`).
/// Der Kontext überquert dabei nie eine Isolations-Grenze (synchroner Aufruf, kein Transfer).
///
/// Liefert standardmäßig alle SICHTBAREN Treffer-Zeilen: M3U-Duplikate (dieselbe Stream-URL in
/// mehreren Gruppen) bleiben erhalten, solange ihre Gruppe sichtbar ist. Schlüsselung („erste
/// Zeile gewinnt") bzw. Gruppen-Präferenz übernimmt der Aufrufer, weil beide Bedarfe existieren
/// (Home-Join vs. Entdecken/Suche).
///
/// **Der Rohmodus (`includingSourceHidden`) hat eine Invariante, keine Namensliste.** Er ist
/// zulässig, solange er nicht darüber entscheidet, OB etwas erscheint. Das trifft auf zwei
/// Aufrufer-Klassen zu:
/// ① gebündelte Sichtbarkeits**entscheidungen**, die einen fehlenden sichtbaren Treffer von einem
/// bewusst ausgeblendeten unterscheiden müssen (Serien-Weiterschauen), und
/// ② reine **Dekoration** von Zeilen, deren Sichtbarkeit eine andere Tabelle entscheidet und deren
/// Identität dort bereits sichtbar ist (Downloads-Liste, B-677: Der Titel steht aus dem Download
/// selbst da; der Nachschlag holt nur das Bild dazu).
/// Verboten bleibt, was diese Grenze überschreitet: ein Grid, eine Suche oder eine Reihe, die ihre
/// Zeilen AUS diesem Ergebnis bildet, würde ausgeblendete Inhalte sichtbar machen.
public enum CachedChannelLookup {
    /// Teilstück-Größe der `IN`-Prädikate: pathologische Mengen
    /// (z. B. tausende Sync-Favoriten — genau der Zustand, den `favoriteLookupCap` deckelt)
    /// dürfen kein einzelnes Riesen-Statement bauen — SQLite begrenzt die Variablenzahl pro
    /// Statement, und ein abgelehntes Statement würde über die `try?`-Politik unten das
    /// GESAMTE Ergebnis leeren statt gültige Zeilen zu liefern. 500 liegt weit unter jedem
    /// Limit; für normale Bestände (Dutzende IDs) bleibt es bei EINER Abfrage.
    private static let chunkSize = 500

    /// **Der Nachschlag mit Sperr-Urteil** (B-876 PR 7a/7b, Schicht B): `locks` ist Pflicht und hat
    /// bewusst keinen Vorgabewert, damit der Compiler jede Aufrufstelle zwingt, den Sperrstand zu
    /// benennen. Die Zeilen und das Urteil stammen aus derselben Konsistenz-Klammer und derselben
    /// Generation; eine Zeile aus einer gesperrten Kategorie (oder ein einzeln gesperrter Sender)
    /// kommt nie zurück. Der Aufrufer bekommt also nie eine Zeile, die er gegen eine fremde Menge
    /// prüfen müsste.
    ///
    /// **Ohne greifende Sperre** (`.off`, `.unlocked`) ist das exakt die bisherige Komfort-Politik:
    /// ein Lesefehler lässt Zeilen schlicht aus (leer statt Wurf), keine zusätzliche Abfrage.
    /// Durch das Chunking kostet ein Fehler dabei nur SEIN Teilstück. Eingaben werden dedupliziert
    /// (`IN` ist ohnehin ein Mengen-Test); die Reihenfolge ist die der Playlist (`importOrder`, dann Kennung).
    /// `includingSourceHidden` folgt der Invariante in der Typ-Doku oben.
    ///
    /// **Unter greifender Sperre** (`.enforced`, `.lockEverything`) **wirft** er bei einem
    /// Lesefehler: Ein verschlucktes Teilstück sähe sonst wie „nicht gefunden" aus, und der Aufrufer
    /// fiele auf eine ungeprüfte Zeile zurück. „Alles gesperrt" liest nichts und liefert leer.
    public static func channels(
        in context: ModelContext,
        streamIDs: [String],
        sourceID: UUID,
        kind: ChannelKind,
        locks: ContentLockSnapshot,
        includingSourceHidden: Bool = false
    ) throws -> [CachedChannel] {
        guard !streamIDs.isEmpty else { return [] }
        guard locks.isEnforcing else {
            return unlockedChannels(
                in: context, streamIDs: streamIDs, sourceID: sourceID, kind: kind,
                includingSourceHidden: includingSourceHidden
            )
        }
        return try channels(
            in: context, streamIDs: streamIDs,
            read: LockedRead(sourceID: sourceID, kind: kind, locks: locks),
            includingSourceHidden: includingSourceHidden
        )
    }

    /// Die bisherige Komfort-Fassung ohne Urteil (nur für nicht greifende Stände).
    private static func unlockedChannels(
        in context: ModelContext, streamIDs: [String], sourceID: UUID, kind: ChannelKind,
        includingSourceHidden: Bool
    ) -> [CachedChannel] {
        let uniqueIDs = Array(Set(streamIDs))
        // Die Konsistenz-Klammer liegt um ALLE Teilstücke (B-612), nicht um jedes einzelne: Sonst
        // könnten zwei Teilstücke derselben Anfrage aus verschiedenen Generationen stammen und
        // dieselbe Sendung doppelt liefern. Das äußere `try?` fängt, was die Klammer selbst wirft:
        // `inconsistentRead` und einen Fehlschlag der Marker-Lesung. Beides endet in einem leeren
        // Ergebnis — dieser Join ist Komfort-Anzeige, kein Kernpfad.
        let scoped = try? ChannelFetch.readConsistently(
            sourceID: sourceID, kind: kind, in: context
        ) { activeGeneration in
            channels(
                in: context, uniqueStreamIDs: uniqueIDs, sourceID: sourceID, kind: kind,
                activeGeneration: activeGeneration, includingSourceHidden: includingSourceHidden
            )
        }
        return scoped ?? []
    }

    /// Mit der gesperrten Lesung als Wert (Testnaht der Marker-Lesung, s. `LockedRead`).
    static func channels(
        in context: ModelContext, streamIDs: [String], read: LockedRead,
        includingSourceHidden: Bool = false
    ) throws -> [CachedChannel] {
        guard !streamIDs.isEmpty else { return [] }
        if case .lockEverything = read.locks { return [] }
        let uniqueIDs = Array(Set(streamIDs))
        return try read.run(in: context) { activeGeneration, filter in
            let rows = try channelsThrowing(
                in: context, uniqueStreamIDs: uniqueIDs,
                scope: ChannelFetch.Scope(
                    sourceID: read.sourceID, kind: read.kind, activeGeneration: activeGeneration
                ),
                includingSourceHidden: includingSourceHidden
            )
            return rows.filter { filter.allows(streamID: $0.streamID, groupTitle: $0.groupTitle) }
        }
    }

    /// **Dieselbe Materialisierung, aber INNERHALB einer bereits offenen Konsistenz-Klammer**
    /// (B-782).
    ///
    /// **Warum es diese zweite Fassung gibt.** Wer erst scannt und danach über die öffentliche
    /// Fassung oben materialisiert, hat ZWEI in sich konsistente Lesevorgänge — und die sind
    /// zusammen gerade nicht konsistent. Schaltet ein Import dazwischen die sichtbare Generation
    /// um, kommen die Treffer-Identitäten aus dem alten Bestand und die materialisierten Zeilen
    /// aus dem neuen: Das Ergebnis ist im günstigen Fall kürzer als der Scan hergab, im
    /// ungünstigen leer — und selbst wenn alle Identitäten auflösen, stammt die REIHENFOLGE dann
    /// aus dem einen und der INHALT aus dem anderen Bestand.
    ///
    /// **Der Aufrufer muss die Generation aus derselben Klammer übergeben, in der er gescannt
    /// hat.** Genau deshalb ist sie hier ein Parameter und wird nicht selbst gelesen: Wer sie sich
    /// hier holte, hätte den Fehler nur eine Ebene tiefer wiederholt (dieselbe Begründung wie bei
    /// den Scan-Bauern in `ChannelFetch+Scans`, B-612).
    ///
    /// Modul-intern und ohne eigene Klammer — außerhalb einer solchen ist der Aufruf schlicht
    /// falsch, und die öffentliche Fassung oben ist der richtige Einstieg.
    static func channels(
        in context: ModelContext,
        uniqueStreamIDs: [String],
        sourceID: UUID,
        kind: ChannelKind,
        activeGeneration: UUID?,
        includingSourceHidden: Bool = false
    ) -> [CachedChannel] {
        // Komfort-Politik: ein gescheitertes Teilstück kostet nur sich selbst.
        (try? chunkedRows(
            in: context, uniqueStreamIDs: uniqueStreamIDs,
            scope: ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: activeGeneration),
            includingSourceHidden: includingSourceHidden,
            fetch: { (try? context.fetch($0)) ?? [] }
        )) ?? []
    }

    /// **Dieselbe gechunkte, indexgestützte Abfrage, aber ein Fehler wird geworfen** (B-826).
    /// Die Wiederherstellung des Beliebt-Abgleichs darf ein gescheitertes Teilstück nicht
    /// als „Zeile fehlt" lesen — sonst würde ein Lesefehler als fertiges Ergebnis gemerkt. Der
    /// Komfort-Lookup oben bleibt für alle anderen Aufrufer unverändert. Gleiche Regel: nur innerhalb
    /// einer offenen Konsistenz-Klammer, Generation vom Aufrufer.
    ///
    /// `fetch` ist ein Test-Zugang für einen eingespielten Lesefehler (auch in einem späteren
    /// Teilstück); die Vorgabe ist die echte Abfrage.
    static func channelsThrowing(
        in context: ModelContext,
        uniqueStreamIDs: [String],
        scope: ChannelFetch.Scope,
        includingSourceHidden: Bool = false,
        fetch: ((FetchDescriptor<CachedChannel>) throws -> [CachedChannel])? = nil
    ) throws -> [CachedChannel] {
        try chunkedRows(
            in: context, uniqueStreamIDs: uniqueStreamIDs, scope: scope,
            includingSourceHidden: includingSourceHidden,
            fetch: fetch ?? { try context.fetch($0) }
        )
    }

    /// Die gemeinsame Teilstück-Schleife beider Fassungen.
    private static func chunkedRows(
        in context: ModelContext,
        uniqueStreamIDs: [String],
        scope: ChannelFetch.Scope,
        includingSourceHidden: Bool,
        fetch: (FetchDescriptor<CachedChannel>) throws -> [CachedChannel]
    ) throws -> [CachedChannel] {
        var result: [CachedChannel] = []
        result.reserveCapacity(uniqueStreamIDs.count)
        var start = 0
        while start < uniqueStreamIDs.count {
            let chunk = Array(
                uniqueStreamIDs[start..<min(start + Self.chunkSize, uniqueStreamIDs.count)]
            )
            let rows = try ChannelFetch.rowsByStreamIDs(chunk: chunk, scope: scope, fetch: fetch)
            if includingSourceHidden {
                result.append(contentsOf: rows)
            } else {
                result.append(contentsOf: rows.filter {
                    ChannelGroupVisibility.isVisibleGroupTitle($0.groupTitle)
                })
            }
            start += Self.chunkSize
        }
        // Die Ordnung gilt über alle Teilstücke, nicht nur je Teilstück.
        return ChannelFetch.sortedByPlaylist(result)
    }
}
