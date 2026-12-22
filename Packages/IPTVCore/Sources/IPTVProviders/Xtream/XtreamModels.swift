import Foundation

/// `user_info`-Block aus `player_api.php?action=` (ohne explizite Action = Auth-Check).
/// Xtream-Panels sind inkonsistent in ihrer Typisierung — defensiv dekodieren, nie Force-Unwrap.
public struct XtreamUserInfo: Codable, Sendable, Equatable {
    public let username: String?
    /// `1` = Auth erfolgreich, alles andere (inkl. `0`) = fehlgeschlagen.
    @IntOrString public var auth: Int
    /// B-892: `status`, `exp_date` und `is_trial` tolerant als Text ODER Zahl — Panels senden
    /// `exp_date` häufig als nackte Zahl, was mit `String?` die ganze Anmeldung als Lesefehler
    /// scheitern ließ. Ausgewertet in `XtreamUserInfo+Subscription.swift`.
    @StringOrNumberOptional public var status: String?
    @StringOrNumberOptional public var expDate: String?
    @StringOrNumberOptional public var isTrial: String?
    /// Zugleich erlaubte Verbindungen (B-859). Panels senden Zahl oder String; `"0"`, Text oder
    /// fehlend heißt **unbekannt**, nie „unbegrenzt" oder „null Verbindungen" — `0` wird in
    /// `maxConnections` zu `nil`.
    @IntOrStringOptional private var rawMaxConnections: Int?
    /// Wird absichtlich nur mitgelesen. Der Zähler des Anbieters läuft rund fünf Minuten nach
    /// (Messung 2026-11-03); **kein Verhalten darf an ihm hängen.**
    @IntOrStringOptional public var activeConnections: Int?

    public var maxConnections: Int? {
        guard let raw = rawMaxConnections, raw > 0 else { return nil }
        return raw
    }

    enum CodingKeys: String, CodingKey {
        case username
        case auth
        case status
        case expDate = "exp_date"
        case isTrial = "is_trial"
        case rawMaxConnections = "max_connections"
        case activeConnections = "active_cons"
    }

    public init(
        username: String?, auth: Int, status: String?, expDate: String?, isTrial: String?,
        maxConnections: Int? = nil, activeConnections: Int? = nil
    ) {
        self.username = username
        self._auth = IntOrString(wrappedValue: auth)
        self._status = StringOrNumberOptional(wrappedValue: status)
        self._expDate = StringOrNumberOptional(wrappedValue: expDate)
        self._isTrial = StringOrNumberOptional(wrappedValue: isTrial)
        self._rawMaxConnections = IntOrStringOptional(wrappedValue: maxConnections)
        self._activeConnections = IntOrStringOptional(wrappedValue: activeConnections)
    }
}

/// `server_info`-Block — `port` kommt bei manchen Panels als String, bei anderen als Zahl.
public struct XtreamServerInfo: Codable, Sendable, Equatable {
    public let url: String?
    @IntOrStringOptional public var port: Int?
    @IntOrStringOptional public var httpsPort: Int?
    public let serverProtocol: String?
    /// IANA-Kennung der Serverzeit (z. B. `Europe/Amsterdam`), in der der Anbieter Archiv-
    /// Startzeiten liest (B-891). Fehlt bei manchen Panels; dann gibt es kein Archiv-Angebot.
    public let timezone: String?

    enum CodingKeys: String, CodingKey {
        case url
        case port
        case httpsPort = "https_port"
        case serverProtocol = "server_protocol"
        case timezone
    }

    public init(
        url: String?, port: Int?, httpsPort: Int?, serverProtocol: String?, timezone: String? = nil
    ) {
        self.url = url
        self._port = IntOrStringOptional(wrappedValue: port)
        self._httpsPort = IntOrStringOptional(wrappedValue: httpsPort)
        self.serverProtocol = serverProtocol
        self.timezone = timezone
    }
}

/// Ergebnis einer erfolgreichen Anmeldung: beide Blöcke derselben Antwort (B-891).
/// `serverInfo` ist `nil`, wenn das Panel den Block nicht mitschickt.
public struct XtreamAuthentication: Sendable, Equatable {
    public let userInfo: XtreamUserInfo
    public let serverInfo: XtreamServerInfo?

    public init(userInfo: XtreamUserInfo, serverInfo: XtreamServerInfo?) {
        self.userInfo = userInfo
        self.serverInfo = serverInfo
    }
}

/// Top-Level-Antwort auf den Auth-Call (`player_api.php?username=&password=`).
public struct XtreamAuthResponse: Codable, Sendable, Equatable {
    public let userInfo: XtreamUserInfo?
    public let serverInfo: XtreamServerInfo?

    enum CodingKeys: String, CodingKey {
        case userInfo = "user_info"
        case serverInfo = "server_info"
    }
}

/// Eintrag aus `get_live_categories` / `get_vod_categories` / `get_series_categories`.
/// Gleiche Shape für alle drei Content-Typen.
public struct XtreamCategory: Codable, Sendable, Equatable, Identifiable {
    @StringOrNumberOptional public var categoryID: String?
    public let categoryName: String?
    @IntOrStringOptional public var parentID: Int?

