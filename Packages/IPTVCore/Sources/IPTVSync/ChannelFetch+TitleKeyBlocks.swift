import Foundation
import SwiftData
import IPTVModels

/// Ein Block Kanalzeilen zu bis zu 50 Titelkennungen (`ChannelFetch.rowsByTitleKeys`): die Zeilen der aktiven Generation in
/// Playlist-Ordnung und die Auskunft, ob der Abruf **abgeschnitten** wurde. Nur aus einem nicht abgeschnittenen Block lässt sich
/// „keine Fassung“ beweisen; aus einem abgeschnittenen nur „die erste Fassung liegt vor dem Horizont“.
struct TitleKeyBlock {
    /// Zeilen der Generation des Aufrufers, aufsteigend nach `ChannelFetch.titleKeyOrder` (Playlist-Ordnung: `importOrder`, `streamID`, `groupTitle`).
    let rows: [CachedChannel]
    /// Das Zeilenlimit des Abrufs ist erreicht: Es können Zeilen fehlen.
    let truncated: Bool
    /// Die **letzte gelieferte** Zeile des Abrufs (aller Generationen, also auch, wenn sie nicht in `rows` steht), nur wenn abgeschnitten.
    /// Der Block ist ein Präfix der Store-Ordnung (`ChannelFetch.titleKeyOrder`): Jede **andere** gelieferte Zeile steht strikt vor
    /// dieser und ist mit allen früheren vollständig gelesen; ab dieser Zeile können Zeilen fehlen. Die Grenze ist die Zeile selbst
    /// (Identität), nicht ein nachgebauter Vergleich von Position und Kennung — so folgt sie genau der Ordnung des Stores, auch bei
    /// Gleichstand von Position und Stream-Kennung in mehreren Gruppen.
    let horizon: CachedChannel?
}

extension ChannelFetch {
    /// **Der Blockabruf** (B-908 G1a, Plan §30.r.3): die Zeilen bis zu 50 Titelkennungen einer (Quelle, Art) in **einer** Abfrage,
    /// Gegenstück zu `rowsByStreamIDs` für die Kennung statt der Stream-Kennung.
    ///
    /// **Das Prädikat kennt die Generation nicht (B-934).** Stünde sie als Gleichheit daneben, wählte SQLite ohne Statistik den
    /// breiten Generationsindex und läse den Streifen der Quelle statt der Kennungen. Das Prädikat greift deshalb über Quelle, Art und
    /// Kennung (Index `[sourceID, kindRawValue, titleKey]`); die Generation prüft diese Funktion danach in Swift. **Lesemenge:** je
    /// Kennung höchstens die Zeilen der Generationen der Quelle (aktiv, Rest, Staging) mal die Dubletten der Playlist — nie der
    /// Katalog, und nie mehr als `rowLimit`.
    ///
    /// **Ordnung vor dem Abschneiden.** Die Playlist-Ordnung steht im Descriptor (`sortBy`), nicht in Swift nach einem Limit: Wer
    /// nach einem Limit sortierte, hätte eine beliebige Teilmenge geordnet. So ist ein abgeschnittener Block ein **Präfix** der
    /// Ordnung, und `horizon` sagt genau, bis wohin er reicht.
    ///
    /// **Leere Kennungen fallen vor der Abfrage weg (K10)** — `""` heißt „wird nicht zusammengefasst“ und träfe den ganzen
    /// ungruppierten Bestand der Art. Bleibt nichts übrig, gibt es keinen Abruf. `fetch` ist die Abrufnaht (Tests zählen oder
    /// fangen den Descriptor ab).
    static func rowsByTitleKeys(
        chunk: [String], scope: Scope, rowLimit: Int, fetch: (FetchDescriptor<CachedChannel>) throws -> [CachedChannel]
    ) throws -> TitleKeyBlock {
        let keys = Array(Set(chunk.filter { !$0.isEmpty }))
        guard !keys.isEmpty, rowLimit > 0 else { return TitleKeyBlock(rows: [], truncated: false, horizon: nil) }
        let fetched = try fetch(byTitleKeysBlock(keys: keys, scope: scope, rowLimit: rowLimit))
        let generation = scope.activeGeneration
        let truncated = fetched.count >= rowLimit
        let horizon = truncated ? fetched.last : nil
        return TitleKeyBlock(rows: fetched.filter { $0.generation == generation }, truncated: truncated, horizon: horizon)
    }

    /// Nur Quelle, Art und Kennungen im Prädikat (siehe `rowsByTitleKeys`); die Generation steht bewusst nicht darin.
    private static func byTitleKeysBlock(keys: [String], scope: Scope, rowLimit: Int) -> FetchDescriptor<CachedChannel> {
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                keys.contains($0.titleKey) && $0.sourceID == sourceID && $0.kindRawValue == kindRaw
            },
            sortBy: ChannelFetch.titleKeyOrder
        )
        descriptor.fetchLimit = rowLimit
        descriptor.includePendingChanges = false
        return descriptor
    }
}
