import Foundation

/// Content-Art für den Xtream-Stream-URL-Pfad (`/live/`, `/movie/`, `/series/`).
public enum XtreamStreamKind: String, Sendable, Equatable, CaseIterable {
    case live
    case movie
    case series
}

/// Client für die Xtream-Codes `player_api.php`-API. Reine URL-Konstruktion + Decoding,
/// keine eigene Netzwerk-Schicht — I/O läuft injizierbar über `HTTPTransport` (siehe Tests).
public struct XtreamClient: Sendable {
    public let host: String
    public let port: Int
    public let username: String
    public let password: String
    public let transport: HTTPTransport
    public let https: Bool

    /// **Wohin die Phasenmessung des Imports geht** (B-788) — `nil` heißt: es wird nicht gemessen.
    ///
    /// Der Client ist der einzige Ort, der Leitungszeit und JSON-Zeit überhaupt auseinanderhalten
    /// kann; von außen ist beides ein einziger `await`. Ohne diese Trennung wäre aus einem langsamen
    /// Xtream-Import nicht ablesbar, ob der Anbieter oder der eigene Dekodierer bremst.
    ///
    /// Der Empfänger ist bereits an eine Import-Stufe gebunden (siehe `ImportTimingRecorder.sink`) —
    /// der Client muss deshalb nicht wissen, wofür er gerade arbeitet.
    public let timing: ProviderTimingSink?

    public init(
        host: String,
        port: Int,
        username: String,
        password: String,
        transport: HTTPTransport,
        https: Bool = false,
        timing: ProviderTimingSink? = nil
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.transport = transport
        self.https = https
        self.timing = timing
    }

    /// Derselbe Client, aber mit einem anderen Messempfänger — für den Importeur, der je Stufe
    /// einen eigenen braucht und den Client sonst mit allen Feldern neu bauen müsste.
    public func measuring(into timing: ProviderTimingSink?) -> XtreamClient {
        XtreamClient(
            host: host, port: port, username: username, password: password,
            transport: transport, https: https, timing: timing
        )
    }

    private var scheme: String { https ? "https" : "http" }

    /// Baut die `player_api.php`-URL für eine gegebene Action (leer = Auth-Check).
    private func apiURL(action: String? = nil, extraQueryItems: [URLQueryItem] = []) throws -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        components.path = "/player_api.php"

