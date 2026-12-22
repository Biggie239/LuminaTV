import Foundation
import IPTVModels
import IPTVProviders

/// Geschlossenes Ergebnis der Grenzen-Abfrage — bewusst kein roher `Error`: `URLError` trägt die
/// fehlgeschlagene Adresse samt Zugangsdaten im `userInfo` (ADR 0002).
public enum ConnectionLimitProbeError: Error, Sendable, Equatable {
    /// Die Quelle hat keine Panel-Zugangsdaten (reine Playlist, Stalker, Secret unlesbar).
    case noPanelCredentials
    /// Der Anbieter lehnt die Zugangsdaten ab.
    case rejected
    /// Netz- oder Serverfehler, Zeitüberschreitung.
    case unreachable
    /// Der Anbieter hat mit 403 oder 429 geantwortet — eine Sperr-Antwort. Löst die Pause des
    /// Abfragebudgets aus; nie als dauerhafte Grenze festgehalten.
    case blocked
    /// Die Antwort ist unlesbar.
    case badResponse
}

/// Was die Abfrage über einen Zugang weiß. `maxConnections == nil`: Der Anbieter nennt keine
/// brauchbare Grenze (fehlt, `"0"`, Text).
public struct ConnectionLimitReading: Sendable, Equatable {
    public let accountDigest: String
    public let maxConnections: Int?
    /// Laufzeit aus derselben Antwort (B-892). `nil`: nicht gelesen — lässt den Bestand stehen.
    public let subscription: ProviderSubscription?

    public init(accountDigest: String, maxConnections: Int?, subscription: ProviderSubscription? = nil) {
        self.accountDigest = accountDigest
        self.maxConnections = maxConnections
        self.subscription = subscription
    }
}

/// Liest die Verbindungsgrenze eines Zugangs über `player_api.php` (`max_connections`) — auch für
/// Playlists, die aus einem Xtream-Panel stammen (`get.php`-Adresse). **`active_cons` wird nie
/// ausgewertet:** Der Zähler des Anbieters läuft rund fünf Minuten nach (Messung 2026-11-03).
///
/// Liefert nur geschlossene Fälle und protokolliert nichts; weder Adressen noch Fehlerobjekte
/// verlassen diesen Typ.
public struct ConnectionLimitProbe: Sendable {
    private let transport: HTTPTransport

    public init(transport: HTTPTransport) {
        self.transport = transport
    }

    /// Aus dem abgelegten Secret der Quelle (Keychain-Inhalt oder frisch eingegebenes Secret).
    public func read(
        kind: SourceKind, secret: Data
    ) async -> Result<ConnectionLimitReading, ConnectionLimitProbeError> {
        guard let payload = ConnectionAccountKey.credentials(kind: kind, secret: secret) else {
            return .failure(.noPanelCredentials)
        }
        return await read(payload: payload)
    }

    public func read(
        payload: XtreamCredentialPayload
    ) async -> Result<ConnectionLimitReading, ConnectionLimitProbeError> {
        let client = XtreamClient(
            host: payload.host, port: payload.port, username: payload.username,
            password: payload.password, transport: transport, https: payload.https
        )
        do {
            return .success(Self.reading(from: try await client.authenticate(), payload: payload))
        } catch let error as XtreamError {
            switch error {
            case .authFailed, .accountExpired: return .failure(.rejected)
            case let .transport(underlying):
                if (underlying as? HTTPTransportError) == .providerBlocked { return .failure(.blocked) }
                return .failure(.unreachable)
            // Wie vor B-994: Die Grenze bleibt unbekannt, das ist keine belegte Ablehnung.
            case .loginNotAccepted: return .failure(.unreachable)
            case .decoding, .invalidURL: return .failure(.badResponse)
            }
        } catch {
            return .failure(.unreachable)
        }
    }

    /// Die Antwort einer bereits laufenden Anmeldung (Import) — ohne zweite Anfrage.
    public static func reading(
        from userInfo: XtreamUserInfo, payload: XtreamCredentialPayload
    ) -> ConnectionLimitReading {
        ConnectionLimitReading(
            accountDigest: ConnectionAccountKey.digest(for: payload),
            maxConnections: userInfo.maxConnections,
            subscription: ProviderSubscription(userInfo)
        )
    }
}
