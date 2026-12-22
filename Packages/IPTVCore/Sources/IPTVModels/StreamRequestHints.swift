import Foundation

/// Anfrage-Header, die eine M3U-Playlist für einen einzelnen Sender mitgibt (B-893):
/// `User-Agent` und `Referer`.
///
/// **Nur zur Laufzeit, nie gespeichert.** Die Werte sind Anbieter-Konfiguration der Nutzer-Playlist
/// und können Kennungen enthalten. Sie wandern deshalb weder in ein SwiftData-Modell noch in einen
/// Snapshot, ein `PlayableItem` oder ein Protokoll — gleicher Grundsatz wie ADR 0002.
///
/// **Genau ein Weg hinein:** Der failable Init prüft jeden Wert. Ein ungültiger Wert wird
/// verworfen (nicht repariert); bleibt nichts übrig, gibt es kein Objekt. Wer ein Objekt hat,
/// kann sich damit auf geprüfte Werte verlassen — die Felder sind `let`.
public struct StreamRequestHints: Sendable, Equatable, Hashable {
    public let userAgent: String?
    public let referer: String?

    /// Obergrenzen in UTF-8-Bytes. Ein längerer Wert ist kein Header, sondern ein Fehler im Feed.
    public static let maxUserAgentBytes = 512
    public static let maxRefererBytes = 2048

    public init?(userAgent: String?, referer: String?) {
        let agent = Self.validatedUserAgent(userAgent)
        let ref = Self.validatedReferer(referer)
        guard agent != nil || ref != nil else { return nil }
        self.userAgent = agent
        self.referer = ref
    }

    private static func cleaned(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Steuerzeichen (auch im Inneren, etwa ein eingeschmuggeltes Zeilenende) → Wert verwerfen.
        guard trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return trimmed
    }

    private static func validatedUserAgent(_ raw: String?) -> String? {
        guard let value = cleaned(raw), value.utf8.count <= maxUserAgentBytes else { return nil }
        return value
    }

    private static func validatedReferer(_ raw: String?) -> String? {
        guard let value = cleaned(raw), value.utf8.count <= maxRefererBytes,
              let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else { return nil }
        return value
    }
}
