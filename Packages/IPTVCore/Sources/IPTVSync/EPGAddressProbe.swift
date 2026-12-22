import Foundation

/// Geschlossenes Ergebnis der XMLTV-Speicherprüfung (B-733). Trägt nie eine Adresse und nie
/// einen rohen Fehler — analog zu `ConnectionTestOutcome` (ADR 0002).
public enum EPGAddressProbeOutcome: Sendable, Equatable {
    /// Feld leer — keine Prüfung, Automatik gilt.
    case skipped
    /// Keine gültige http/https-URL mit Host.
    case invalidInput
    /// Ein begrenzter Anfang der Antwort ist angekommen.
    case reachable
    /// Timeout, Netzfehler oder leere Antwort.
    case unreachable
    /// Die Adresse leitet auf eine unverschlüsselte oder fremde Verbindung um (`EPGRedirectPolicy`) — nur die Probe des
    /// Formulars der Quellen-Liste (`EPGAddressProbe.followingRedirectRule`) liefert das (B-905 PR 6c, Plan §24.15 A-8).
    case insecureRedirect
}

/// Kurze, gedeckelte Prüfung einer eigenen XMLTV-Adresse. Das Ergebnis ist rein informativ
/// und blockiert das Sichern nie. Lädt bewusst nur einen begrenzten Anfang, nie den ganzen Feed.
public struct EPGAddressProbe: Sendable {
    public static let byteLimit = 64 * 1024

    private let fetchPrefix: @Sendable (URL, Int) async throws -> Data
    private let timeout: Duration

    public init(
        fetchPrefix: @escaping @Sendable (URL, Int) async throws -> Data,
        timeout: Duration = .seconds(8)
    ) {
        self.fetchPrefix = fetchPrefix
        self.timeout = timeout
    }

    /// Arbeitsliste PR 4, Blocker 2: `Range` ist eine Bitte, keine Zusage — ignoriert die
    /// Gegenstelle den Kopf und antwortet mit `200` und dem VOLLSTÄNDIGEN Feed, läge er bei
    /// `URLSession.data(for:)` erst komplett im Arbeitsspeicher, bevor `.prefix(limit)` greift
    /// (bei XMLTV-Feeds hunderte Megabyte, das System kann die App dafür beenden). Deshalb hier
    /// `URLSession.bytes(for:)` (Muster `PlaybackRefusalCheck.probe`) und ein INKREMENTELLES
    /// Lesen, das nach `byteLimit` abbricht, bevor mehr als das ankommt — der Kommentar an der
    /// Struktur oben („lädt bewusst nur einen begrenzten Anfang, nie den ganzen Feed") stimmt
    /// damit auch bei einer Gegenstelle, die den Range-Kopf ignoriert. Status 206 (Teilinhalt,
    /// der Normalfall bei beachtetem Range-Kopf) zählt wie jeder 2xx-Status als Erfolg.
    ///
    /// PR 5: vorher `URLSession.shared` — geteilte App-Sitzung, keine eigene
    /// Zeitgrenze, Cookies/Cache der App-Sitzung, Weiterleitungen an, und `byteStream.task.cancel()`
    /// stand nur nach dem Limit bzw. bei Nicht-2xx, nicht im Fehler-/Abbruchpfad. Jetzt exakt das
    /// Muster aus `PlaybackRefusalProbe.verdict(for:)`: eine eigene, kurzlebige `.ephemeral`-Sitzung
    /// mit eigenem Resource-Timeout (unabhängig vom kooperativen Abbruch aus `race()` — Verteidigung
    /// in der Tiefe, kein Duplikat), ohne Cookies, ohne fremden Cache. `defer` deckt JEDEN Ausgang
    /// ab (Erfolg, Nicht-2xx, Netzfehler, Abbruch) statt nur zwei der vier Pfade.
    public static let live = EPGAddressProbe(fetchPrefix: { url, limit in
        try await EPGAddressProbe.prefix(
            of: url, limit: limit, configuration: EPGAddressProbe.sessionConfiguration(), delegate: nil
        )
    })

    /// **Die Probe des Formulars der Quellen-Liste** (B-905 PR 6c, Plan §24.15 A-8): dieselbe kurzlebige Sitzung, dieselben
    /// 8 Sekunden und 64 KiB wie `live` — zusätzlich gilt die Weiterleitungsregel der Quelle (`EPGRedirectPolicy`: Serverwechsel
    /// und HTTP→HTTPS erlaubt, HTTPS→HTTP, fremdes Schema und der sechste Sprung abgelehnt). Eine Ablehnung ist
    /// `.insecureRedirect`, derselbe Befund, den der Abruf selbst später als Fehlerwort zeigte. `live` bleibt unverändert für
    /// das Formular der M3U-Playlist (geschlossener Zweig).
    public static let followingRedirectRule = redirectRuleProbe(configuration: { sessionConfiguration() })

