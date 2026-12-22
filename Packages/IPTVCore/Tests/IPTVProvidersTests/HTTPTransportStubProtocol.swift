import Foundation

/// Kleiner `URLProtocol`-Stub für Transport-Tests (B-766). Es gab dafür noch keine
/// wiederverwendbare Klasse im Paket (geprüft per `grep -rn "URLProtocol" Packages/IPTVCore/Tests`).
///
/// Liefert eine vorbereitete Antwort inklusive Headern (insbesondere `Content-Length`, für den
/// Deckel-Test VOR dem ersten Byte) und liefert den Body in Stücken aus — bei Bedarf mit einer
/// Pause zwischen den Stücken, damit ein Cancellation-Test mitten in der Auslieferung abbrechen
/// kann, statt die ganze Antwort schon im ersten Schritt zu bekommen.
///
/// Die Auslieferung läuft bewusst über `DispatchQueue`, nicht über einen Swift-`Task`: Ein
/// `Task.detached`, der `self` einfängt, meldet unter Swift 6 strict concurrency einen
/// „sending closure risks data race"-Fehler (Region-Isolation-Check), auch wenn die Klasse
/// `@unchecked Sendable` ist — dieser Check prüft Eigentumsübergabe, keine reine
/// Sendable-Konformität. `DispatchQueue` verlangt nur `@Sendable`, das ist mit der manuellen
/// Sperre unten erfüllt.
final class HTTPTransportStubProtocol: URLProtocol, @unchecked Sendable {
    struct Stub {
        var statusCode: Int = 200
        var headers: [String: String] = [:]
        var chunks: [Data] = []
        var chunkDelay: TimeInterval = 0
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stub: Stub?
    nonisolated(unsafe) private static var capturedRequest: URLRequest?

    static func install(_ stub: Stub) {
        lock.lock()
        Self.stub = stub
        Self.capturedRequest = nil
        lock.unlock()
    }

    static func lastRequest() -> URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return capturedRequest
    }

    private let cancelledLock = NSLock()
    private var isDeliveryCancelled = false

    // `class func` überschreibt hier `URLProtocol`s Klassenmethoden — `static` ginge an einem
    // Override vorbei, SwiftLints Regel erkennt den Override-Kontext nicht.
    // swiftlint:disable:next static_over_final_class
    override class func canInit(with request: URLRequest) -> Bool { true }
    // swiftlint:disable:next static_over_final_class
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let stub = Self.stub
        Self.capturedRequest = request
        Self.lock.unlock()

        guard let stub, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        guard let response = HTTPURLResponse(
            url: url, statusCode: stub.statusCode, httpVersion: "HTTP/1.1", headerFields: stub.headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        deliver(remaining: stub.chunks, delay: stub.chunkDelay)
    }

    override func stopLoading() {
        cancelledLock.lock()
        isDeliveryCancelled = true
        cancelledLock.unlock()
    }

    /// Liefert Chunks nacheinander aus — bei `delay > 0` über `asyncAfter`, sonst direkt. Bricht
    /// nach `stopLoading()` sofort ab, statt die restlichen Chunks noch loszuschicken.
    private func deliver(remaining chunks: [Data], delay: TimeInterval) {
        cancelledLock.lock()
        let cancelled = isDeliveryCancelled
        cancelledLock.unlock()
        guard !cancelled else { return }

        guard let chunk = chunks.first else {
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let rest = Array(chunks.dropFirst())

        // Explizit `@Sendable` statt einer lokalen `func`: `DispatchQueue.asyncAfter(execute:)`
        // verlangt `@Sendable @convention(block)`, eine lokale Funktion erfüllt das nicht
        // automatisch und erzeugte sonst eine Warnung beim Übergeben an `execute:`.
        let send: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.cancelledLock.lock()
            let stillCancelled = self.isDeliveryCancelled
            self.cancelledLock.unlock()
            guard !stillCancelled else { return }
            self.client?.urlProtocol(self, didLoad: chunk)
            self.deliver(remaining: rest, delay: delay)
        }

        if delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: send)
        } else {
            send()
        }
    }
}
