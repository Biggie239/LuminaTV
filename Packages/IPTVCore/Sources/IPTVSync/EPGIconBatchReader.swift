import Foundation
import Synchronization
import IPTVModels

/// **Bündelt die Logo-Fragen der Oberfläche zu wenigen Lesungen** (B-904, Plan §2.4).
///
/// - **Sammeln:** Fragen, die binnen rund 40 ms eintreffen, werden zu einer Lesung (höchstens 64
///   verschiedene Schlüssel; mehr wartet auf die nächste).
/// - **Abseits des Hauptthreads:** Die Lesung läuft in einer losgelösten Task. Ohne sie liefe sie
///   auf dem Hauptthread (gemessen, `NowNextViewStore`).
/// - **Genau eine Lesung zur Zeit,** fortlaufend nummeriert (`EPGIconAnswer.readNumber`). Die
///   Lesungen sind damit geordnet, ihre Antworten aber nicht: Die Aufrufer werden getrennt
///   fortgesetzt und können sie in anderer Reihenfolge verarbeiten. Wer Antworten merkt, ordnet
///   deshalb über die Lesenummer, nie über die Ankunft.
/// - **Ein Lesefehler ist „keine Antwort“,** nie „kein Logo“.
/// - **Abbruch:** Wird die Task eines noch wartenden Aufrufers abgebrochen, fliegt seine Frage aus
///   der Warteschlange, bevor gelesen wird (Antwort: `.noAnswer`). Eine schon laufende Lesung ist
///   gemeinsam und bedient die übrigen Wartenden unverändert weiter.
/// - **Feste Zähler statt Verlauf:** Der Leser lebt so lange wie die App; er hält nur Zahlen
///   (`readCount`, `largestBatch`, `lastBatchSize`), nie eine Liste je Lesung.
///
/// Der Leser kennt weder Bilder noch Merker; er beantwortet nur Fragen. Wer die Antworten merkt
/// (`ChannelLogoStore`, PR 2), prüft Epoche und Generation selbst an der Schreibstelle.
@MainActor
public final class EPGIconBatchReader {
    public typealias Read = @Sendable ([EPGIconKey]) async throws -> EPGIconRead
    public typealias Pause = @Sendable (Duration) async -> Void

    private let read: Read
    private let window: Duration
    private let pause: Pause
    private let maxBatch: Int

    /// **Der eine Ort, an dem sich Abbruch und Übernahme in die Lesung entscheiden**.
    /// Eine Frage wartet, bis sie entweder abgebrochen (Abbruchhandler, beliebiger Thread)
    /// oder von der Lesung übernommen wird (Hauptakteur). Beide Übergänge laufen unter derselben
    /// Sperre und nur aus `waiting` heraus — wer zuerst kommt, gewinnt endgültig:
    /// - abgebrochen ⇒ nie gelesen, Antwort `.noAnswer`;
    /// - übernommen ⇒ gelesen, ein späterer Abbruch ändert nichts mehr.
    /// So gibt es kein Fenster zwischen „Marke geprüft“ und „herausgenommen“.
    final class WaiterState: Sendable {
        private let phase = Mutex(EPGIconWaiterPhase.waiting)

        var isCancelled: Bool { phase.withLock { $0 == .cancelled } }

        /// `waiting → cancelled`; `false`, wenn die Frage schon übernommen war.
        @discardableResult
        func cancel() -> Bool {
            phase.withLock { phase in
                guard phase == .waiting else { return false }
                phase = .cancelled
                return true
            }
        }

        /// `waiting → taken`; `false`, wenn die Frage vorher abgebrochen wurde.
        func take() -> Bool {
            phase.withLock { phase in
                guard phase == .waiting else { return false }
                phase = .taken
                return true
            }
        }
    }

    private struct Waiter {
        let id: UUID
        let key: EPGIconKey
        let state: WaiterState
        let continuation: CheckedContinuation<EPGIconAnswer, Never>
    }
    private var pending: [Waiter] = []

    /// Nur für Tests: läuft genau zwischen dem Räumen der Schlange und der Übernahme in die Lesung,
    /// damit der Abbruch in diesem Fenster deterministisch prüfbar ist.
    /// In der App immer `nil`.
    var beforeTakeForTesting: (@MainActor () -> Void)?
    private var isDraining = false

    // MARK: Zähler (für Tests und die Messkriterien)

    /// Gerade laufende Lesungen — höchstens eine.
    public private(set) var activeReads = 0
    /// Die größte jemals gleichzeitig beobachtete Zahl laufender Lesungen.
    public private(set) var peakActiveReads = 0
    /// Alle bisher gestarteten Lesungen — ein fester Zähler, kein Verlauf.
    public private(set) var readCount = 0
    /// Die größte Zahl verschiedener Schlüssel, die eine Lesung je hatte.
    public private(set) var largestBatch = 0
    /// Die Zahl verschiedener Schlüssel der zuletzt gestarteten Lesung (0 vor der ersten).
    public private(set) var lastBatchSize = 0
    /// Fragen, die auf eine Lesung warten.
    public var pendingCount: Int { pending.count }

    public init(
        window: Duration = .milliseconds(40),
        maxBatch: Int = ProgrammeStore.maxIconKeysPerRead,
        pause: @escaping Pause = { duration in try? await Task.sleep(for: duration) },
        read: @escaping Read
    ) {
        self.window = window
        self.maxBatch = max(1, maxBatch)
        self.pause = pause
        self.read = read
    }

