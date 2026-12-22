import Synchronization
import IPTVModels

/// Austauschbarer Ereignisstrom für die prozesslange Transportinstanz.
///
/// Zustellung und Leitungswechsel teilen **dieselbe** Sperre. Dadurch gilt für jede Meldung genau
/// eine der beiden Ordnungen: Sie landet vollständig vor dem Wechsel im bisherigen Strom oder
/// vollständig danach im neuen. Eine bereits ausgewählte, dann aber beendete Continuation kann
/// außerhalb der Sperre nie mehr beschrieben werden.
public final class DownloadTransportEventPipeline: Sendable {
    /// Paketintern, damit der Regressionstest die tragende Sperrinvariante direkt prüft, ohne ein
    /// zeitabhängiges Rennen nachzustellen. Außerhalb von IPTVSync bleibt der Zustand verborgen.
    struct State: Sendable {
        var events: AsyncStream<DownloadTransportEvent>
        var continuation: AsyncStream<DownloadTransportEvent>.Continuation
    }

    let state: Mutex<State>

    public init() {
        let (events, continuation) = AsyncStream.makeStream(of: DownloadTransportEvent.self)
        state = Mutex(State(events: events, continuation: continuation))
    }

    public var events: AsyncStream<DownloadTransportEvent> {
        state.withLock { $0.events }
    }

    /// Reiht eine Meldung ein, solange kein Leitungswechsel dazwischentreten kann.
    public func yield(_ event: DownloadTransportEvent) {
        _ = withCurrentContinuation { $0.yield(event) }
    }

    /// Dieselbe kritische Sektion als eigene Naht: `yield` nutzt sie produktiv, der Test beweist
    /// daran deterministisch, dass die Sperre bis hinter das Einreihen gehalten bleibt.
    func withCurrentContinuation<Result>(
        _ body: (AsyncStream<DownloadTransportEvent>.Continuation) throws -> Result
    ) rethrows -> Result {
        try state.withLock { try body($0.continuation) }
    }

    /// Beendet den bisherigen Strom nach seinen bereits eingereihten Werten und öffnet einen
    /// frischen für den nächsten Konsumenten.
    public func prepareForNewConsumer() {
        let (events, continuation) = AsyncStream.makeStream(of: DownloadTransportEvent.self)
        let previous = state.withLock { state in
            let previous = state.continuation
            state = State(events: events, continuation: continuation)
            return previous
        }
        previous.finish()
    }
}
