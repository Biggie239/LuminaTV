import Foundation
import SwiftData

/// Was ein Durchlauf über `forEachRowEagerly` nach einer Zeile tun soll.
enum EagerScanStep {
    /// Mit der nächsten Zeile weitermachen.
    case next
    /// Den Durchlauf beenden (entspricht `break` in einer `for`-Schleife).
    case stop
}

extension ModelContext {

    /// **Durchläuft das Ergebnis eines Abrufs in Stücken, die jeweils SOFORT vollständig geladen
    /// werden** (B-999) — der Ersatz für `fetch(_:batchSize:)` auf den Katalog-Tabellen.
    ///
    /// **Warum nicht `fetch(_:batchSize:)`:** Ein gebatchter Abruf liefert zunächst nur Kennungen;
    /// die Zeilendaten eines Stücks holt SwiftData erst, wenn die Schleife es erreicht. Räumt ein
    /// Import in genau dieser Zeit die alte Generation per Massenlöschung (`delete(model:where:)`,
    /// wirkt sofort im Store), findet das Nachladen die Zeile nicht mehr — und SwiftData beendet den
    /// Prozess hart (`swift_dynamicCastFailure` in `_KKMDBackingData.getValue`). Kein `try`, kein
    /// `catch` fängt das ab. Die Nachprüfung in `ChannelFetch.retryingOnGenerationChange` läuft erst
    /// NACH dem Lesen und kommt dafür zu spät. So geschehen am 2026-12-21 im Trend-Abgleich
    /// (TestFlight 2.0 (42)).
    ///
    /// **Wie dieser Weg es vermeidet:** Die Kennungen werden vorab in der Reihenfolge des
    /// Deskriptors gelesen (wie beim gebatchten Abruf), jedes Stück danach mit EINER Abfrage samt
    /// Werten geholt. Nach dieser Abfrage greift keine Zeile mehr auf den Store zu. Eine
    /// zwischenzeitlich gelöschte Zeile fehlt im Stück einfach und wird übersprungen; der Aufrufer
    /// erkennt den Umschwenk wie bisher an der Marker-Nachprüfung und liest neu.
    ///
    /// **`propertiesToFetch` wird übernommen.** Der Rumpf darf deshalb nur die dort genannten
    /// Felder lesen — jedes andere Feld würde nachgeladen und öffnete dieselbe Lücke wieder.
    /// Dieselbe Bedingung galt schon für den gebatchten Abruf.
    ///
    /// Die Reihenfolge entspricht `descriptor.sortBy`, `fetchLimit` und `fetchOffset` gelten für
    /// die Kennungs-Abfrage.
    ///
    /// **`limit` ist das Lesebudget des Aufrufers** (sein Scan-Deckel): Mehr Kennungen als dieses
    /// Budget werden gar nicht erst gelesen, auch nicht vorab. Fehlen Zeilen durch eine
    /// zwischenzeitliche Löschung, liefert der Durchlauf entsprechend weniger; das ist genau der
    /// Fall, in dem die Marker-Nachprüfung des Aufrufers ohnehin neu liest. Wer prüfen will, ob es
    /// MEHR als n Zeilen gibt, übergibt `overBudgetProbe(n)`. Ein Budget von null oder darunter
    /// liest nichts, ohne den Store zu fragen; kein Deckelwert beendet den Prozess.
    ///
    /// `isolation` hält Durchlauf und Rumpf in der Isolation des Aufrufers (meist dessen Aktor):
    /// Der Rumpf sammelt Modellobjekte, die nicht `Sendable` sind, und darf sie nicht über eine
    /// Isolationsgrenze reichen.
    func forEachRowEagerly<Model: PersistentModel>(
        _ descriptor: FetchDescriptor<Model>,
        chunkSize: Int,
        limit: Int? = nil,
        isolation: isolated (any Actor)? = #isolation,
        _ body: (Model) throws -> EagerScanStep
    ) throws {
        var chunks = try eagerChunks(descriptor, chunkSize: chunkSize, limit: limit)
        while let rows = try chunks.next() {
            for row in rows {
                guard try body(row) == .next else { return }
            }
        }
    }

    /// Dieselben Stücke ohne Rückruf, für Durchläufe, die gesammelte Zeilen über Stückgrenzen
    /// hinweg halten (`CatalogSearcher.bundledScan`): Ein Rückruf, der Modellobjekte in eine
    /// äußere Variable sammelt, gilt der Bereichsanalyse von Swift 6 als Grenzübertritt.
    func eagerChunks<Model: PersistentModel>(
        _ descriptor: FetchDescriptor<Model>, chunkSize: Int, limit: Int? = nil
    ) throws -> EagerChunkReader<Model> {
        precondition(chunkSize > 0, "chunkSize muss positiv sein")
        var identifierQuery = descriptor
        if let limit {
            identifierQuery.fetchLimit = min(descriptor.fetchLimit ?? limit, limit)
        }
        let identifiers = (limit ?? 1) <= 0 ? [] : try fetchIdentifiers(identifierQuery)
        return EagerChunkReader(
            context: self, identifiers: identifiers, chunkSize: chunkSize,
            propertiesToFetch: descriptor.propertiesToFetch,
            includePendingChanges: descriptor.includePendingChanges
        )
    }

    /// Lesebudget für die Frage „gibt es mehr als `limit` Zeilen?": eine Zeile über dem Deckel,
    /// ohne Überlauf bei `Int.max`.
    static func overBudgetProbe(_ limit: Int) -> Int {
        limit < .max ? limit + 1 : limit
    }
}

/// Liest die vorab bestimmten Kennungen Stück für Stück, jedes Stück mit EINER Abfrage samt
/// Werten (B-999, siehe `forEachRowEagerly`). Gelöschte Zeilen fehlen im Stück; ein Stück kann
/// deshalb leer sein, `nil` heißt erst „fertig".
struct EagerChunkReader<Model: PersistentModel> {
    let context: ModelContext
    let identifiers: [PersistentIdentifier]
    let chunkSize: Int
    let propertiesToFetch: [PartialKeyPath<Model>]
    let includePendingChanges: Bool
    private var start = 0

    init(
        context: ModelContext, identifiers: [PersistentIdentifier], chunkSize: Int,
        propertiesToFetch: [PartialKeyPath<Model>], includePendingChanges: Bool
    ) {
        self.context = context
        self.identifiers = identifiers
        self.chunkSize = chunkSize
        self.propertiesToFetch = propertiesToFetch
        self.includePendingChanges = includePendingChanges
    }

    mutating func next() throws -> [Model]? {
        guard start < identifiers.count else { return nil }
        let end = min(start + chunkSize, identifiers.count)
        let chunk = Array(identifiers[start..<end])
        start = end
        var descriptor = FetchDescriptor<Model>(
            predicate: #Predicate<Model> { chunk.contains($0.persistentModelID) }
        )
        descriptor.propertiesToFetch = propertiesToFetch
        descriptor.includePendingChanges = includePendingChanges
        let rows = try context.fetch(descriptor)
        // Die Stück-Abfrage liefert ohne Sortierung; die Reihenfolge kommt aus den Kennungen.
        let byIdentifier = Dictionary(
            rows.map { ($0.persistentModelID, $0) }, uniquingKeysWith: { first, _ in first }
        )
        return chunk.compactMap { byIdentifier[$0] }
    }
}
