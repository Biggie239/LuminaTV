import Foundation
import IPTVModels

/// **Stabile Kennung einer Entdecken-Sektion** (B-786).
///
/// Bis hierher reichte `discover-<art>`, weil es je Art genau eine Sektion gab. Mit mehreren
/// wählbaren Kategorien kollidiert das sofort — und die Kennung trägt mehr als nur
/// SwiftUI-Identität: `HomeDataChangeID.discover` entscheidet daran, ob die Startseite neu baut,
/// und der gezielte Poster-Nachlauf (`HomeScreen+PosterRefresh.swift`) findet über sie seine Reihe
/// wieder. Zwei gleiche Kennungen hießen dort: Nachgeladene Plakate landen in der falschen Reihe.
///
/// Liegt im Paket und nicht im App-Ziel, damit der normale Paket-Testlauf sie abdeckt — gehostete
/// Tests laufen in einem eigenen Schema.
public enum DiscoverSectionIdentity {
    /// - Parameter groupTitle: Gruppentitel der Kategorie; `nil` oder leer meint „Ohne Gruppe".
    public static func sectionID(kind: ChannelKind, groupTitle: String?) -> String {
        "discover-\(kind.rawValue)-\(groupComponent(for: groupTitle))"
    }

    /// **Leerer Titel und `nil` sind derselbe Eimer.** Das Gruppen-Verzeichnis fasst leere
    /// Altwerte zu „Ohne Gruppe" (`nil`) zusammen — dieselbe Faltung wie `groupTitlesMatch` an der
    /// Rückauflösung. Ohne sie bekämen zwei Sektionen, die auf dieselbe Gruppe zeigen,
    /// verschiedene Kennungen.
    ///
    /// **Kein Sentinel-Text für „Ohne Gruppe".** Ein Platzhalter wie `"ohne-gruppe"` wäre ein
    /// Name, den ein Anbieter theoretisch selbst vergeben kann. Stattdessen unterscheidet ein
    /// Präfix die beiden Fälle bauartbedingt: `n` für den `nil`-Eimer, `g:` für einen echten
    /// Titel. Danach kann kein Kategoriename mehr mit dem `nil`-Fall zusammenfallen.
    private static func groupComponent(for groupTitle: String?) -> String {
        let gefaltet = groupTitle?.isEmpty == true ? nil : groupTitle
        return gefaltet.map { "g:\($0)" } ?? "n"
    }
}
