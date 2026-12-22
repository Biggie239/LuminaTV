import Foundation
import IPTVEPG
import IPTVModels
import SwiftData

/// Die Antwort des Seitenlesers auf eine Frage der Senderliste (B-905 PR 5d).
public struct NowNextPageAnswer: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        /// Die Lesung ist gelungen (auch ohne Programm: dann `NowNext(now: nil, next: nil)`).
        case value(NowNext)
        /// **Keine Antwort:** Die Lesung ist gescheitert oder die Frage wurde vor der Lesung abgebrochen.
        /// Das ist etwas anderes als „kein Programm“ und darf nie so gemerkt werden (V7).
        case noAnswer
    }

    public let outcome: Outcome
    /// Die Lesefassung der Seite, zu der die Antwort gehört; `nil` bei `.noAnswer`.
    public let version: EPGReadVersion?
    /// Die fortlaufende Nummer der Lesung (ab 1; 0 bei `.noAnswer`). Die Lesungen laufen nacheinander,
    /// ihre Antworten erreichen die Aufrufer aber getrennt fortgesetzt — wer Antworten schreibt,
    /// ordnet über die Nummer, nie über die Ankunft.
    public let readNumber: UInt64

    /// Öffentlich, damit Verbraucher-Tests Antworten in beliebiger Ankunftsreihenfolge einspielen können.
    public init(outcome: Outcome, version: EPGReadVersion?, readNumber: UInt64) {
        self.outcome = outcome
        self.version = version
        self.readNumber = readNumber
    }
}

/// Was die Senderliste vom Seitenleser braucht: eine Antwort je Frage. Der echte Leser ist `NowNextPageReader`; Tests
/// spielen eigene Antworten ein (vertauschte Ankunft).
@MainActor
public protocol NowNextPageAnswering: AnyObject {
    func answer(for lookup: LiveProgrammeLayout.ChannelLookup, at: Date) async -> NowNextPageAnswer
}

/// **Bündelt die Jetzt/Gleich-Fragen der Senderliste zu seitenweisen Lesungen** (B-905 PR 5d, Plan §23.6).
///
/// Geschwister von `EPGIconBatchReader` (gleiche Regeln, anderer Gegenstand; dessen Code bleibt
/// unberührt):
/// - **Sammeln:** Fragen, die binnen rund 40 ms eintreffen, werden zu einer Lesung (höchstens 64
///   verschiedene Sender; mehr wartet auf die nächste).
/// - **Abseits des Hauptthreads:** Die Lesung läuft in einer losgelösten Task.
/// - **Genau eine Lesung zur Zeit,** fortlaufend nummeriert (V6).
/// - **Ein Lesefehler ist „keine Antwort“,** nie „kein Programm“ (V7).
/// - **Abbruch:** Wird die Task eines noch wartenden Aufrufers abgebrochen, fliegt seine Frage aus
///   der Warteschlange, bevor gelesen wird (Antwort `.noAnswer`); eine schon laufende Lesung bedient
///   die übrigen Wartenden unverändert weiter (Übernahme-Grenze `EPGIconBatchReader.WaiterState`).
/// - **Feste Zähler statt Verlauf.**
///
/// Der Leser kennt weder Epoche noch Einträge; wer die Antworten schreibt (`NowNextViewStore`), prüft
/// Epoche, Fassung und Lesenummer im selben synchronen Abschnitt, in dem er schreibt.
@MainActor
public final class NowNextPageReader {
    public typealias Lookup = LiveProgrammeLayout.ChannelLookup
    public typealias Read = @Sendable ([Lookup], Date) async throws -> ProgrammeNowNextBatchRead
    public typealias Pause = @Sendable (Duration) async -> Void

    private let read: Read
    private let window: Duration
    private let pause: Pause
    private let maxBatch: Int

    private struct Waiter {
        let lookup: Lookup
        let at: Date
        let state: EPGIconBatchReader.WaiterState
        let continuation: CheckedContinuation<NowNextPageAnswer, Never>
    }
    private var pending: [Waiter] = []
    private var isDraining = false

    /// Nur für Tests: läuft zwischen dem Räumen der Schlange und der Übernahme in die Lesung.
    var beforeTakeForTesting: (@MainActor () -> Void)?

    // MARK: Zähler (Tests und Messkriterien)

    public private(set) var activeReads = 0
    public private(set) var peakActiveReads = 0
    public private(set) var readCount = 0
    public private(set) var largestBatch = 0
    public private(set) var lastBatchSize = 0
    public var pendingCount: Int { pending.count }

    public init(
        window: Duration = .milliseconds(40),
        maxBatch: Int = ProgrammeStore.maxNowNextLookupsPerRead,
        pause: @escaping Pause = { duration in try? await Task.sleep(for: duration) },
        read: @escaping Read
    ) {
        self.window = window
        self.maxBatch = max(1, maxBatch)
        self.pause = pause
        self.read = read
    }

