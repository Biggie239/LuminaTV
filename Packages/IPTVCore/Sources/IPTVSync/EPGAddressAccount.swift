import Foundation

/// Kontennamen der Adressfassungen im Schlüsselbund (B-905, Plan §3.3).
///
/// - Fassung: `epg.<entryID>.<addressVersionID>` — Inhalt ist die rohe UTF-8-Adresse.
/// - Vermerk „Anlegen läuft“ (R3-2): `epg-pending.<entryID>.<addressVersionID>`, gerätelokal. Das
///   Präfix `epg-pending.` beginnt nicht mit `epg.`; die Präfix-Löschung einer Quelle trifft Vermerke
///   deshalb nie, und eine Fassung wird nie für einen Vermerk gehalten.
enum EPGAddressAccount {
    static let versionPrefix = "epg."
    static let pendingPrefix = "epg-pending."
    private static let uuidLength = 36

    static func version(entryID: UUID, version: UUID) -> String {
        "\(versionPrefix)\(entryID.uuidString).\(version.uuidString)"
    }

    /// `epg.<entryID>.` — das Präfix, über das beim Löschen einer Quelle alle Fassungen gefunden werden.
    static func versionPrefix(entryID: UUID) -> String {
        "\(versionPrefix)\(entryID.uuidString)."
    }

    static func pending(entryID: UUID, version: UUID) -> String {
        "\(pendingPrefix)\(entryID.uuidString).\(version.uuidString)"
    }

    static func parseVersion(_ account: String) -> (entryID: UUID, version: UUID)? {
        parse(account, prefix: versionPrefix)
    }

    static func parsePending(_ account: String) -> (entryID: UUID, version: UUID)? {
        parse(account, prefix: pendingPrefix)
    }

    /// Die Quelle eines `epg.`-Kontos, auch wenn der Fassungsteil keine gültige Kennung ist — für die
    /// Löschung großzügig, damit kein Rest einer gelöschten Quelle liegen bleibt.
    static func entryID(ofVersionAccount account: String) -> UUID? {
        guard account.hasPrefix(versionPrefix) else { return nil }
        let rest = account.dropFirst(versionPrefix.count)
        guard rest.count > uuidLength, rest.dropFirst(uuidLength).first == "." else { return nil }
        return UUID(uuidString: String(rest.prefix(uuidLength)))
    }

    private static func parse(_ account: String, prefix: String) -> (entryID: UUID, version: UUID)? {
        guard account.hasPrefix(prefix) else { return nil }
        let rest = account.dropFirst(prefix.count)
        guard rest.count == uuidLength * 2 + 1,
              rest.dropFirst(uuidLength).first == ".",
              let entry = UUID(uuidString: String(rest.prefix(uuidLength))),
              let version = UUID(uuidString: String(rest.suffix(uuidLength))) else { return nil }
        return (entry, version)
    }
}