        // URLComponents lässt `+` in Query-Werten stehen; viele Server lesen `+` als Leerzeichen,
        // sodass Credentials mit `+` (oder `&`/`=`) falsch ankämen. Werte selbst encoden und über
        // `percentEncodedQueryItems` setzen.
        let valueAllowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&="))
        func enc(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: valueAllowed) ?? value }

        var queryItems = [
            URLQueryItem(name: "username", value: enc(username)),
            URLQueryItem(name: "password", value: enc(password)),
        ]
        if let action {
            queryItems.append(URLQueryItem(name: "action", value: enc(action)))
        }
        queryItems.append(contentsOf: extraQueryItems.map { URLQueryItem(name: $0.name, value: $0.value.map(enc)) })
        components.percentEncodedQueryItems = queryItems

        guard let url = components.url else { throw XtreamError.invalidURL }
        return url
    }

    /// Meldet eine Phasendauer, sofern gemessen wird (B-788).
    private func report(_ phase: ProviderTimingPhase, _ duration: Duration) {
        timing?(phase, duration)
    }

    private func fetch(action: String? = nil, extraQueryItems: [URLQueryItem] = []) async throws -> Data {
        let url = try apiURL(action: action, extraQueryItems: extraQueryItems)
        do {
            // Die Messung liegt INNEN um den Netzabruf, nicht außen um `fetch` (B-788): Der Bau
            // der URL darüber kostet nichts und würde die Leitungszeit sonst verwässern.
            return try await PhaseTiming.measure(
                { report(.holen, $0) },
                { try await transport.data(url) }
            )
        } catch let error as XtreamError {
            throw error
        } catch is CancellationError {
            // **Ein Abbruch darf hier nicht eingewickelt werden**.
            // Als `.transport` verpackt wäre er beim Importer nicht mehr von einem echten
            // Netzproblem zu unterscheiden — der Nutzer bekäme für seinen eigenen Abbruch eine
            // Fehlermeldung. Dies ist die EINZIGE Verpackungsstelle des Xtream-Pfads; damit gilt
            // die Zusage auch für jeden künftigen Endpunkt, ohne dass jemand daran denken muss.
            throw CancellationError()
        } catch {
            throw XtreamError.transport(error)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try PhaseTiming.measureSync(
                { report(.lesen, $0) },
                { try JSONDecoder().decode(type, from: data) }
            )
        } catch {
            throw XtreamError.decoding(error)
        }
    }

    /// Authentifiziert gegen `player_api.php` (keine `action` = Auth-Check) und liefert die `user_info`.
    /// Wirft `.authFailed`, wenn das Panel `auth != 1` meldet oder `user_info` fehlt, und
    /// `.accountExpired`, wenn es den Zugang als abgelaufen einstuft (B-892, Regeln an
    /// `XtreamUserInfo.standing(now:)`). Antwortet der Server mit 401 oder 404, wirft sie
    /// `.loginNotAccepted` (B-994).
    public func authenticate(now: Date = .now) async throws -> XtreamUserInfo {
        try await authenticateWithServerInfo(now: now).userInfo
    }

    /// Wie `authenticate`, liefert aber zusätzlich den `server_info`-Block derselben Antwort
    /// (B-891: Zeitzone des Anbieters) — **keine zweite Anfrage**. `authenticate` ist eine dünne
    /// Hülle darum; Fehlerverhalten und Prüfungen sind dieselben.
    public func authenticateWithServerInfo(now: Date = .now) async throws -> XtreamAuthentication {
        let data = try await fetchLogin()
        let response = try decode(XtreamAuthResponse.self, from: data)
        guard let userInfo = response.userInfo else { throw XtreamError.authFailed }
        switch userInfo.standing(now: now) {
        case .active: return XtreamAuthentication(userInfo: userInfo, serverInfo: response.serverInfo)
        case .expired: throw XtreamError.accountExpired
        case .rejected: throw XtreamError.authFailed
        }
    }

    /// Der Abruf der Anmeldung. 401 und 404 sind hier eine Antwort auf die Zugangsdaten oder die
    /// Adresse, kein Netzproblem (B-994). Für alle übrigen Abrufe bleibt es bei `.transport`.
    private func fetchLogin() async throws -> Data {
        do {
            return try await fetch()
        } catch let XtreamError.transport(underlying) {
            switch (underlying as? URLError)?.providerHTTPStatus {
            case 401, 404: throw XtreamError.loginNotAccepted
            default: throw XtreamError.transport(underlying)
            }
        }
    }

    /// `action=get_live_categories`.
    public func liveCategories() async throws -> [XtreamCategory] {
        let data = try await fetch(action: "get_live_categories")
        return try decode([XtreamCategory].self, from: data)
    }

    /// `action=get_live_streams`, optional gefiltert nach `category_id`.
    /// Leere/nicht vorhandene Kategorie liefert ein leeres Array statt zu crashen —
    /// das Panel selbst antwortet in dem Fall oft mit `[]` oder `false`.
    public func liveStreams(categoryID: String? = nil) async throws -> [XtreamLiveStream] {
        var extraQueryItems: [URLQueryItem] = []
        if let categoryID {
            extraQueryItems.append(URLQueryItem(name: "category_id", value: categoryID))
        }
        let data = try await fetch(action: "get_live_streams", extraQueryItems: extraQueryItems)
        return try decodeArrayTolerant([XtreamLiveStream].self, from: data)
    }

    /// `action=get_vod_categories`.
    public func vodCategories() async throws -> [XtreamCategory] {
        let data = try await fetch(action: "get_vod_categories")
        return try decode([XtreamCategory].self, from: data)
    }

    /// `action=get_vod_streams`, optional gefiltert nach `category_id`.
    public func vodStreams(categoryID: String? = nil) async throws -> [XtreamVODStream] {
        var extraQueryItems: [URLQueryItem] = []
        if let categoryID {
            extraQueryItems.append(URLQueryItem(name: "category_id", value: categoryID))
        }
        let data = try await fetch(action: "get_vod_streams", extraQueryItems: extraQueryItems)
        return try decodeArrayTolerant([XtreamVODStream].self, from: data)
    }

    /// `action=get_series_categories`.
    public func seriesCategories() async throws -> [XtreamCategory] {
        let data = try await fetch(action: "get_series_categories")
        return try decodeArrayTolerant([XtreamCategory].self, from: data)
    }

    /// `action=get_series`, optional gefiltert nach `category_id`.
    public func series(categoryID: String? = nil) async throws -> [XtreamSeries] {
        var extraQueryItems: [URLQueryItem] = []
        if let categoryID {
            extraQueryItems.append(URLQueryItem(name: "category_id", value: categoryID))
        }
        let data = try await fetch(action: "get_series", extraQueryItems: extraQueryItems)
        return try decodeArrayTolerant([XtreamSeries].self, from: data)
    }

    /// `action=get_series_info&series_id=`.
    public func seriesInfo(seriesID: Int) async throws -> XtreamSeriesInfo {
        let data = try await fetch(
            action: "get_series_info",
            extraQueryItems: [URLQueryItem(name: "series_id", value: String(seriesID))]
        )
        // Auth-Fehler-Envelope zuerst abfangen: Panels antworten bei abgelaufenen/abgelehnten
        // Zugangsdaten auch hier mit `{"user_info": {"auth": 0}}` — `XtreamSeriesInfo` decodiert
        // das wegen seiner bewusst toleranten Felder sonst als leere Serie statt als Fehler.
        // Erfolgs-Antworten tragen kein `user_info`.
        if let envelope = try? JSONDecoder().decode(XtreamAuthResponse.self, from: data),
           let userInfo = envelope.userInfo, userInfo.auth != 1 {
            throw XtreamError.authFailed
        }
        return try decode(XtreamSeriesInfo.self, from: data)
    }

    /// `action=get_vod_info&vod_id=`.
    public func vodInfo(vodID: Int) async throws -> XtreamVODInfo {
        let data = try await fetch(
            action: "get_vod_info",
            extraQueryItems: [URLQueryItem(name: "vod_id", value: String(vodID))]
        )
        // Auth-Fehler-Envelope zuerst abfangen — exakt das seriesInfo-Muster:
        // Panels antworten bei abgelaufenen/abgelehnten Zugangsdaten auch hier mit
        // `{"user_info": {"auth": 0}}`, was die tolerante `XtreamVODInfo`-Dekodierung sonst als
        // leere Metadaten statt als Fehler durchließe.
        if let envelope = try? JSONDecoder().decode(XtreamAuthResponse.self, from: data),
           let userInfo = envelope.userInfo, userInfo.auth != 1 {
            throw XtreamError.authFailed
        }
        return try decode(XtreamVODInfo.self, from: data)
    }

    /// Baut die direkte Playback-URL für einen Stream:
    /// `http(s)://host:port/{live|movie|series}/{user}/{pass}/{id}.{ext}`.
    ///
    /// **ADR 0002:** Diese URL enthält die Zugangsdaten im Klartext-Pfad. Sie ist
    /// ausschließlich zur Laufzeit gedacht (z.B. direkt an den Player übergeben) und darf
    /// **niemals** persistiert/gecacht werden (kein `CachedChannel.streamURL`, kein
    /// SwiftData-Feld, kein Log). Immer frisch aus `streamID` + Keychain-Credentials bauen.
    public func streamURL(streamID: Int, kind: XtreamStreamKind, ext: String) throws -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        // Username/Passwort können reservierte Zeichen (z.B. "/") enthalten — pro Segment
        // percent-encoden, sonst zerlegt URLComponents sie in Extra-Pfadsegmente.
        // `percentEncodedPath` (statt `path`) vermeidet Doppel-Encoding der %-Sequenzen.
        let segmentAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        let user = username.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? username
        let pass = password.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? password
        // `ext` kann aus `container_extension` des Panels stammen und Sonderzeichen enthalten —
        // ebenfalls encoden, sonst kann `percentEncodedPath` bei ungültigen Zeichen crashen.
        let extEnc = ext.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? ext
        components.percentEncodedPath = "/\(kind.rawValue)/\(user)/\(pass)/\(streamID).\(extEnc)"

        guard let url = components.url else { throw XtreamError.invalidURL }
        return url
    }

    /// Baut die Archiv-Adresse für „laufende Sendung von vorn" (B-891):
    /// `http(s)://host:port/timeshift/{user}/{pass}/{Minuten}/{yyyy-MM-dd:HH-mm}/{id}.ts`.
    ///
    /// Der Zeitstempel ist die **Wanduhr des Anbieter-Servers** (`serverTimeZone`, aus
    /// `server_info.timezone`), gregorianisch und mit `en_US_POSIX`, damit weder Nutzerkalender
    /// noch Gebietsschema das Format verändern. `start` wird auf die volle Minute abgerundet.
    /// Sommerzeit: Ein echter Zeitpunkt hat genau eine Wanduhr-Darstellung, die Lücke der
    /// Zeitumstellung kommt nie vor. In der doppelten Stunde im Herbst tragen beide Durchgänge
    /// dieselbe Zeichenkette; welchen der Server meint, ist ungemessen und wird nicht korrigiert.
    ///
    /// **ADR 0002:** Wie bei `streamURL` stehen die Zugangsdaten im Klartext-Pfad. Die Adresse ist
    /// nur zur Laufzeit gedacht und darf **niemals** persistiert, gecacht oder protokolliert
    /// werden. Immer frisch aus Keychain-Credentials bauen.
    public func archiveURL(
        streamID: Int, start: Date, durationMinutes: Int, serverTimeZone: TimeZone
    ) throws -> URL {
        guard durationMinutes > 0 else { throw XtreamError.invalidURL }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = serverTimeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: start)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              let hour = parts.hour, let minute = parts.minute else {
            throw XtreamError.invalidURL
        }
        let stamp = String(format: "%04d-%02d-%02d:%02d-%02d", year, month, day, hour, minute)

        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        // Segment-Kodierung exakt wie in `streamURL` (Zugangsdaten mit "/" etc.).
        let segmentAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        let user = username.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? username
        let pass = password.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? password
        // Doppelpunkt im Zeitstempel ist im Pfad erlaubt und bleibt unkodiert (Anbieterformat).
        components.percentEncodedPath =
            "/timeshift/\(user)/\(pass)/\(durationMinutes)/\(stamp)/\(streamID).ts"

        guard let url = components.url else { throw XtreamError.invalidURL }
        return url
    }

    /// Baut die URL für den `xmltv.php`-EPG-Export des Panels (Xtream-Konvention, analog zu
    /// `player_api.php`, aber ein eigener Pfad ohne `action`). Reine URL-Konstruktion, kein Fetch —
    /// der Aufrufer (Import-Koordinator) lädt die Daten über `HTTPTransport`.
    public func xmltvURL() throws -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        components.path = "/xmltv.php"

        let valueAllowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&="))
        func enc(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: valueAllowed) ?? value }
        components.percentEncodedQueryItems = [
            URLQueryItem(name: "username", value: enc(username)),
            URLQueryItem(name: "password", value: enc(password)),
        ]

        guard let url = components.url else { throw XtreamError.invalidURL }
        return url
    }

    /// Dekodiert ein Array, behandelt aber ein Xtream-typisches „leere Kategorie" Sonderformat
    /// (`false` oder `{}` statt `[]`) tolerant als leeres Array statt als Decoding-Fehler.
    ///
    /// **Auch dieser Weg wird gemessen** (B-788): Über ihn laufen die großen Bestände — Live,
    /// Filme und Serien. Nur `decode` zu messen hieße, ausgerechnet die teuren Dekodierungen aus
    /// der Statistik zu lassen.
    private func decodeArrayTolerant<Element: Decodable>(_ type: [Element].Type, from data: Data) throws -> [Element] {
        try PhaseTiming.measureSync(
            { report(.lesen, $0) },
            { try decodeArrayTolerantUnmeasured(type, from: data) }
        )
    }

    private func decodeArrayTolerantUnmeasured<Element: Decodable>(
        _ type: [Element].Type, from data: Data
    ) throws -> [Element] {
        if let decoded = try? JSONDecoder().decode([Element].self, from: data) {
            return decoded
        }
        // Manche Panels antworten bei leeren Kategorien mit `false` statt `[]`.
        if let trimmed = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           trimmed == "false" || trimmed == "{}" || trimmed == "null" {
            return []
        }
        do {
            return try JSONDecoder().decode([Element].self, from: data)
        } catch {
            throw XtreamError.decoding(error)
        }
    }
}
