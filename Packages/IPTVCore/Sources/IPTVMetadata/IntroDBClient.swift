import Foundation
import IPTVModels

/// Schlanker Client für die IntroDB-API (B-907) — Adress- und Anfragebau, Statusauswertung, Decoding; I/O
/// über den injizierbaren `IntroDBTransport`. **Nicht verdrahtet** bis PR 5.
///
/// Es gibt nur **einen** Endpunkt: `GET https://api.introdb.app/segments?imdb_id=…&season=…&episode=…`. Lesen
/// geht ohne Schlüssel und ohne Konto. Die Abrufe sind bewusst nicht öffentlich: Später geht jeder Abruf durch
/// den `EpisodeSegmentService` (Deckel, Pausen, Freigabe).
///
/// **Datenschutz:** Die Adresse trägt die IMDb-Nummer einer Serie samt Staffel und Folge. Sie darf in keinem
/// Fehler, keinem Log und keiner Beschreibung auftauchen: Alle Fehler sind `IntroDBError` (nur Codes), dieser
/// Typ hat keinen Logger.
struct IntroDBClient: Sendable {
    static let apiHost = "api.introdb.app"
    static let path = "/segments"
    /// Feste Sprache: Der Systemwert verriete die Gerätesprachen.
    static let acceptLanguage = "en"
    /// **Anonym** (Nutzerentscheid 2026-12-01): weder App-Name noch Version noch Systemangabe. Der Header wird
    /// ausdrücklich gesetzt; ohne ihn schickte URLSession eine Standardkennung mit App-Name und Build. Bewusst
    /// neutral statt eines Browser-Werts: Die App gibt sich nicht als etwas aus, das sie nicht ist.
    static let userAgent = "client"

    private let transport: IntroDBTransport

    init(transport: IntroDBTransport = .live) {
        self.transport = transport
    }

    /// Ein vorbereiteter Abruf: `start()` sendet (synchron, genau einmal), `outcome()` wartet auf die Antwort.
    struct Prepared: Sendable {
        private let call: IntroDBTransport.Call

        fileprivate init(call: IntroDBTransport.Call) {
            self.call = call
        }

        /// Setzt den Netzauftrag in Gang. Der Dienst ruft das nur unter seiner Sperre, nach der Freigabeprüfung.
        func start() { call.start() }

        func outcome() async throws -> IntroDBOutcome {
            let response: IntroDBTransport.Response
            do {
                response = try await call.response()
            } catch let error as IntroDBError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // B-612: Ein `URLError(.cancelled)` aus einem abgebrochenen Task ist kein Netzfehler.
                if Task.isCancelled { throw CancellationError() }
                // Nur der bereinigte Code — der rohe Fehler trägt die Adresse.
                throw IntroDBError.network((error as? URLError)?.code)
            }
            return try IntroDBClient.outcome(for: response)
        }
    }

    /// Bereitet den Abruf der Abschnitte einer Folge vor, **ohne zu senden**.
    func prepare(for reference: EpisodeSegmentReference) throws -> Prepared {
        let request = try Self.makeRequest(for: reference)
        return Prepared(call: transport.prepare(request))
    }

    /// Der einzige Übergang Status → Ergebnis oder Fehler.
    fileprivate static func outcome(for response: IntroDBTransport.Response) throws -> IntroDBOutcome {
        switch response.statusCode {
        case 200...299: return try IntroDBDTOs.outcome(from: response.data)
        case 400: return .invalid
        case 429: throw IntroDBError.rateLimited(retryAfter: response.retryAfter)
        default: throw IntroDBError.badResponse
        }
    }

    // MARK: - Anfrage

    /// Die Anfrage: Adresse nur über `URLComponents`, feste Kopfzeilen, kein Cookie, kein Cache.
    static func makeRequest(for reference: EpisodeSegmentReference) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "https"
        components.host = apiHost
        components.path = path
        components.queryItems = [
            URLQueryItem(name: "imdb_id", value: reference.imdbID),
            URLQueryItem(name: "season", value: String(reference.numbering.season)),
            URLQueryItem(name: "episode", value: String(reference.numbering.episode))
        ]
        guard let url = components.url, isAcceptable(url) else { throw IntroDBError.invalidRequest }
        var request = URLRequest(
            url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: IntroDBTransport.requestTimeout
        )
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(acceptLanguage, forHTTPHeaderField: "Accept-Language")
        return request
    }

    /// **Nachbedingung der Adresse:** https, Host exakt `api.introdb.app`, Pfad `/segments`, genau die drei
    /// Query-Werte, keine Nutzerinfo, kein Port, kein Fragment. Gelesen wird die Adresse neu aus ihrem Text —
    /// nicht aus dem, was der Bau glaubt, gebaut zu haben.
    static func isAcceptable(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host == apiHost, components.path == path,
              components.user == nil, components.password == nil, components.port == nil,
              components.fragment == nil, let items = components.queryItems, items.count == 3,
              items.map(\.name) == ["imdb_id", "season", "episode"], items.allSatisfy({ $0.value != nil })
        else { return false }
        return true
    }
}

extension IntroDBClient: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String { "IntroDBClient" }
    var debugDescription: String { description }
}
