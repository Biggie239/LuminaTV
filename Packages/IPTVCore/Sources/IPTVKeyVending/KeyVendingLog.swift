import Foundation
import os

/// Protokoll des Abhol-Wegs — **ausschliesslich Zustandsübergänge**.
///
/// Was hier niemals hineingehört: der Schlüssel, sein Abdruck, die
/// Attest-Kennung, IP-Adressen. Was hineingehört: ob ein Schritt lief und wie er
/// ausging. Ohne diese Auskunft ist der Weg von aussen unbeobachtbar — er ist
/// bewusst still, und Stille lässt sich nicht von einem Fehler unterscheiden.
enum KeyVendingLog {
    /// TMDB-Schlüssel für 2.0 (B-902). Dieselbe Kategorie wie in 1.1; die TheTVDB-Kategorie
    /// `tvdb-token-vending` entfiel mit dem Austausch des Abholwegs (PR 3).
    static let tmdbLogger = Logger(subsystem: "de.lokalwerk.iptv", category: "tmdb-key-vending")
}