    private static let noAnswer = NowNextPageAnswer(outcome: .noAnswer, version: nil, readNumber: 0)

    /// Fragt Jetzt/Gleich eines Senders. Kehrt erst zurück, wenn die Lesung, in die die Frage fiel,
    /// beendet ist; wird die Task vorher abgebrochen, kehrt sie mit `.noAnswer` zurück und wird nie gelesen.
    public func answer(for lookup: Lookup, at: Date) async -> NowNextPageAnswer {
        let state = EPGIconBatchReader.WaiterState()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !state.isCancelled else {
                    continuation.resume(returning: Self.noAnswer)
                    return
                }
                pending.append(Waiter(lookup: lookup, at: at, state: state, continuation: continuation))
                startDrainingIfNeeded()
            }
        } onCancel: {
            guard state.cancel() else { return }
            Task { @MainActor in self.removeCancelledWaiters() }
        }
    }

    private func removeCancelledWaiters() {
        var kept: [Waiter] = []
        var dropped: [Waiter] = []
        for waiter in pending {
            if waiter.state.isCancelled { dropped.append(waiter) } else { kept.append(waiter) }
        }
        guard !dropped.isEmpty else { return }
        pending = kept
        for waiter in dropped { waiter.continuation.resume(returning: Self.noAnswer) }
    }

    private func startDrainingIfNeeded() {
        guard !isDraining else { return }
        isDraining = true
        Task { await drain() }
    }

    /// Die eine Schleife, die alle Lesungen nacheinander ausführt (V6 als Eigenschaft des Aufbaus).
    private func drain() async {
        await pause(window)
        while !pending.isEmpty {
            removeCancelledWaiters()
            guard !pending.isEmpty else { break }
            beforeTakeForTesting?()
            let batch = takeBatch()
            guard !batch.isEmpty else { continue }
            let lookups = Array(Set(batch.map(\.lookup)))
            // Eine Seite wird zu EINEM Zeitpunkt gelesen: dem der ersten übernommenen Frage.
            let at = batch[0].at
            readCount += 1
            largestBatch = max(largestBatch, lookups.count)
            lastBatchSize = lookups.count
            activeReads += 1
            peakActiveReads = max(peakActiveReads, activeReads)
            let readNumber = UInt64(readCount)
            let outcome = await performRead(lookups, at: at)
            activeReads -= 1
            for waiter in batch {
                waiter.continuation.resume(
                    returning: makeAnswer(for: waiter.lookup, in: outcome, readNumber: readNumber)
                )
            }
        }
        isDraining = false
    }

    /// Nimmt Fragen, bis `maxBatch` verschiedene Sender erreicht sind; gleiche Sender teilen sich eine
    /// Antwort. Jede herausgenommene Frage wird genau einmal beantwortet — hier (abgebrochen) oder nach der Lesung.
    private func takeBatch() -> [Waiter] {
        var distinct = Set<Lookup>()
        var batch: [Waiter] = []
        var dropped: [Waiter] = []
        var consumed = 0
        for waiter in pending {
            let isNewLookup = !distinct.contains(waiter.lookup)
            if isNewLookup, distinct.count >= maxBatch { break }
            consumed += 1
            guard waiter.state.take() else {
                dropped.append(waiter)
                continue
            }
            if isNewLookup { distinct.insert(waiter.lookup) }
            batch.append(waiter)
        }
        pending.removeFirst(consumed)
        for waiter in dropped { waiter.continuation.resume(returning: Self.noAnswer) }
        return batch
    }

    private func performRead(_ lookups: [Lookup], at: Date) async -> Result<ProgrammeNowNextBatchRead, Error> {
        let read = self.read
        return await Task.detached(priority: .userInitiated) {
            do { return .success(try await read(lookups, at)) } catch { return .failure(error) }
        }.value
    }

    private func makeAnswer(
        for lookup: Lookup, in outcome: Result<ProgrammeNowNextBatchRead, Error>, readNumber: UInt64
    ) -> NowNextPageAnswer {
        // Fehlt der Sender im Ergebnis, ist die Lesung unvollständig — keine Aussage über „kein Programm“.
        guard case .success(let result) = outcome, let value = result.results[lookup] else { return Self.noAnswer }
        return NowNextPageAnswer(outcome: .value(value), version: result.version, readNumber: readNumber)
    }
}

extension NowNextPageReader: NowNextPageAnswering {}

extension NowNextPageReader {
    /// Der Leser gegen den echten Programmspeicher (Form wie `EPGIconBatchReader.reading(from:)`): ein
    /// Hintergrund-`ProgrammeStore`, gelesen über `nowNextBatch`, immer ohne Beschreibung.
    public static func reading(from container: ModelContainer, sourceID: UUID) -> NowNextPageReader {
        let store = Task { await ProgrammeStore.makeBackground(modelContainer: container) }
        return NowNextPageReader { lookups, at in
            try await store.value.nowNextBatch(lookups: lookups, sourceID: sourceID, at: at)
        }
    }
}
