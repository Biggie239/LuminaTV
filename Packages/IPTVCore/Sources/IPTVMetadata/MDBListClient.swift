import Foundation

/// Ergebnis eines Titelabrufs. Ein `404` ist **kein Fehler**: Er kostet einen Abruf, trägt die
/// Kontingent-Kopfzeilen und führt zum Merker „bei MDBList unbekannt“.
public struct MDBListTitleResult: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case ratings(ExternalRatings)
        case notFound
    }

    public var outcome: Outcome
    /// Stand aus den Kopfzeilen, falls alle drei da und plausibel waren.
    public var quota: MDBListQuota?

    public init(outcome: Outcome, quota: MDBListQuota?) {
        self.outcome = outcome
        self.quota = quota
    }
}

/// Ergebnis des Kontoabrufs. Mehr als Name und Kontingent wird nie gelesen oder aufbewahrt.
public struct MDBListAccount: Sendable, Equatable {
    /// Bereinigt (`MDBListClient.sanitizedUsername`): `nil`, wenn der Name unbrauchbar war.
    public var username: String?
    public var quota: MDBListQuota?

    public init(username: String?, quota: MDBListQuota?) {
        self.username = username
        self.quota = quota
    }
}

/// Schlanker Client für die MDBList-API (B-909) — URL-Bau und Decoding, I/O über den injizierbaren
/// `MDBListTransport`. **Nicht verdrahtet** bis PR 2/3.
///
/// **Die Abrufe sind bewusst nicht öffentlich:** Später geht jeder Abruf durch einen gemeinsamen
/// Zugang (Deckel, Pausen, Reserve). Öffentlich sind nur die Ergebnistypen.
///
/// **ADR 0014 — der Schlüssel steckt im Query-String** (`apikey`) und gibt vollen Zugriff auf das
/// MDBList-Konto des Nutzers. Er darf in keinem Fehler, keinem Log und keiner Beschreibung
/// auftauchen: Alle Fehler sind `MDBListError` (nur Codes), dieser Typ hat keinen Logger, und
/// `description` verdeckt den Schlüssel. Die App ruft nur die zwei Lese-Endpunkte unten auf.
public struct MDBListClient: Sendable {
    private let apiKey: String
    private let transport: MDBListTransport

    static let apiHost = "api.mdblist.com"

    init(apiKey: String, transport: MDBListTransport = .live) {
        self.apiKey = apiKey
        self.transport = transport
    }

    // MARK: - Endpunkte

    /// `GET /tmdb/movie|show/{id}/` — die Form mit Schrägstrich am Ende ist dokumentiert und im Spike
    /// gemessen.
    func title(tmdbID: Int, mediaType: TitleMediaType) async throws -> MDBListTitleResult {
        guard tmdbID > 0 else { throw MDBListError.badResponse }
        let response = try await fetch(path: "/tmdb/\(Self.pathSegment(for: mediaType))/\(tmdbID)/")
        let quota = MDBListQuota(headersOf: response)
        switch response.statusCode {
        case 200...299:
            return MDBListTitleResult(outcome: .ratings(try MDBListDTOs.ratings(from: response.data)), quota: quota)
        case 404:
            return MDBListTitleResult(outcome: .notFound, quota: quota)
        default:
            throw Self.error(for: response, quota: quota)
        }
    }

    /// `GET /user` — Schlüsselprüfung und Kontostand. Kostet bei MDBList kein Kontingent (Spike).
    func account() async throws -> MDBListAccount {
        let response = try await fetch(path: "/user")
        guard (200...299).contains(response.statusCode) else {
            throw Self.error(for: response, quota: MDBListQuota(headersOf: response))
        }
        let parsed = try MDBListDTOs.account(from: response.data)
        return MDBListAccount(
            username: Self.sanitizedUsername(parsed.username, apiKey: apiKey), quota: parsed.quota
        )
    }

    /// Höchstlänge eines Kontonamens.
    static let maximumUsernameLength = 64

    /// Der Name kommt über die Vertrauensgrenze und landet in der Anzeige und in `UserDefaults`. `nil` bei:
    /// leer nach dem Trimmen, länger als 64 Zeichen, Steuerzeichen oder wenn er den benutzten Schlüssel
    /// enthält (ohne Groß-/Kleinschreibung) — ein Echo des Schlüssels darf nirgends landen.
    static func sanitizedUsername(_ raw: String, apiKey: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maximumUsernameLength,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        if !apiKey.isEmpty, trimmed.range(of: apiKey, options: .caseInsensitive) != nil { return nil }
        return trimmed
    }

    // MARK: - Intern

    static func pathSegment(for mediaType: TitleMediaType) -> String {
        switch mediaType {
        case .movie: "movie"
        case .tv: "show"
        }
    }

    private func fetch(path: String) async throws -> MDBListTransport.Response {
        let url = try requestURL(path: path)
        do {
            return try await transport.send(url)
        } catch let error as MDBListError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // B-612: Ein `URLError(.cancelled)` aus einem abgebrochenen Task ist kein Netzfehler.
            if Task.isCancelled { throw CancellationError() }
            // Nur der bereinigte Code — der rohe Fehler trägt die Adresse samt Schlüssel.
            throw MDBListError.network((error as? URLError)?.code)
        }
    }

    /// Fester Host, Schlüssel als einziger Query-Eintrag. Der Query-Teil wird von Hand kodiert: Jedes
    /// Zeichen außer `A–Z a–z 0–9 - . _ ~` wird prozentkodiert, damit weder `&`, `=`, `+` noch `#`
    /// den Eintrag verfälschen können.
    private func requestURL(path: String) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.apiHost
        components.path = path
        guard let encoded = apiKey.addingPercentEncoding(withAllowedCharacters: Self.unreservedCharacters) else {
            throw MDBListError.badResponse
        }
        components.percentEncodedQuery = "apikey=\(encoded)"
        guard let url = components.url else { throw MDBListError.badResponse }
        return url
    }

    private static let unreservedCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
    )

    /// Der einzige Übergang Status → Fehler (alles außer 2xx, beim Titelabruf außer 404).
    private static func error(for response: MDBListTransport.Response, quota: MDBListQuota?) -> MDBListError {
        switch response.statusCode {
        case 401: .unauthorized
        case 403: .forbidden
        case 429:
            .rateLimited(
                retryAfter: response.retryAfter,
                resetAt: response.rateLimitReset.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                quota: quota
            )
        default: .badResponse
        }
    }
}

extension MDBListClient: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "MDBListClient(<verdeckt>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:], displayStyle: .struct) }
}
