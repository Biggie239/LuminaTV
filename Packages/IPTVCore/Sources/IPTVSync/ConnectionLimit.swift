import CryptoKit
import Foundation
import IPTVModels

/// Wie viele Verbindungen ein Anbieter-Zugang gleichzeitig zulässt (B-859).
///
/// **Nur `single` löst Schutz aus.** Bei mehreren Verbindungen oder unbekannter Grenze (reine
/// Playlist, Abfrage gescheitert, `max_connections` fehlt oder ist `0`) gilt das Verhalten vor
/// B-859: Downloads laufen neben der Wiedergabe, es gibt keine Zugangs-Wache. Ein Fehlurteil
/// „single" kostet einen pausierten Download, ein Fehlurteil „mehrere" einen eingefrorenen Film —
/// deshalb entscheidet ausschließlich ein **gelesener** Wert 1.
///
/// `account` ist der Schlüssel des Zugangs (`ConnectionAccountKey`), nicht der Quelle: Die
/// Playlist- und die Xtream-Fassung desselben Kontos teilen sich eine Verbindung.
public enum ConnectionLimit: Sendable, Equatable {
    case single(account: String)
    case multiple
    case unknown

    /// Aus gespeicherter Grenze und Konto-Schlüssel. Ohne Schlüssel gibt es keinen Zugang, den man
    /// schützen könnte.
    public init(maxConnections: Int?, accountDigest: String?) {
        guard let maxConnections, maxConnections > 0 else {
            self = .unknown
            return
        }
        if maxConnections == 1, let accountDigest, !accountDigest.isEmpty {
            self = .single(account: accountDigest)
        } else if maxConnections > 1 {
            self = .multiple
        } else {
            self = .unknown
        }
    }

    public var singleAccount: String? {
        if case let .single(account) = self { return account }
        return nil
    }
}

/// Der Konto-Schlüssel: SHA-256 über `host:port:username` — **ohne Passwort**, ohne Schema. Aus
/// dem Wert lässt sich nichts zurückgewinnen, und er darf deshalb in den lokalen Cache (ADR 0002).
public enum ConnectionAccountKey {
    public static func digest(host: String, port: Int, username: String) -> String {
        let normalized = "\(host.lowercased()):\(port):\(username)"
        return SHA256.hash(data: Data(normalized.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// Schlüssel eines Xtream-Zugangs.
    public static func digest(for payload: XtreamCredentialPayload) -> String {
        digest(host: payload.host, port: payload.port, username: payload.username)
    }

    /// Schlüssel aus dem abgelegten Secret der Quelle. `nil`, wenn es kein Panel-Zugang ist (reine
    /// Playlist ohne `get.php`-Zugangsdaten) — dann gibt es auch keine Grenze zu lesen.
    public static func digest(kind: SourceKind, secret: Data) -> String? {
        credentials(kind: kind, secret: secret).map(digest(for:))
    }

    /// Die Xtream-Zugangsdaten hinter einer Quelle: direkt (Xtream) oder aus der `get.php`-Adresse
    /// einer Playlist. **Trägt das Passwort — nie protokollieren.**
    static func credentials(kind: SourceKind, secret: Data) -> XtreamCredentialPayload? {
        switch kind {
        case .xtream:
            return try? XtreamCredentialPayload.decoded(from: secret)
        case .m3uURL:
            guard let payload = try? ProviderAccess.m3uPayload(secret: secret) else { return nil }
            return SourceFormLogic.xtreamCredentials(fromPlaylistURL: payload.playlistURL)
        case .stalker:
            return nil
        }
    }
}
