import Foundation
import IPTVMetadata

/// Spricht mit dem Ausliefer-Dienst über `/v1` und holt den TMDB-Schlüssel (B-902, PR 3) —
/// dieselbe Route und derselbe Schlüssel wie Version 1.1 (F2). Abgeleitet aus dem 1.1-Transport
/// (`11cb50c8~1`) mit den seither gelernten Regeln (flüchtige Sitzung, Abbruch bleibt Abbruch,
/// leere Antwort wird nicht abgelegt).
///
/// **Fehlerabbildung** (README des Dienstes, „Fehlervertrag"): 401 → `untrusted` und 403 → `blocked`, beides nur
/// mit dem Urteil des Dienstes im Fehlerkörper (B-911); 429 → `throttled`; alles andere → `unavailable`.
///
/// **Keine Ablehnungsmeldung:** `/v1` nimmt das Feld `rejectedTokenFingerprint` nicht an (400). Der
/// Körper trägt deshalb ausschließlich `keyId`, `challenge` und `attestation` beziehungsweise
/// `assertion`.
public struct HTTPKeyVendorTransport: KeyVendorTransporting {
    /// Der veröffentlichte Dienst. Version 1.1 bis 1.4 nutzen eine ältere Adresse desselben Dienstes (B-911).
    /// Beide `Info.plist` erzwingen für diesen Host HTTPS und müssen ihn mitführen.
    public static let productionURL = URL(string: "https://luminatv-key.buildingvibes.de")

    private let baseURL: URL
    private let session: URLSession

    /// - Parameter session: Ohne Angabe eine **flüchtige** Sitzung ohne Cache und Cookies. Die
    ///   Antwort trägt den Schlüssel; er soll nirgends auf der Platte landen, was nicht der
    ///   Schlüsselbund ist.
    public init(baseURL: URL, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.session = session ?? Self.defaultSession
    }

    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    private struct ChallengeResponse: Decodable { let challenge: String }
    private struct KeyResponse: Decodable {
        let apiKey: String
        let expiresIn: Double
    }

    public func challenge() async throws -> String {
        let response: ChallengeResponse = try await post(path: "/v1/challenge", body: [:])
        return response.challenge
    }

    public func attest(keyID: String, challenge: String, attestation: Data) async throws -> VendedKey {
        let response: KeyResponse = try await post(
            path: "/v1/attest",
            body: ["keyId": keyID, "challenge": challenge, "attestation": attestation.base64EncodedString()]
        )
        return try Self.vended(response)
    }

    public func requestKey(keyID: String, challenge: String, assertion: Data) async throws -> VendedKey {
        let response: KeyResponse = try await post(
            path: "/v1/key",
            body: ["keyId": keyID, "challenge": challenge, "assertion": assertion.base64EncodedString()]
        )
        return try Self.vended(response)
    }

    private struct Problem: Decodable { let error: String }

    /// Das Urteil des Dienstes aus dem Fehlerkörper, sonst `nil`.
    private static func verdict(in data: Data) -> String? {
        (try? JSONDecoder().decode(Problem.self, from: data))?.error
    }

    /// Ein leerer Schlüssel oder eine nicht positive Frische ist keine Antwort, die man ablegen darf:
    /// Der Schlüssel würde nicht gespeichert, die Abholung gälte aber als erledigt — und bei
    /// Frische 0 ginge es bei jedem Anlass erneut zum Dienst, ohne Pause.
    private static func vended(_ response: KeyResponse) throws -> VendedKey {
        let key = response.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, response.expiresIn.isFinite, response.expiresIn > 0 else {
            throw KeyVendingError.unavailable
        }
        return VendedKey(apiKey: key, expiresIn: response.expiresIn)
    }

    private func post<T: Decodable>(path: String, body: [String: String]) async throws -> T {
        guard let payload = try? JSONEncoder().encode(body) else { throw KeyVendingError.unavailable }
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = payload
        // Der Abruf laeuft im Hintergrund; ewiges Warten hilft niemandem.
        request.timeoutInterval = 20

        let data: Data
        let response: URLResponse
        do {
            // Weiterleitungen werden abgelehnt — Bescheinigung, Kennung und Challenge
            // gehen nur an den fest eingetragenen Dienst.
            (data, response) = try await session.data(for: request, delegate: RedirectRefusal.shared)
        } catch {
            // B-612: Ein Abbruch bleibt ein Abbruch. `URLSession` meldet ihn als
            // `URLError(.cancelled)`; wer ihn zu `unavailable` machte, löste im Vendor eine
            // Wiederholungspause aus und zählte ihn als Fehlschlag.
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw KeyVendingError.unavailable
        }

        guard let http = response as? HTTPURLResponse else { throw KeyVendingError.unavailable }
        switch http.statusCode {
        case 200:
            guard let decoded = try? JSONDecoder().decode(T.self, from: data) else {
                throw KeyVendingError.unavailable
            }
            return decoded
        // B-911: 401 und 403 zählen nur als Urteil, wenn der Dienst selbst es ausspricht (`{"error": …}`, README
        // „Fehlervertrag“). Vor der eigenen Domain sitzt Cloudflare; dessen Firewall antwortet ebenfalls mit 403,
        // aber als HTML-Seite. Als Sperre gedeutet, hielte das den Abruf auf dem Gerät dauerhaft an.
        case 401 where Self.verdict(in: data) == "untrusted":
            throw KeyVendingError.untrusted
        case 403 where Self.verdict(in: data) == "blocked":
            throw KeyVendingError.blocked
        case 429:
            throw KeyVendingError.throttled
        default:
            // Auch 400 landet hier: Eine als fehlerhaft abgewiesene Anfrage ist ein Fehler auf
            // unserer Seite, aber kein Grund, dem Geraet zu misstrauen — und schon gar keiner,
            // den der Nutzer sieht. Dasselbe gilt für ein 503 des Dienstes (kein Schlüssel
            // hinterlegt): vorübergehend, still wiederholen.
            throw KeyVendingError.unavailable
        }
    }
}
