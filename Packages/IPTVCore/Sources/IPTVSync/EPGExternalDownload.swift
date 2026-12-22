import Foundation

/// Warum der Abruf einer externen EPG-Quelle scheiterte — **nur Zahlen und Arten, nie die Adresse**.
/// `URLError` trägt die Adresse im `userInfo`; dieser Typ ist die Grenze, an der sie abgeschnitten
/// wird (ADR 0002, Plan §8 Nr. 5).
enum EPGExternalDownloadError: Error, Equatable, Sendable {
    /// Die Gegenstelle antwortete mit diesem HTTP-Status außerhalb von 2xx.
    case http(Int)
    /// Mehr Bytes als der Deckel erlaubt.
    case tooLarge
    /// Weiterleitung von HTTPS auf HTTP oder auf ein anderes Schema als http/https.
    case insecureRedirect
    /// Mehr als `EPGRedirectPolicy.maxHops` Weiterleitungen.
    case tooManyRedirects
    /// Netzfehler mit dem Rohwert des `URLError.Code` (`-1` ohne `URLError`).
    case transport(Int)
}

/// **Weiterleitungsregel für externe Quellen** (Plan §8 Nr. 4), als reine Funktion — gilt für den
/// Download und die künftige Probe im Formular:
/// Serverwechsel erlaubt, HTTP→HTTPS erlaubt, HTTPS→HTTP abgelehnt, höchstens 5 Sprünge.
/// Anbieter-Feeds laufen nicht hierüber und bleiben unverändert.
enum EPGRedirectPolicy {
    static let maxHops = 5

    enum Decision: Equatable, Sendable {
        case follow
        case rejectInsecure
        case rejectTooMany
    }

    /// - Parameters:
    ///   - source: die Adresse, die weiterleitet.
    ///   - target: das Ziel der Weiterleitung.
    ///   - hopsFollowed: wie viele Weiterleitungen dieser Abruf schon befolgt hat.
    static func decide(from source: URL?, to target: URL?, hopsFollowed: Int) -> Decision {
        // Ein Ziel, das keine http/https-Adresse ist (`file:`, `ftp:`, ohne Schema), ist nie erlaubt.
        guard let target, let targetScheme = target.scheme?.lowercased(),
              targetScheme == "http" || targetScheme == "https" else { return .rejectInsecure }
        if source?.scheme?.lowercased() == "https", targetScheme == "http" { return .rejectInsecure }
        return hopsFollowed + 1 > maxHops ? .rejectTooMany : .follow
    }
}

/// **Zählender Download für externe Quellen** (Plan §8 Nr. 4 und 6): lädt auf Platte, zählt die
/// Bytes mit und bricht über dem Deckel ab (`tooLarge`), wendet die Weiterleitungsregel an und
/// liefert nur bei 2xx eine Datei.
///
/// Anbieter-Feeds laufen weiter über `HTTPTransport`. Die Sitzungskonfiguration ist injizierbar,
/// damit Tests mit einem `URLProtocol` ohne Netz laufen.
///
/// **Abbruch-Vertrag wie `HTTPTransport.live`:** Eine abgebrochene Task endet als
/// `CancellationError`, nie als Netzfehler — sonst würde ein Abbruch als Abruffehler gemeldet.
struct EPGExternalDownloader: Sendable {
    typealias ConfigurationProvider = @Sendable () -> URLSessionConfiguration

    private let configuration: ConfigurationProvider

    init(configuration: @escaping ConfigurationProvider = { EPGExternalDownloader.liveConfiguration() }) {
        self.configuration = configuration
    }

    /// Eigene, kurzlebige Sitzung ohne Cookies und ohne Cache: Die Adresse trägt unter Umständen
    /// Zugangsdaten, und eine Zwischenstation einer Weiterleitung darf nirgends liegen bleiben.
    static func liveConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60 * 60
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        return configuration
    }

    /// Lädt `url` in eine Temp-Datei, höchstens `byteLimit` Bytes. Der Aufrufer löscht die Datei.
    ///
    /// - Throws: `CancellationError` bei Abbruch, sonst `EPGExternalDownloadError`.
    func download(from url: URL, byteLimit: Int) async throws -> URL {
        try Task.checkCancellation()
        let delegate = DownloadDelegate(byteLimit: byteLimit)
        let session = URLSession(configuration: configuration(), delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let task = session.downloadTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.begin(continuation)
                task.resume()
            }
        } onCancel: {
            delegate.cancelledByCaller()
            task.cancel()
        }
    }
}