    /// Fragt das Logo eines Senders. Kehrt erst zurück, wenn die Lesung, in die die Frage fiel,
    /// beendet ist.
    ///
    /// Wird die aufrufende Task abgebrochen, solange die Frage noch wartet, kehrt sie mit
    /// `.noAnswer` zurück und wird nie gelesen.
    public func answer(for key: EPGIconKey) async -> EPGIconAnswer {
        let id = UUID()
        let state = WaiterState()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !state.isCancelled else {
                    continuation.resume(returning: Self.noAnswer)
                    return
                }
                pending.append(Waiter(id: id, key: key, state: state, continuation: continuation))
                startDrainingIfNeeded()
            }
        } onCancel: {
            // Der Abbruch gilt sofort, solange die Frage noch wartet (`takeBatch` übernimmt sie dann
            // nicht mehr); der Sprung auf den Hauptakteur räumt die Schlange zusätzlich zeitnah.
            guard state.cancel() else { return }
            Task { @MainActor in self.removeCancelledWaiters() }
        }
    }

    private static let noAnswer = EPGIconAnswer(outcome: .noAnswer, generation: nil, readNumber: 0)

    /// Entfernt abgebrochene Fragen aus der Warteschlange und beantwortet sie mit `.noAnswer`.
    /// Was schon in einer laufenden Lesung steckt, ist nicht mehr hier und bleibt unberührt.
    ///
    /// **Ein Durchlauf, eine Abfrage je Frage**: Zwei Durchläufe (erst
    /// auswählen, dann entfernen) könnten dieselbe Frage verschieden beurteilen — sie wäre dann
    /// entfernt, aber nie beantwortet. `cancelled` ist endgültig (`WaiterState`), die Abfrage also
    /// stabil.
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

    /// Die eine Schleife, die alle Lesungen nacheinander ausführt. Nur sie startet Lesungen — das
    /// ist die Zusage „genau eine zur Zeit“ als Eigenschaft des Aufbaus, nicht als Vorsatz.
    private func drain() async {
        // Gesammelt wird nur zu Beginn: Was sich während einer Lesung angesammelt hat, ist schon
        // gebündelt und braucht kein weiteres Warten.
        await pause(window)
        while !pending.isEmpty {
            // Wer sich während des Wartens abgemeldet hat, wird nicht mitgelesen.
            removeCancelledWaiters()
            guard !pending.isEmpty else { break }
            beforeTakeForTesting?()
            let batch = takeBatch()
            // Alle herausgenommenen Fragen waren schon abgebrochen: nichts zu lesen.
            guard !batch.isEmpty else { continue }
            let keys = Array(Set(batch.map(\.key)))
            readCount += 1
            largestBatch = max(largestBatch, keys.count)
            lastBatchSize = keys.count
            activeReads += 1
            peakActiveReads = max(peakActiveReads, activeReads)
            let readNumber = UInt64(readCount)
            let outcome = await performRead(keys)
            activeReads -= 1
            for waiter in batch {
                waiter.continuation.resume(
                    returning: makeAnswer(for: waiter.key, in: outcome, readNumber: readNumber)
                )
            }
        }
        isDraining = false
    }

    /// Nimmt Fragen, bis `maxBatch` verschiedene Schlüssel erreicht sind; gleiche Schlüssel teilen
    /// sich eine Antwort. Der Rest bleibt für die nächste Lesung stehen.
    ///
    /// **Übernahmegrenze:** `WaiterState.take()` je Frage. Gelingt es, gehört die Frage zur Lesung
    /// und ein späterer Abbruch ändert nichts mehr. Misslingt es, war sie vorher abgebrochen: Sie
    /// wird hier mit `.noAnswer` beantwortet und nie gelesen. Jede herausgenommene Frage wird so
    /// genau einmal beantwortet — hier oder nach der Lesung.
    private func takeBatch() -> [Waiter] {
        var distinct = Set<EPGIconKey>()
        var batch: [Waiter] = []
        var dropped: [Waiter] = []
        var consumed = 0
        for waiter in pending {
            let isNewKey = !distinct.contains(waiter.key)
            if isNewKey, distinct.count >= maxBatch { break }
            consumed += 1
            guard waiter.state.take() else {
                dropped.append(waiter)
                continue
            }
            if isNewKey { distinct.insert(waiter.key) }
            batch.append(waiter)
        }
        pending.removeFirst(consumed)
        for waiter in dropped { waiter.continuation.resume(returning: Self.noAnswer) }
        return batch
    }

    private func performRead(_ keys: [EPGIconKey]) async -> Result<EPGIconRead, Error> {
        let read = self.read
        return await Task.detached(priority: .utility) {
            do { return .success(try await read(keys)) } catch { return .failure(error) }
        }.value
    }

    private func makeAnswer(
        for key: EPGIconKey, in outcome: Result<EPGIconRead, Error>, readNumber: UInt64
    ) -> EPGIconAnswer {
        // Fehlt die Quelle in den gelesenen Generationen oder fehlt ihre Lesefassung, ist die Lesung
        // unvollständig — das ist keine Aussage über „kein Logo“ und keine bestätigte Adresse.
        // B-905 (Plan §12): positive und bestätigte negative Treffer tragen die Lesefassung, gegen die
        // sie gelesen wurden; ohne sie ist die Antwort nicht an einen Stand gebunden.
        guard case .success(let result) = outcome, let generation = result.generations[key.sourceID],
              let version = result.versions[key.sourceID] else {
            return Self.noAnswer
        }
        if let address = result.addresses[key] {
            return EPGIconAnswer(
                outcome: .address(address), generation: generation, readNumber: readNumber, version: version
            )
        }
        return EPGIconAnswer(outcome: .none, generation: generation, readNumber: readNumber, version: version)
    }
}

/// Lebenslauf einer wartenden Frage im Sammelleser (siehe `EPGIconBatchReader.WaiterState`).
enum EPGIconWaiterPhase: Sendable { case waiting, cancelled, taken }
