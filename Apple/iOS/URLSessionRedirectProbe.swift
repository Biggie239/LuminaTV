import Foundation
import IPTVSync
import IPTVDownloads

/// Die Vorauflösung der Weiterleitung im App-Prozess (B-676 PR B, ADR 0004).
///
/// **Zwei Abbrüche tragen diesen Adapter, und beide sind Absicht, nicht Fehlerfall:**
///
/// 1. **Der Weiterleitung wird nicht gefolgt.** Der Delegat gibt beim Umleitungsangebot `nil`
///    zurück; damit bleibt die 302-Antwort stehen, statt vom System verfolgt zu werden. Genau
///    darum geht es: Der App-Prozess soll das Ziel **sehen**, um es übersetzen zu können.
/// 2. **Nach den Kopfzeilen ist Schluss.** Antwortet der Endpunkt direkt mit 2xx, wäre der Rumpf
///    der ganze Film — mehrere hundert Megabyte im Speicher für eine Auskunft, die aus zwei
///    Kopfzeilen besteht. Die Aufgabe wird deshalb abgebrochen, sobald die Kopfzeilen
///    da sind.
///
/// **Ephemer und je Anfrage frisch:** keine Kekse, kein Zwischenspeicher, keine Zugangsdatenablage,
/// und ein eigener Delegat je Aufruf — so gibt es keinen geteilten Zustand zwischen gleichzeitigen
/// Sprüngen. Die Adresse lebt nur für die Dauer dieses Aufrufs (ADR 0002).
///
/// Wie der übrige App-seitige Netzcode enthält diese Datei **keine Entscheidung**: Was aus der
/// Antwort folgt, rechnet `DownloadRedirectPlan` im Paket, wo es geprüft wird.
struct URLSessionRedirectProbe: DownloadRedirectProbing {

    func probe(
        url: URL, headers: [String: String], timeout: TimeInterval
    ) async -> DownloadRedirectProbe? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = headers
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        var request = URLRequest(url: url)
        // **GET, nicht HEAD.** Anbieter beantworten HEAD erfahrungsgemäß unzuverlässig oder gar
        // nicht. Der Rumpf kostet hier trotzdem nichts, weil der Delegat nach den Kopfzeilen
        // abbricht.
        request.httpMethod = "GET"
        return await withCheckedContinuation { continuation in
            let delegate = HeaderOnlyDelegate(continuation)
            // **Ohne Abschluss-Rückruf, und das ist zwingend:** Für eine Aufgabe mit
            // Abschluss-Rückruf ruft URLSession die Datendelegat-Methoden gar nicht auf — der
            // Abbruch nach den Kopfzeilen käme nie zustande, und der Rumpf landete doch im
            // Speicher. Der Delegat treibt deshalb den ganzen Ablauf.
            let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
            delegate.attach(session)
            session.dataTask(with: request).resume()
        }
    }
}

/// Der Delegat einer einzelnen Vorauflösung: Er liest die Kopfzeilen, bricht ab und antwortet.
///
/// Je Aufruf einer, weil er die Fortsetzung besitzt. Die Sitzung hält ihn am Leben, bis er sie
/// selbst entlässt — deshalb entwertet er sie im selben Zug, in dem er antwortet.
private final class HeaderOnlyDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<DownloadRedirectProbe?, Never>?
    private var session: URLSession?

    init(_ continuation: CheckedContinuation<DownloadRedirectProbe?, Never>) {
        self.continuation = continuation
    }

    func attach(_ session: URLSession) {
        lock.withLock { self.session = session }
    }

    /// **Wer zuerst kommt, antwortet — genau einmal.** Zwei Wege enden hier: die Kopfzeilen (der
    /// Regelfall) und der Abschluss mit Fehler oder Abbruch. Eine `CheckedContinuation` zweimal
    /// fortzusetzen wäre ein Absturz, und beide Wege kommen von Systemreihen.
    private func deliver(_ probe: DownloadRedirectProbe?) {
        let pending = lock.withLock {
            defer { continuation = nil; session = nil }
            return (continuation, session)
        }
        pending.1?.invalidateAndCancel()
        pending.0?.resume(returning: probe)
    }

    /// `nil` heißt für URLSession: nicht folgen, die Umleitungsantwort zurückgeben.
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    /// Hier endet die Anfrage — die Auskunft ist vollständig, alles Weitere wäre Rumpf.
    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse
    ) async -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse else {
            deliver(nil)
            return .cancel
        }
        deliver(DownloadRedirectProbe(
            statusCode: http.statusCode, location: http.value(forHTTPHeaderField: "Location")
        ))
        return .cancel
    }

    /// Der Rückweg für alles, was die Kopfzeilen nie erreicht: Frist, Leitungsfehler, Abbruch.
    /// Nach einer bereits gelieferten Antwort ist er wirkungslos.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
    ) {
        deliver(nil)
    }
}
