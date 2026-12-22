import Foundation
import Synchronization

private struct IntroDBLiveCollectorState {
    var continuation: CheckedContinuation<IntroDBTransport.Response, Error>?
    var pending: Result<IntroDBTransport.Response, Error>?
    var response: HTTPURLResponse?
    var data = Data()
    var tooLarge = false
    var finished = false
    var cancelled = false
    /// `result()` wurde schon einmal abgeholt — die Antwort ist einmalig.
    var consumed = false
    var task: (any IntroDBTransportTask)?
}

/// Was der Collector von einem Netzauftrag braucht; `URLSessionTask` erfüllt es, Tests nutzen eine Attrappe.
protocol IntroDBTransportTask: AnyObject, Sendable {
    func resume()
    func cancel()
}

extension URLSessionTask: IntroDBTransportTask {}

/// Sammelt Kopf und Körper eines Auftrags, deckelt die Größe, lehnt Weiterleitungen ab und meldet genau
/// einmal zurück.
///
/// **Abbruch:** Läuft ein Auftrag, meldet der Collector den Abbruch erst, wenn
/// URLSession den Auftrag wirklich beendet hat (`didCompleteWithError`). So hält der Dienst seinen einen
/// Abrufplatz, bis nichts mehr unterwegs ist. Nur ein nie gestarteter Auftrag meldet den Abbruch sofort.
/// **Einmalig:** `result()` lässt sich genau einmal abholen; ein zweiter Aufruf wirft sofort.
final class IntroDBLiveCollector: NSObject, URLSessionDataDelegate, Sendable {
    private let limit: Int
    private let state = Mutex(IntroDBLiveCollectorState())

    init(limit: Int) {
        self.limit = limit
    }

    /// Merkt den Auftrag und setzt ihn fort. Nach einem `cancel()` geschieht nichts mehr: kein `resume`.
    func start(_ task: any IntroDBTransportTask) {
        let go = state.withLock { state -> Bool in
            guard !state.cancelled, !state.finished else { return false }
            state.task = task
            return true
        }
        if go { task.resume() } else { task.cancel() }
    }

    /// Abbruch: Ein laufender Auftrag wird abgebrochen und meldet sich über `didCompleteWithError`; ein nie
    /// gestarteter meldet `CancellationError` sofort.
    func cancel() {
        let task = state.withLock { state -> (any IntroDBTransportTask)? in
            state.cancelled = true
            return state.task
        }
        if let task {
            task.cancel()
        } else {
            finish(.failure(CancellationError()))
        }
    }

    func attach(_ continuation: CheckedContinuation<IntroDBTransport.Response, Error>) {
        let early = state.withLock { state -> Result<IntroDBTransport.Response, Error>? in
            guard !state.consumed else { return .failure(IntroDBError.invalidRequest) }
            state.consumed = true
            if let pending = state.pending { return pending }
            state.continuation = continuation
            return nil
        }
        if let early { continuation.resume(with: early) }
    }

    func finish(_ result: Result<IntroDBTransport.Response, Error>) {
        let continuation = state.withLock { state -> CheckedContinuation<IntroDBTransport.Response, Error>? in
            guard !state.finished else { return nil }
            state.finished = true
            guard let continuation = state.continuation else {
                state.pending = result
                return nil
            }
            state.continuation = nil
            return continuation
        }
        continuation?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse
    ) async -> URLSession.ResponseDisposition {
        receive(response: response) ? .allow : .cancel
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if !receive(data: data) { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        complete(error: error)
    }

    // MARK: Mechanik (synchron, direkt testbar)

    /// `false`: Der angekündigte Körper überschreitet den Deckel — abbrechen.
    func receive(response: URLResponse) -> Bool {
        let tooLarge = response.expectedContentLength > Int64(limit)
        state.withLock { state in
            state.response = response as? HTTPURLResponse
            if tooLarge { state.tooLarge = true }
        }
        return !tooLarge
    }

    /// `false`: Der Deckel ist überschritten — abbrechen. Eine zu kleine Ankündigung hebt ihn nicht auf.
    func receive(data: Data) -> Bool {
        state.withLock { state -> Bool in
            guard !state.tooLarge else { return false }
            if state.data.count + data.count > limit {
                state.tooLarge = true
                return false
            }
            state.data.append(data)
            return true
        }
    }

    func complete(error: (any Error)?) {
        let result = state.withLock { state -> Result<IntroDBTransport.Response, Error> in
            if state.tooLarge { return .failure(IntroDBError.badResponse) }
            if let error { return .failure(error) }
            guard let http = state.response else { return .failure(URLError(.badServerResponse)) }
            return .success(IntroDBTransport.Response(
                statusCode: http.statusCode, data: state.data,
                retryAfter: TMDBTransport.retryAfterSeconds(http.value(forHTTPHeaderField: "Retry-After"))
            ))
        }
        finish(result)
    }

    /// Wartet auf das Ergebnis (Tests).
    func result() async throws -> IntroDBTransport.Response {
        try await withCheckedThrowingContinuation { attach($0) }
    }
}
