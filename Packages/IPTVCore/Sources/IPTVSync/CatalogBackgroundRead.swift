import Foundation
import SwiftData

/// **Katalog-Lesungen, die den Bedien-Thread nicht belasten** (B-972).
///
/// Ein Model-Actor führt seine Arbeit auf dem Thread aus, der sie einreiht (gemessen in B-878 am Programm-Raster, in
/// B-972 an der A–Z-Leiste und der Suche). Es genügt deshalb nicht, ihn im Hintergrund zu **erzeugen**: Ruft eine
/// Ansicht ihn direkt auf, liest SwiftData trotzdem auf dem Hauptthread. Hier laufen Erzeugung **und** Aufruf in einer
/// losgelösten Aufgabe.
///
/// Ob eine Antwort noch gilt, prüft weiterhin der Aufrufer nach dem `await`, vor jeder Zuweisung.
public enum CatalogBackgroundRead {
    /// Liest über ein frisches `ChannelCacheRepository`; es lebt genau so lange wie `body`.
    ///
    /// **Ein Abbruch des Aufrufers bricht diese Lesung nicht ab**, wie schon beim direkten Aufruf: Die Raster merken sich
    /// vor dem Laden, dass sie geladen haben. Käme statt der Seite ein Abbruch zurück (Raster geöffnet und sofort
    /// wieder verlassen), bliebe die Liste beim Zurückkommen leer.
    public static func cache<Value: Sendable>(
        _ container: ModelContainer,
        _ body: @escaping @Sendable (ChannelCacheRepository) async throws -> Value
    ) async throws -> Value {
        try await Task.detached(priority: .userInitiated) {
            try await body(ChannelCacheRepository(modelContainer: container))
        }.value
    }

    /// Führt `work` außerhalb des Hauptthreads aus und reicht einen Abbruch des Aufrufers durch, etwa für eine Suche,
    /// die der nächste Buchstabe überholt.
    public static func detached<Value: Sendable>(
        _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try await work()
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
