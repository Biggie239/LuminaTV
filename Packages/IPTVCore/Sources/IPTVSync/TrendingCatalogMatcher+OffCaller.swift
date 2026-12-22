import Foundation
import SwiftData
import IPTVModels

extension TrendingCatalogMatcher {
    /// **Der Abgleich für Aufrufer auf dem Hauptakteur**: Erzeugung des Matchers und Aufruf liegen in
    /// einer abgekoppelten Task. Form und Begründung wie
    /// `RecentAdditionsScanner.scanOffCallerExecutor`.
    ///
    /// **Anlass.** `TrendingRailStore` startete den Abgleich in einer `Task { }` aus dem
    /// Hauptakteur; im iOS-26.5-Simulator lief der artweite Scheiben-Scan dabei auf dem Hauptthread
    /// (gemessen am 2026-10-07: während des Aufrufs bekam eine Herzschlag-Task auf dem Hauptakteur
    /// einen bis drei Takte, abgekoppelt Zehntausende). Das ist eine Beobachtung auf dieser
    /// Laufzeit, kein Vertrag von SwiftData; diese Funktion hängt nicht an ihr, sondern verlegt
    /// Erzeugung UND Aufruf.
    ///
    /// **Instanz je Aufruf:** Der Matcher hält zwischen zwei Aufrufen nichts (die Roh-Zeilen leben
    /// nur für einen Aufruf, siehe Typ-Doku); eine frische Instanz ändert weder Treffer noch
    /// Reihenfolge noch die Zusage „ein Aufruf, ein Scan".
    ///
    /// **Abbruch** reicht durch: Die abgekoppelte Task erbt ihn nicht von selbst, deshalb gibt ihn
    /// der Handler weiter; die Scan-Schleifen des Matchers prüfen ihn je Zeile.
    public static func resolveMoviesOffCallerExecutor(
        modelContainer: ModelContainer, entries: [MovieEntry], sourceID: UUID,
        scanCap: Int = defaultScanCap
    ) async throws -> [TrendingResolution] {
        try await runOffCallerExecutor(modelContainer: modelContainer, rowObserver: nil) { matcher in
            try await matcher.resolveMovies(entries: entries, sourceID: sourceID, scanCap: scanCap)
        }
    }

    /// Serien-Gegenstück zu `resolveMoviesOffCallerExecutor` (Xtream: `.series`-Zeilen, sonst das
    /// Serien-Verzeichnis).
    public static func resolveSeriesOffCallerExecutor(
        modelContainer: ModelContainer, entries: [SeriesEntry], sourceID: UUID,
        scanCap: Int = defaultScanCap
    ) async throws -> [TrendingResolution] {
        try await runOffCallerExecutor(modelContainer: modelContainer, rowObserver: nil) { matcher in
            try await matcher.resolveSeries(entries: entries, sourceID: sourceID, scanCap: scanCap)
        }
    }

    /// Prüfung vor dem Start und in der Task (zwischen beiden kann der Abbruch eintreffen), dann
    /// Abbruch durchreichen. Der Matcher entsteht erst in der abgekoppelten Task.
    ///
    /// `rowObserver` ist ein reiner Test-Zugang (siehe `rowObserverForTesting`): Die öffentlichen
    /// Einstiege übergeben `nil`, und in Release-Bauten wird er gar nicht gelesen.
    private static func runOffCallerExecutor(
        modelContainer: ModelContainer, rowObserver: (@Sendable () -> Void)?,
        _ call: @escaping @Sendable (TrendingCatalogMatcher) async throws -> [TrendingResolution]
    ) async throws -> [TrendingResolution] {
        try Task.checkCancellation()
        let task = Task.detached(priority: .userInitiated) { () -> [TrendingResolution] in
            try Task.checkCancellation()
            let matcher = TrendingCatalogMatcher.make(modelContainer: modelContainer)
            #if DEBUG
            if let rowObserver { await matcher.setRowObserverForTesting(rowObserver) }
            #endif
            return try await call(matcher)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    #if DEBUG
    /// Nur für Tests (`@testable`): wie `resolveMoviesOffCallerExecutor`, mit Rückruf je Scan-Zeile
    /// an der frisch in der abgekoppelten Task erzeugten Instanz.
    static func resolveMoviesOffCallerExecutor(
        modelContainer: ModelContainer, entries: [MovieEntry], sourceID: UUID,
        rowObserver: @escaping @Sendable () -> Void
    ) async throws -> [TrendingResolution] {
        try await runOffCallerExecutor(modelContainer: modelContainer, rowObserver: rowObserver) { matcher in
            try await matcher.resolveMovies(entries: entries, sourceID: sourceID)
        }
    }

    /// Serien-Gegenstück für Tests.
    static func resolveSeriesOffCallerExecutor(
        modelContainer: ModelContainer, entries: [SeriesEntry], sourceID: UUID,
        rowObserver: @escaping @Sendable () -> Void
    ) async throws -> [TrendingResolution] {
        try await runOffCallerExecutor(modelContainer: modelContainer, rowObserver: rowObserver) { matcher in
            try await matcher.resolveSeries(entries: entries, sourceID: sourceID)
        }
    }
    #endif
}
