import Foundation

/// **Die eine Prüfung einer XMLTV-Adresse** (B-905, Plan §8 Nr. 1 und 2): http oder https mit
/// nicht-leerem Host. Alles andere — `file:`, `ftp:`, `data:`, relative Adressen, leere Eingaben —
/// wird abgelehnt.
///
/// **Nutzerinfo, Query und Zugangsdaten im Pfad sind erlaubt** (Nr. 2): Viele Anbieter hängen ihren
/// Zugang an die Adresse. Das ist der Grund, warum die Adresse ein Geheimnis ist und nur im
/// Schlüsselbund liegt (`EPGAddressStore`), nie in SwiftData oder im Protokoll.
///
/// Dieselbe Prüfung gilt für den Import (`M3UEPGAddressResolution.validHTTPURL` delegiert hierher),
/// die Eingabe in der Liste und später die Kopplung — drei Fassungen derselben Regel liefen
/// auseinander.
public enum EPGFeedAddress {
    /// Die geprüfte Adresse oder `nil`. Führender und folgender Leerraum wird entfernt.
    public static func validated(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else { return nil }
        return url
    }
}