    /// Test-Naht: dieselbe Probe mit einer anderen Sitzungskonfiguration (ein `URLProtocol` ohne Netz).
    static func redirectRuleProbe(configuration: @escaping @Sendable () -> URLSessionConfiguration) -> EPGAddressProbe {
        EPGAddressProbe(fetchPrefix: { url, limit in
            try await EPGAddressProbe.prefix(of: url, limit: limit, configuration: configuration(), delegate: RedirectRuleDelegate())
        })
    }

    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 8
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        return configuration
    }

    /// Der begrenzte Anfang einer Antwort. `delegate` (nur die Probe des Formulars) entscheidet über Weiterleitungen;
    /// eine abgelehnte endet als `RedirectRefused`, nie als Netzfehler.
    static func prefix(
        of url: URL, limit: Int, configuration: URLSessionConfiguration, delegate: RedirectRuleDelegate?
    ) async throws -> Data {
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.setValue("bytes=0-\(limit - 1)", forHTTPHeaderField: "Range")
        let byteStream: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (byteStream, response) = try await session.bytes(for: request, delegate: delegate)
        } catch {
            if delegate?.wasRefused == true { throw RedirectRefused() }
            throw error
        }
        defer { byteStream.task.cancel() }
        // Eine abgelehnte Weiterleitung liefert die 3xx-Antwort selbst: erst die Regel, dann der Status.
        if delegate?.wasRefused == true { throw RedirectRefused() }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        var data = Data()
        data.reserveCapacity(limit)
        for try await byte in byteStream {
            data.append(byte)
            if data.count >= limit { break }
        }
        return data
    }

    /// Die Weiterleitung wurde abgelehnt (`EPGRedirectPolicy`): unsicher, fremdes Schema oder zu viele Sprünge.
    struct RedirectRefused: Error {}

    /// Wendet `EPGRedirectPolicy` je Sprung an und merkt sich eine Ablehnung (eine Sitzung, eine Aufgabe).
    final class RedirectRuleDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var hops = 0
        private var refused = false

        var wasRefused: Bool { lock.withLock { refused } }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            let followed = lock.withLock { hops }
            switch EPGRedirectPolicy.decide(from: response.url, to: request.url, hopsFollowed: followed) {
            case .follow:
                lock.withLock { hops += 1 }
                completionHandler(request)
            case .rejectInsecure, .rejectTooMany:
                lock.withLock { refused = true }
                // Wie der Abruf (`EPGExternalDownloader`): die Weiterleitung nicht befolgen **und** die Aufgabe beenden,
                // damit nichts auf einen Antwortkörper wartet, der nie kommt.
                completionHandler(nil)
                task.cancel()
            }
        }
    }

    /// `nil` bedeutet **abgebrochen — kein Befund**.
    ///
    /// Vorher lieferte ein Abbruch `.unreachable`, also dieselbe Aussage wie ein echter Netzfehler.
    /// Das war schlicht falsch: Wer weitertippt oder das Feld leert, hat nichts über die
    /// Erreichbarkeit der Adresse erfahren. Der sichtbare Fehler war zwar bereits durch den
    /// `Task.isCancelled`-Guard an der Aufrufstelle zu — der Typ log aber weiter, und ein
    /// künftiger Aufrufer ohne diesen Guard hätte den Fehlbefund erneut angezeigt.
    /// `nil` zwingt jeden Aufrufer, den Fall zu behandeln, statt ihn zu erben.
    public func probe(_ raw: String) async -> EPGAddressProbeOutcome? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .skipped }
        guard let url = M3UEPGAddressResolution.validHTTPURL(trimmed) else { return .invalidInput }
        return await race {
            do {
                let prefix = try await fetchPrefix(url, Self.byteLimit)
                return prefix.isEmpty ? .unreachable : .reachable
            } catch is CancellationError {
                return nil
            } catch is RedirectRefused {
                return .insecureRedirect
            } catch {
                // Ein Abbruch kann auch als `URLError.cancelled` aus der Sitzung zurueckkommen —
                // derselbe Sachverhalt, andere Verpackung.
                if (error as? URLError)?.code == .cancelled { return nil }
                return .unreachable
            }
        }
    }

    /// Arbeitsliste PR 4, Punkt 7: strukturiert über `withTaskGroup` statt `withCheckedContinuation`
    /// + Schlosszustand + zwei ungebundenen `Task`s. „Erstes Ergebnis gewinnt" — `cancelAll()`
    /// beendet danach BEIDE Zweige: läuft die Prüfung noch, bricht sie kooperativ ab (die
    /// `bytes(for:)`-Iteration in `live` endet dann mit `CancellationError`); ist die Prüfung
    /// bereits fertig, ist der Timeout-Zweig noch am Schlafen und wird durch `cancelAll()` sofort
    /// beendet, statt die vollen `timeout` weiterzuschlafen (vorher: der Timeout-`Task` schlief
    /// IMMER die volle Dauer, auch nach einer Prüfung, die nach 100 ms fertig war).
    private func race(
        _ probe: @escaping @Sendable () async -> EPGAddressProbeOutcome?
    ) async -> EPGAddressProbeOutcome? {
        await withTaskGroup(of: EPGAddressProbeOutcome?.self) { group in
            group.addTask { await probe() }
            group.addTask { [timeout] in
                // Ohne `try?`: Wird der Schlaf abgebrochen (weil die Pruefung zuerst fertig war ODER
                // der ganze Lauf abgebrochen wurde), ist das KEIN abgelaufener Zeitablauf und darf
                // deshalb auch nicht als `.unreachable` zurueckkommen.
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return nil
                }
                return .unreachable
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