/// Der Delegate eines einzelnen Downloads. Seine Zustände werden von der Sitzungs-Warteschlange und
/// vom Abbruch-Handler berührt, deshalb eine Sperre; `@unchecked Sendable` ist damit gedeckt.
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let byteLimit: Int
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var failure: EPGExternalDownloadError?
    private var file: URL?
    private var redirects = 0
    private var wasCancelledByCaller = false
    private var isFinished = false

    init(byteLimit: Int) { self.byteLimit = byteLimit }

    func begin(_ continuation: CheckedContinuation<URL, Error>) {
        let cancelled = lock.withLock { () -> Bool in
            self.continuation = continuation
            return wasCancelledByCaller
        }
        // Wurde schon vor dem Start abgebrochen, endet der Abruf sofort und ohne Netz.
        if cancelled { finish(.failure(CancellationError())) }
    }

    func cancelledByCaller() { lock.withLock { wasCancelledByCaller = true } }

    private func fail(_ reason: EPGExternalDownloadError, cancel task: URLSessionTask) {
        lock.withLock { if failure == nil { failure = reason } }
        task.cancel()
    }

    private func finish(_ result: Result<URL, Error>) {
        let pending = lock.withLock { () -> CheckedContinuation<URL, Error>? in
            guard !isFinished, let pending = continuation else { return nil }
            isFinished = true
            continuation = nil
            return pending
        }
        pending?.resume(with: result)
    }

    // MARK: Weiterleitung

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let followed = lock.withLock { redirects }
        switch EPGRedirectPolicy.decide(from: response.url, to: request.url, hopsFollowed: followed) {
        case .follow:
            lock.withLock { redirects += 1 }
            completionHandler(request)
        case .rejectInsecure:
            fail(.insecureRedirect, cancel: task)
            completionHandler(nil)
        case .rejectTooMany:
            fail(.tooManyRedirects, cancel: task)
            completionHandler(nil)
        }
    }

    // MARK: Zählen

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            fail(.http(http.statusCode), cancel: downloadTask)
            return
        }
        // Eine ehrliche Größenangabe schließt den Abruf, bevor das erste Byte zählt; die Zählung
        // fängt die Gegenstellen, die keine nennen oder falsch liegen.
        if totalBytesWritten > Int64(byteLimit) || totalBytesExpectedToWrite > Int64(byteLimit) {
            fail(.tooLarge, cancel: downloadTask)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            lock.withLock { if failure == nil { failure = .http(http.statusCode) } }
            return
        }
        // Die Zählung während des Ladens ist die erste Verteidigung; die Dateigröße ist die zweite,
        // falls ein Fortschrittsaufruf ausblieb.
        let size = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? Int) ?? 0
        if size > byteLimit {
            lock.withLock { if failure == nil { failure = .tooLarge } }
            return
        }
        // Die Datei gehört dem System nur bis zum Ende dieses Aufrufs — also hier umziehen.
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("epg-external-\(UUID().uuidString).xml")
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            lock.withLock { file = destination }
        } catch {
            lock.withLock { if failure == nil { failure = .transport(-1) } }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (reason, cancelled, stored) = lock.withLock { (failure, wasCancelledByCaller, file) }
        if let reason {
            if let stored { try? FileManager.default.removeItem(at: stored) }
            finish(.failure(reason))
        } else if cancelled {
            if let stored { try? FileManager.default.removeItem(at: stored) }
            finish(.failure(CancellationError()))
        } else if let error {
            finish(.failure(EPGExternalDownloadError.transport((error as? URLError)?.code.rawValue ?? -1)))
        } else if let stored {
            finish(.success(stored))
        } else {
            finish(.failure(EPGExternalDownloadError.transport(-1)))
        }
    }
}
