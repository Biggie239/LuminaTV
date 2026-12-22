import Foundation

/// Fehler des produktiven Transports (B-766, Ergänzung zum Abbruch-Vertrag B-612). Ein
/// abgebrochener Aufruf bleibt weiterhin `CancellationError` — nie einer dieser Fälle; die
/// Prüfung auf `Task.isCancelled` läuft in `fetchLimited` bewusst NACH jedem geworfenen Fehler,
/// also auch nach diesen beiden.
public enum HTTPTransportError: Error, Sendable, Equatable {
    // swiftlint:disable duplicate_enum_cases
    // Zwei Fälle mit demselben Namen, aber verschiedenen Labels — bewusst (Plan §7, Audit-Tranche
    // 1 PR 4, wörtlich `responseTooLarge(expected:)` bzw. `responseTooLarge(read:)`). Für
    // Aufrufer per Pattern-Matching klar unterscheidbar; SwiftLints Regel kennt den
    // Label-Unterschied nicht.
    /// `Content-Length` kündigt bereits mehr als `HTTPTransport.byteLimit` Bytes an — geworfen,
    /// bevor auch nur ein Byte des Bodys gelesen wurde.
    case responseTooLarge(expected: Int)
    /// Ohne (oder mit unzuverlässigem) `Content-Length`-Header wurde der Deckel erst beim Lesen
    /// überschritten.
    case responseTooLarge(read: Int)
    // swiftlint:enable duplicate_enum_cases
    /// Der Anbieter antwortet mit 403 oder 429 — eine Sperr-Antwort, kein Netzfehler (B-859). Trägt
    /// bewusst nichts außer dem Fall: keine Adresse, keinen Statustext, keine Kopfzeilen (ADR 0002).
    case providerBlocked
}

extension URLError {
    private static let providerStatusKey = "IPTVProviders.providerHTTPStatus"

    /// Eine Antwort außerhalb von 2xx. Der Code bleibt `.badServerResponse`, damit alle Auswertungen
    /// unverändert greifen; der Statuscode reist nur als Zahl mit (B-994), ohne Adresse oder
    /// Kopfzeilen (ADR 0002).
    static func badServerResponse(status: Int) -> URLError {
        URLError(.badServerResponse, userInfo: [providerStatusKey: status])
    }

    /// Der Statuscode aus `badServerResponse(status:)`, sonst `nil`.
    var providerHTTPStatus: Int? { errorUserInfo[Self.providerStatusKey] as? Int }
}

public struct HTTPTransport: Sendable {
    public var data: @Sendable (URL) async throws -> Data
    public var dataWithNetworkPolicy: @Sendable (URL, Bool) async throws -> Data

    /// Optionaler Datei-Download für große Antworten (z.B. XMLTV-EPG mit hunderten MB):
    /// lädt auf Platte statt in den Speicher und liefert die temporäre Datei-URL zurück.
    /// Der Aufrufer ist für das Aufräumen der Datei verantwortlich. `nil` bei Test-Transports,
    /// die nur `data` stubben — Aufrufer fallen dann auf den In-Memory-Pfad zurück.
    public var downloadFile: (@Sendable (URL) async throws -> URL)?

    public init(
        data: @escaping @Sendable (URL) async throws -> Data,
        dataWithNetworkPolicy: (@Sendable (URL, Bool) async throws -> Data)? = nil,
        downloadFile: (@Sendable (URL) async throws -> URL)? = nil
    ) {
        self.data = data
        self.dataWithNetworkPolicy = dataWithNetworkPolicy ?? { url, _ in try await data(url) }
        self.downloadFile = downloadFile
    }

    // MARK: - Deckel und Zeiten (B-766, Nutzerentscheid 2026-09-02)

    /// Byte-Deckel für `data`/`dataWithNetworkPolicy`. Die größte belegte Playlist (Testanbieter A,
    /// ~50k Titel) und ein 50k-Titel-Xtream-Katalog liegen weit darunter. `downloadFile` bleibt
    /// bewusst ungedeckelt — das ist der Weg für große XMLTV-Feeds.
    public static let byteLimit = 256 * 1024 * 1024

    /// Zeit bis zur ersten Antwort. `ConnectionTester` nutzt sein eigenes, kürzeres 10-s-Rennen
    /// für den Verbindungstest; ein Import darf langsamer anlaufen.
    static let requestTimeout: TimeInterval = 30
    /// Gesamtdauer für `data`/`dataWithNetworkPolicy` — XMLTV-Feeds mit hunderten MB über
    /// Mobilfunk brauchen länger als der reine Request-Timeout erlaubt.
    static let dataResourceTimeout: TimeInterval = 10 * 60
    /// Gesamtdauer für `downloadFile` — großzügiger, weil dort auch die größten, ungedeckelten
    /// Feeds durchlaufen.
    static let downloadResourceTimeout: TimeInterval = 60 * 60