    enum CodingKeys: String, CodingKey {
        case categoryID = "category_id"
        case categoryName = "category_name"
        case parentID = "parent_id"
    }

    // Stabile Identifiable-id: fehlt category_id, auf categoryName ausweichen (nicht auf eine
    // pro Zugriff neu erzeugte UUID — das bräche SwiftUI-Diffing).
    public var id: String { categoryID ?? categoryName ?? "" }

    public init(categoryID: String?, categoryName: String?, parentID: Int?) {
        self.categoryID = categoryID
        self.categoryName = categoryName
        self._parentID = IntOrStringOptional(wrappedValue: parentID)
    }
}

/// Eintrag aus `get_live_streams`.
public struct XtreamLiveStream: Codable, Sendable, Equatable, Identifiable {
    @IntOrStringOptional public var num: Int?
    public let name: String?
    public let streamType: String?
    @IntOrString public var streamID: Int
    public let streamIcon: String?
    public let epgChannelID: String?
    @StringOrNumberOptional public var categoryID: String?
    @IntOrStringOptional public var tvArchive: Int?
    @IntOrStringOptional public var tvArchiveDuration: Int?
    /// Erwachsenen-Kennzeichen laut Panel (`is_adult`, B-876) — wie bei Filmen Zahl oder Text,
    /// fehlend oder unlesbar heißt „nicht gekennzeichnet". Speist nur die Erkennung
    /// (`AdultGroupClassifier`), nie die Wiedergabe.
    @IntOrStringOptional public var isAdult: Int?

    enum CodingKeys: String, CodingKey {
        case num
        case name
        case streamType = "stream_type"
        case streamID = "stream_id"
        case streamIcon = "stream_icon"
        case epgChannelID = "epg_channel_id"
        case categoryID = "category_id"
        case tvArchive = "tv_archive"
        case tvArchiveDuration = "tv_archive_duration"
        case isAdult = "is_adult"
    }

    public var id: Int { streamID }

    public init(
        num: Int?,
        name: String?,
        streamType: String?,
        streamID: Int,
        streamIcon: String?,
        epgChannelID: String?,
        categoryID: String?,
        tvArchive: Int?,
        tvArchiveDuration: Int?,
        isAdult: Int? = nil
    ) {
        self._isAdult = IntOrStringOptional(wrappedValue: isAdult)
        self._num = IntOrStringOptional(wrappedValue: num)
        self.name = name
        self.streamType = streamType
        self._streamID = IntOrString(wrappedValue: streamID)
        self.streamIcon = streamIcon
        self.epgChannelID = epgChannelID
        self.categoryID = categoryID
        self._tvArchive = IntOrStringOptional(wrappedValue: tvArchive)
        self._tvArchiveDuration = IntOrStringOptional(wrappedValue: tvArchiveDuration)
    }
}

/// Eintrag aus `get_vod_streams`. `rating` kommt je nach Panel als String oder Zahl.
public struct XtreamVODStream: Codable, Sendable, Equatable, Identifiable {
    @IntOrStringOptional public var num: Int?
    public let name: String?
    @IntOrString public var streamID: Int
    public let streamIcon: String?
    @StringOrNumberOptional public var categoryID: String?
    @StringOrNumberOptional public var rating: String?
    public let added: String?
    public let containerExtension: String?
    /// TMDB-Kennung laut Panel, falls die Filmliste sie mitliefert — siehe
    /// `CachedChannel.providerTMDBID`.
    @TMDBNumberOrString public var tmdbID: Int?
    /// Erwachsenen-Kennzeichen laut Panel (`is_adult`, je nach Panel `1` oder `"1"`). Speist nur
    /// die Vorauswahl der Startkategorie — siehe `AdultGroupClassifier`.
    @IntOrStringOptional public var isAdult: Int?

    enum CodingKeys: String, CodingKey {
        case num
        case name
        case streamID = "stream_id"
        case streamIcon = "stream_icon"
        case categoryID = "category_id"
        case rating
        case added
        case containerExtension = "container_extension"
        case tmdbID = "tmdb"
        case isAdult = "is_adult"
    }

    public var id: Int { streamID }

    public init(
        num: Int?,
        name: String?,
        streamID: Int,
        streamIcon: String?,
        categoryID: String?,
        rating: String?,
        added: String?,
        containerExtension: String?,
        tmdbID: Int? = nil,
        isAdult: Int? = nil
    ) {
        self._tmdbID = TMDBNumberOrString(wrappedValue: tmdbID)
        self._isAdult = IntOrStringOptional(wrappedValue: isAdult)
        self._num = IntOrStringOptional(wrappedValue: num)
        self.name = name
        self._streamID = IntOrString(wrappedValue: streamID)
        self.streamIcon = streamIcon
        self.categoryID = categoryID
        self._rating = StringOrNumberOptional(wrappedValue: rating)
        self.added = added
        self.containerExtension = containerExtension
    }
}
