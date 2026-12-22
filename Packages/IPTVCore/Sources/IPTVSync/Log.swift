import OSLog

/// Zentraler Logger-Katalog für `IPTVSync` (B-768).
///
/// Vorher hatte jede Datei ihren eigenen `Logger(subsystem: ..., category: ...)` — mit zwei
/// unterschiedlichen Subsystem-Strings in diesem Modul allein (`de.lokalwerk.iptv.sync` und, an
/// einer Stelle abweichend, `de.lokalwerk.iptv`). Jetzt gibt es EIN Subsystem für die ganze App;
/// die Kategorie trägt weiterhin den bisherigen Namen, nur mit dem Modul-Präfix `IPTVSync.`
/// davor — Filter aus Doku, Console.app und Skripten bleiben dadurch wiedererkennbar.
enum Log {
    /// `CloudKitSyncStatus` — Kontostand und Sync-Zustand aus CloudKit.
    static let cloudKit = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVSync.CloudKit")
    /// `SourceImporter` — Fortschritt und Ausgang eines Quellen-Imports.
    static let sourceImporter = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVSync.SourceImporter")
    /// `ChannelFetch+Generation` — Marker-Zugriff und konsistentes Lesen des Katalogs.
    static let catalogRead = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVSync.CatalogRead")
    /// `DiscoverGroupSelectionLoader` — Auswahl der Entdecken-Gruppen.
    static let discoverGroupSelection = Logger(
        subsystem: "de.lokalwerk.iptv", category: "IPTVSync.DiscoverGroupSelection"
    )
    /// `ChannelCacheRepository+CatalogGenerations` — Generations-Lebenszyklus des Katalogs.
    static let catalogSwap = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVSync.CatalogSwap")
    /// `FavoriteEpisodeMigration` — Migration alter Favoriten-Episodenzeilen.
    static let favoriteMigration = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVSync.FavoriteMigration")
    /// `AppResetEngine` — wiederaufnehmbarer App-Reset (B-728).
    static let appReset = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVSync.AppReset")
    /// `EPGImportDiagnostics` — Kennzahlen des EPG-Imports (B-599).
    static let epg = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVSync.EPG")
    /// `EPGSourceRepository`, `EPGAddressStore` — Liste eigener EPG-Quellen (B-905). Nur Zahlen,
    /// Wörter und Fehlercodes, nie Adressen, Namen oder Kennungen aus Nutzereingaben.
    static let epgSources = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVSync.EPGSources")
    /// `ModelContainerBootstrap` — gescheiterter Store-Start und lokaler Neuaufbau (B-871). Öffentlich
    /// stehen nur Codes und Enums, nie Pfade oder `localizedDescription` (ADR 0002).
    static let storeBootstrap = Logger(subsystem: "de.lokalwerk.iptv", category: "IPTVSync.StoreBootstrap")
    /// Sammelstelle für sonst stumme `try?`-Fehlschläge (B-768, siehe `logQuietFailure`) — nur
    /// Typ und Fehlercode, nie Freitext.
    ///
    /// **Trägt bewusst das `App.`-Präfix statt `IPTVSync.`:** Der Kanal ist älter als der Umzug
    /// der Funktion hierher und wird am Gerät so gefiltert. Ein umbenannter Kanal hätte die Spur
    /// aller bisherigen Aufrufer zerschnitten.
    static let quietFailure = Logger(subsystem: "de.lokalwerk.iptv", category: "App.QuietFailure")
}
