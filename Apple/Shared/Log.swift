import OSLog

/// Zentraler Logger-Katalog für die App-Ziele (B-768).
///
/// `Apple/Shared` wird sowohl vom iOS- als auch vom tvOS-Target kompiliert (`project.yml`), und
/// `Apple/iOS`/`Apple/tvOS` landen jeweils im selben Target wie `Apple/Shared` — eine einzige
/// Datei reicht deshalb für alle drei Ordner. Vorher lag ein eigener
/// `Logger(subsystem: ..., category: ...)` je Datei, mit zwei Subsystem-Strings
/// (`de.lokalwerk.iptv` und `de.lokalwerk.iptv.ui`) und `PlaybackStartupProbe.subsystem` als
/// modulübergreifender Umweg für den Playback-Anteil. Jetzt gibt es EIN Subsystem für die ganze
/// App; die Kategorie trägt weiterhin den bisherigen Namen, nur mit dem Präfix `App.` davor.
enum Log {
    /// `TMDBKeyVendingBootstrap` — Abholweg des TMDB-Schlüssels beim App-Start (B-902).
    static let keyVending = Logger(subsystem: "de.lokalwerk.iptv", category: "App.tmdb-key-vending")
    /// `NowNextViewStore` — Now/Next-Cache je Kanal (tvgID).
    static let epgRead = Logger(subsystem: "de.lokalwerk.iptv", category: "App.EPG")
    /// `PlayerScreen+Content` — Live-Start-Watchdog-Spur (B-555-Diagnose).
    static let startupWatchdog = Logger(subsystem: "de.lokalwerk.iptv", category: "App.StartupWatchdog")
    /// `ChannelGroupScreen+Loading` — seitenweises Nachladen der Kanalliste.
    static let channelPagination = Logger(subsystem: "de.lokalwerk.iptv", category: "App.ChannelPagination")
    /// `VLCPlaybackEngine` — VLC-Zustandswechsel (B-555-Diagnose).
    static let engineState = Logger(subsystem: "de.lokalwerk.iptv", category: "App.EngineState")
    /// `PlaylistTransferService` (Apple/iOS) — Playlist-Übertragung an gekoppelte Geräte.
    static let playlistTransfer = Logger(subsystem: "de.lokalwerk.iptv", category: "App.PlaylistTransfer")
    /// `TopShelfStagePublisher` (Apple/tvOS) — Top-Shelf-Bühnendaten.
    static let topShelf = Logger(subsystem: "de.lokalwerk.iptv", category: "App.top-shelf")
    /// `MetricKitDiagnosticsSubscriber` — Absturz-/Hänger-Diagnosen aus MetricKit (B-769).
    static let metricKit = Logger(subsystem: "de.lokalwerk.iptv", category: "App.MetricKit")
    /// `SourceSwitchCoordinator+AutoRefresh` — automatische Aktualisierung beim Start, beim
    /// Vordergrundwechsel und beim Quellenwechsel (B-773/B-774).
    static let autoRefresh = Logger(subsystem: "de.lokalwerk.iptv", category: "App.AutoRefresh")
    /// `ImportFlowController` — abgelehnte Import-Starts, weil eine andere Instanz dieselbe Quelle
    /// bereits reserviert hält (Plan 2026-09-03 „Import-Reservierung", §0/§4). Bewusst nur ein
    /// Logeintrag statt einer Oberfläche: Mehrfenster ist aus, das Szenario ist auf dem
    /// ausgelieferten Stand nicht erreichbar — die Reservierung ist Absicherung, keine Funktion,
    /// die der Nutzer sieht.
    static let importReservation = Logger(subsystem: "de.lokalwerk.iptv", category: "App.ImportReservation")
    /// `VLCDiagnosticLogger` — Schwere und Herkunftsmodul von VLCs Meldungen, nie deren Text;
    /// nur bei gesetzter Umgebungsvariable `LUMINA_VLC_DIAGNOSE` (B-819, `PlaybackDiagnosticLog`).
    static let vlcDiagnostic = Logger(subsystem: "de.lokalwerk.iptv", category: "App.VLCDiagnose")
    /// `AppOrientationLock` — Diagnose der automatischen Querformat-Drehung (B-779).
    static let orientation = Logger(subsystem: "de.lokalwerk.iptv", category: "App.Orientation")
    /// `CatalogHeroStore` — Aufbau des Plakat-Kopfes über den Kategorienlisten (B-782). Trägt die
    /// Aufbaudauer und die Topfverteilung, die die Geräteabnahme braucht: Sie entscheidet, ob die
    /// größere TMDB-Beliebtheitsliste nachgerüstet wird (Plan 10.3).
    static let catalogHero = Logger(subsystem: "de.lokalwerk.iptv", category: "App.CatalogHero")

    /// `TrendingRailStore` — der gespeicherte Beliebt-Abgleich (B-826): wiederhergestellt, Scan
    /// fehlgeschlagen, nicht abgelegt. Nur Zähler, nie Titel oder Adressen.
    static let trendingMatches = Logger(subsystem: "de.lokalwerk.iptv", category: "App.TrendingMatches")

    /// `SourceSwitchTimingRecorder` — die zweite Messklammer aus B-788: die Zeit zwischen dem
    /// Ende eines Imports und der stehenden Startseite. Eigene Kategorie, weil diese Zeilen
    /// zusammen mit `import-timing` geerntet und danach wieder verworfen werden.
    static let sourceSwitch = Logger(subsystem: "de.lokalwerk.iptv", category: "App.SourceSwitch")

    /// `LegacyEnrichmentPurge` (B-822, PR 6): der einmalige Aufräumlauf der TMDB-Alt-Caches.
    static let legacyPurge = Logger(subsystem: "de.lokalwerk.iptv", category: "App.LegacyPurge")
    /// `HomeContent` (B-918): Spur des Marken-Leerzustands „keine Quelle", der beim Tab-Wechsel
    /// aufblitzte, obwohl eine Quelle eingerichtet war. `notice`, damit er per sysdiagnose
    /// zurückkommt.
    static let homeEmptyState = Logger(subsystem: "de.lokalwerk.iptv", category: "App.HomeEmptyState")
    /// B-874: Testdaten-Modus (nur Debug im Simulator).
    static let testData = Logger(subsystem: "de.lokalwerk.iptv", category: "App.TestData")
}
