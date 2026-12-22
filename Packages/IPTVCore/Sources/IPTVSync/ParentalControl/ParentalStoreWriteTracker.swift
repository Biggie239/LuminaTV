import Foundation

/// **Schreib-Revision gegen verspätetes Laden** (B-922). Jeder Schreibzugriff des
/// Jugendschutz-Modells auf den Speicher läuft durch `perform` und erhöht die Revision beim Beginn und
/// beim Ende. Ein Laden merkt sich die Revision vor dem Lesen und übernimmt sein Ergebnis nur, wenn
/// `isUnchanged(since:)` danach noch gilt — der Schutz sitzt am Schreiben, nicht an seinem Auslöser.
@MainActor
final class ParentalStoreWriteTracker {
    private(set) var revision = 0
    private var inFlight = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Klammert einen Schreibzugriff.
    func perform<T>(_ work: () async throws -> T) async rethrows -> T {
        revision += 1
        inFlight += 1
        defer {
            inFlight -= 1
            revision += 1
            if inFlight == 0 {
                let waiting = waiters
                waiters = []
                waiting.forEach { $0.resume() }
            }
        }
        return try await work()
    }

    /// Wartet, bis kein Schreibzugriff mehr läuft.
    func waitUntilIdle() async {
        while inFlight > 0 {
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    /// Seit `mark` hat kein Schreiben begonnen oder geendet, und keines läuft gerade.
    func isUnchanged(since mark: Int) -> Bool {
        mark == revision && inFlight == 0
    }
}