    /// Geteilte Sitzung für den `data`-Pfad: `static let`, nicht pro Aufruf gebaut — anders als
    /// `dataWithNetworkPolicy`, die weiterhin pro Aufruf eine eigene Sitzung braucht, weil sie
    /// `allowsExpensiveNetworkAccess` je Aufruf setzt (so vorgefunden, B-766 ändert daran nichts).
    ///
    /// `urlCache = nil` zusätzlich zur `.ephemeral`-Basiskonfiguration und zur
    /// `.reloadIgnoringLocalAndRemoteCacheData`-Policy je Anfrage: Eine `.ephemeral`-Sitzung hat
    /// weiterhin einen In-Memory-`URLCache`, der über die Lebensdauer dieser (statischen,
    /// App-weit geteilten) Sitzung bestehen bleibt — die Cache-Policy einer Anfrage steuert nur
    /// das *Lesen*, nicht ob eine Zwischenantwort (etwa auf dem Weg zu einer Weiterleitung)
    /// *geschrieben* wird. `urlCache = nil` schließt genau diese Lücke: Eine Xtream-Adresse trägt
    /// die Zugangsdaten im Pfad (ADR 0002), die darf auch als Zwischenstation nie im Cache liegen.
    static let dataSessionConfiguration: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = dataResourceTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        return configuration
    }()
    static let dataSession = URLSession(configuration: dataSessionConfiguration)

    /// Gleiche Begründung wie `dataSessionConfiguration`, für den `downloadFile`-Pfad: eigenes,
    /// großzügigeres Resource-Timeout, kein Byte-Deckel.
    static let downloadSessionConfiguration: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = downloadResourceTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        return configuration
    }()
    static let downloadSession = URLSession(configuration: downloadSessionConfiguration)

    /// **Abbruch-Vertrag des echten Transports** (B-612 PR 3):
    /// Ein abgebrochener Aufruf kommt als `CancellationError` heraus, **nie** als
    /// `URLError(.cancelled)`.
    ///
    /// **Warum die Übersetzung hier steht und nicht bei den Aufrufern:** URLSession meldet einen
    /// Abbruch als gewöhnlichen Netzfehler. Jede Stelle, die Fehler in einen eigenen Typ verpackt,
    /// müsste ihn sonst einzeln wieder aussortieren — und genau daran ist es dreimal gescheitert:
    /// Der Import-Koordinator hatte die Prüfung, der Xtream-Client nicht. Hier läuft jedes
    /// Produktions-Byte durch; neue Aufrufstellen sind damit von selbst abgedeckt.
    ///
    /// Geprüft wird der Aufgaben-Zustand, nicht der Fehlercode: Auch ein Server kann eine
    /// Verbindung abbrechen — das bleibt ein echter Netzwerkfehler.
    ///
    /// **Test-Transports erben diesen Vertrag nicht.** Wer einen Abbruch simuliert, wirft selbst
    /// `CancellationError`.
    ///
    /// **B-766:** `data` und `dataWithNetworkPolicy` lesen jetzt höchstens `byteLimit` Bytes
    /// (`fetchLimited`, Muster `EPGAddressProbe.fetchPrefix`), setzen Request- und
    /// Resource-Timeout und verlangen `reloadIgnoringLocalAndRemoteCacheData`. `downloadFile`
    /// bleibt in der Größe ungedeckelt, bekommt aber dieselbe Cache-Policy und ein eigenes,
    /// großzügigeres Resource-Timeout.
    public static let live = HTTPTransport(
        data: { url in
            try await fetchLimited(session: dataSession, url: url, byteLimit: byteLimit)
        },
        dataWithNetworkPolicy: { url, allowsCellular in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.allowsExpensiveNetworkAccess = allowsCellular
            configuration.timeoutIntervalForRequest = requestTimeout
            configuration.timeoutIntervalForResource = dataResourceTimeout
            configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            configuration.urlCache = nil
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            return try await fetchLimited(session: session, url: url, byteLimit: byteLimit)
        },
        downloadFile: { url in
            try await downloadToTemporaryFile(downloadRequest(for: url))
        }
    )

    /// Wie `live`, nur lädt `downloadFile` ausschließlich über Netze ohne Mobilfunk und ohne
    /// Datensparmodus (B-858): Eine stille Erneuerung prüft das Netz nur vor dem Start, wechselt es
    /// mitten im Download, muss die Übertragung scheitern statt weiterzulaufen.
    public static let unmeteredDownloads: HTTPTransport = {
        var transport = live
        transport.downloadFile = { url in
            try await downloadToTemporaryFile(unmeteredDownloadRequest(for: url))
        }
        return transport
    }()

    static func downloadRequest(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return request
    }

    static func unmeteredDownloadRequest(for url: URL) -> URLRequest {
        var request = downloadRequest(for: url)
        request.allowsCellularAccess = false
        request.allowsExpensiveNetworkAccess = false
        request.allowsConstrainedNetworkAccess = false
        return request
    }

    /// 2xx oder ein geschlossener Fehler. 403 und 429 sind eine Sperr-Antwort des Anbieters und
    /// bleiben als solche erkennbar (B-859) — ohne Adresse, Statustext oder Kopfzeilen.
    private static func validatedHTTP(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 403 || http.statusCode == 429 { throw HTTPTransportError.providerBlocked }
        guard (200...299).contains(http.statusCode) else { throw URLError.badServerResponse(status: http.statusCode) }
        return http
    }

    private static func downloadToTemporaryFile(_ request: URLRequest) async throws -> URL {
        let (tempURL, response) = try await downloadHonouringCancellation(request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: tempURL)
            throw URLError(.badServerResponse)
        }
        // URLSessions Temp-Datei wird nach dem Call aufgeräumt → an eigenen Ort verschieben;
        // Lebensdauer/Cleanup liegt ab hier beim Aufrufer.
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("transport-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: tempURL, to: destination)
        return destination
    }

    /// Liest höchstens `byteLimit` Bytes über `URLSession.bytes(for:)` statt `data(for:)` plus
    /// nachträglichem Zählen (B-766) — Muster `EPGAddressProbe.fetchPrefix`. `Content-Length`
    /// wird VOR dem ersten Byte geprüft (`responseTooLarge(expected:)`); eine Gegenstelle ohne
    /// oder mit unzuverlässigem Header bricht spätestens beim Überschreiten des Deckels ab
    /// (`responseTooLarge(read:)`). So liegt nie mehr als der Deckel gleichzeitig im Speicher —
    /// anders als bei `data(for:)`, das den kompletten Body erst lädt und danach zählt.
    ///
    /// `Data.append(_ byte: UInt8)` je Byte war für die anvisierten
    /// Größen (bis 256 MB) spürbar teurer als nötig — bei einer 20-MB-M3U-Playlist ging das in
    /// die Sekunden. Bytes werden deshalb in einem kleinen `[UInt8]`-Zwischenpuffer
    /// (`readBufferSize`, Default 64 KB) gesammelt und blockweise per `append(contentsOf:)`
    /// übernommen — sowohl bei vollem Puffer als auch am Streamende. Die Deckelprüfung läuft
    /// deshalb je Block, nicht je Byte: Ein Abbruch kann bis zu `readBufferSize` Bytes nach dem
    /// eigentlichen Überschreiten kommen, das ist bewusst in Kauf genommen. `responseTooLarge(read:)`
    /// trägt trotzdem die tatsächlich gelesene Menge (`data.count` nach dem letzten Flush), keine
    /// gerundete Zahl. Der Zwischenpuffer bleibt klein und wird nach jedem Flush geleert
    /// (`removeAll(keepingCapacity:)`) statt neu alloziert — kein zweiter Vollpuffer, der den
    /// Spitzenverbrauch auf das Doppelte des Deckels treiben würde.
    ///
    /// Intern (kein `private`), damit Tests den Deckel UND den Zwischenpuffer per Parameter klein
    /// injizieren können, ohne 256 MB oder 64 KB durch einen Stub schicken zu müssen.
    static func fetchLimited(
        session: URLSession,
        url: URL,
        byteLimit: Int,
        readBufferSize: Int = 64 * 1024
    ) async throws -> Data {
        do {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            let (byteStream, response) = try await session.bytes(for: request)
            defer { byteStream.task.cancel() }
            let http = try validatedHTTP(response)
            if http.expectedContentLength > 0, http.expectedContentLength > Int64(byteLimit) {
                throw HTTPTransportError.responseTooLarge(expected: Int(http.expectedContentLength))
            }

            var data = Data()
            if http.expectedContentLength > 0, http.expectedContentLength <= Int64(byteLimit) {
                data.reserveCapacity(Int(http.expectedContentLength))
            }

            var buffer = [UInt8]()
            buffer.reserveCapacity(readBufferSize)

            for try await byte in byteStream {
                buffer.append(byte)
                if buffer.count >= readBufferSize {
                    data.append(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                    if data.count > byteLimit {
                        throw HTTPTransportError.responseTooLarge(read: data.count)
                    }
                }
            }
            if !buffer.isEmpty {
                data.append(contentsOf: buffer)
                if data.count > byteLimit {
                    throw HTTPTransportError.responseTooLarge(read: data.count)
                }
            }
            return data
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    /// Der Download-Zwilling der Abbruch-Übersetzung — als eigene Funktion, weil die
    /// `guard`-Prüfung der Antwort danach noch folgt und nicht mit in den `do`-Block gehört.
    private static func downloadHonouringCancellation(_ request: URLRequest) async throws -> (URL, URLResponse) {
        do {
            return try await downloadSession.download(for: request)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }
}
