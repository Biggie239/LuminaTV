import Foundation
import SwiftData
import IPTVModels

/// **Der dauerhafte Stand eines Katalogs, soweit der Plakat-Kopf von ihm abhängt.**
public struct CatalogDurableState: Sendable, Equatable {
    /// Gibt es die `Source`-Zeile noch? Eine Kopfdatei und ein Memo-Eintrag existieren nur für eine
    /// Quelle, deren Zeile existiert — die Quellenliste ist die einzige Wahrheit.
    public let sourceExists: Bool
    /// Aktive Katalog-Generation der Art; `nil` = noch nie umgeschaltet (oder keine Meta-Zeile).
    public let generation: UUID?
    /// Gespeicherte Version der Serien-Ableitung der Quelle; `0` = kein Stempel.
    public let derivationVersion: Int
    /// `true`, wenn der Ableitungsstempel der aktuellen `SeriesGrouping.derivationVersion`
    /// entspricht. Sonst steht die Serien-Nachpflege aus oder läuft — sie verändert Serien-Schlüssel,
    /// Staffel-/Folgenfelder und das Verzeichnis **unter derselben Generation**.
    public let derivationIsCurrent: Bool
}

/// Liest die IDs aller vorhandenen `Source`-Zeilen — abseits des Aufrufers, in derselben Form wie
/// `CatalogDurableStateReader` (abgekoppelte Task, Abbruch wird durchgereicht). Eine leere Menge ist
/// eine gültige Antwort („es gibt keine Quellen"); ein Lesefehler wirft und heißt NICHT „keine".
public enum LiveSourceIDsReader {
    /// Synchron auf dem aufrufenden Akteur (B-985): die Gegenprüfung unmittelbar vor einer Löschung, ohne Wartepunkt dazwischen.
    public static func readNow(modelContainer: ModelContainer) throws -> Set<UUID> {
        let context = ModelContext(modelContainer)
        var descriptor = FetchDescriptor<Source>()
        descriptor.propertiesToFetch = [\.id]
        return Set(try context.fetch(descriptor).map(\.id))
    }

    public static func read(modelContainer: ModelContainer) async throws -> Set<UUID> {
        try Task.checkCancellation()
        let reading = Task.detached(priority: .userInitiated) { () -> Set<UUID> in
            try Task.checkCancellation()
            let context = ModelContext(modelContainer)
            var descriptor = FetchDescriptor<Source>()
            descriptor.propertiesToFetch = [\.id]
            return Set(try context.fetch(descriptor).map(\.id))
        }
        return try await withTaskCancellationHandler {
            try await reading.value
        } onCancel: {
            reading.cancel()
        }
    }
}

/// Liest `CatalogDurableState` abseits des Aufrufers.
///
/// Gebraucht wird er vom Plakat-Kopf als Teil seines dauerhaften Schlüssels
/// (`CatalogHeroCacheKey`): Der Sitzungszähler `DetailCatalogGeneration` startet bei jedem Start
/// bei 0 und taugt deshalb nicht für eine Datei; der Marker in `CachedSourceMeta` ändert sich genau
/// dann, wenn ein Import einen neuen Katalog sichtbar macht, und der Ableitungsstempel, wenn die
/// Nachpflege den Serienbestand umgebaut hat.
///
/// **Warum eine eigene abgekoppelte Task** (Form wie `RecentAdditionsScanner.scanOffCallerExecutor`,
/// dort steht die Messung): Der Aufrufer ist der `@MainActor`-Store des Kopfes. Ein Lesen über einen
/// `@ModelActor`, direkt vom Hauptakteur gerufen, lief im Simulator beobachtet auf dem Hauptthread.
/// Das ist eine Beobachtung und kein Vertrag von SwiftData; diese Funktion hängt nicht an ihr,
/// sondern verlegt Kontext-Erzeugung UND beide Lesungen in eine abgekoppelte Task.
///
/// **Abbruch** reicht durch: Die abgekoppelte Task erbt ihn nicht von selbst, deshalb gibt ihn der
/// Handler weiter.
public enum CatalogDurableStateReader {
    public static func read(
        modelContainer: ModelContainer, sourceID: UUID, kind: ChannelKind
    ) async throws -> CatalogDurableState {
        try Task.checkCancellation()
        let reading = Task.detached(priority: .userInitiated) { () -> CatalogDurableState in
            // Zwischen der Prüfung oben und dem Start dieser Task kann der Abbruch eintreffen.
            try Task.checkCancellation()
            let context = ModelContext(modelContainer)
            let generation = try ChannelFetch.activeGeneration(
                sourceID: sourceID, kind: kind, in: context
            )
            var descriptor = FetchDescriptor<CachedSeriesDerivation>(
                predicate: #Predicate { $0.sourceID == sourceID }
            )
            descriptor.fetchLimit = 1
            let version = try context.fetch(descriptor).first?.version ?? 0
            // Dieselbe Task, derselbe Kontext (Muster `requireSourceExists`): kein zweiter Lesepfad.
            let exists = try context.fetchCount(
                FetchDescriptor<Source>(predicate: #Predicate { $0.id == sourceID })
            ) > 0
            return CatalogDurableState(
                sourceExists: exists,
                generation: generation,
                derivationVersion: version,
                derivationIsCurrent: version >= SeriesGrouping.derivationVersion
            )
        }
        return try await withTaskCancellationHandler {
            try await reading.value
        } onCancel: {
            reading.cancel()
        }
    }
}
