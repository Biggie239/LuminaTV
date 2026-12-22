import Foundation

/// Strukturierte Xtream-Zugangsdaten für die Ablage im `CredentialStoring` (unter `credentialRef`).
/// Feldnamen spiegeln `XtreamClient` (IPTVProviders) — spätere Nutzung (z. B. Verbindungstest B-112)
/// kann die Werte direkt übernehmen, ohne dass `IPTVSync` von `IPTVProviders` abhängen muss.
public struct XtreamCredentialPayload: Codable, Sendable, Equatable {
    public let host: String
    public let port: Int
    public let username: String
    public let password: String
    public let https: Bool

    public init(host: String, port: Int, username: String, password: String, https: Bool) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.https = https
    }

    /// JSON-kodiert für die Ablage als `Data` im `CredentialStoring`.
    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    /// Dekodiert einen zuvor mit `encoded()` gespeicherten Payload.
    public static func decoded(from data: Data) throws -> XtreamCredentialPayload {
        try JSONDecoder().decode(XtreamCredentialPayload.self, from: data)
    }
}
