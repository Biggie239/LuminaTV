import Foundation

/// **Alle Texte mit Zählwort** (B-843): Der String Catalog führt je Sprache eine Einzahl- und eine
/// Mehrzahl-Form, ausgewählt nach der übergebenen Zahl.
///
/// Der Rohwert ist der Katalogschlüssel. Das `%lld` darin ist Absicht und nur hier erlaubt: Die
/// Plural-Auswahl braucht eine echte Zahl, eine als `%@` eingesetzte Zeichenkette kann sie nicht
/// auswerten. Der Tausenderpunkt kommt dabei aus der Formatierung. Die Lokalisierungsprüfung
/// gleicht diese Liste mit den Plural-Einträgen des Katalogs ab, damit ein Tippfehler im Schlüssel
/// nicht erst im englischen Betrieb auffällt.
enum CountedText: String, CaseIterable, Sendable {
    // Bausteine, die sich mit Bezeichnern und Trennern zu längeren Texten verbinden lassen.
    case entries = "%lld Einträge"
    case episodes = "%lld Folgen"
    case channels = "%lld Kanäle"
    case programmes = "%lld Sendungen"
    case categories = "%lld Kategorien"
    case sources = "%lld Quellen"
    case reports = "%lld Berichte"
    case stations = "%lld Sender"
    case titles = "%lld Titel"
    case seasons = "%lld Staffeln"
    case movies = "%lld Filme"
    case series = "%lld Serien"

    // Ganze Sätze: Das Verb richtet sich nach der Zahl, also braucht jeder Satz beide Formen.
    case sourcesTransferred = "%lld Quellen übertragen."
    case connectionSucceeded = "Verbindung erfolgreich — %lld Kanäle."
    case downloadSequentially = "%lld Folgen werden nacheinander heruntergeladen."
    case downloadOverCellular = "%lld Folgen werden nacheinander über Mobilfunk oder einen persönlichen Hotspot heruntergeladen."
    case downloadQueuedForUnrestricted = "%lld Folgen werden vorgemerkt und später bei einer unbeschränkten Verbindung geladen."
    case downloadQueued = "%lld Folgen werden vorgemerkt und starten bei passender Verbindung."
    case downloadCellularExempt = "%lld Folgen mit Freigabe für Mobilfunk und Hotspots bleiben ausgenommen und starten nur einzeln."
    case downloadRejected = "%lld Folgen konnten nicht vorgemerkt werden."
    case downloadPermanentlyUnavailable = "%lld Folgen dauerhaft nicht ladbar"
    case downloadsRemoved = "%lld ruhende Downloads und fertige Dateien werden entfernt."
    case downloadsUnchanged = "%lld Downloads blieben unverändert, weil sich ihr Zustand inzwischen geändert hat."
    case startsInSeconds = "Startet in %lld Sekunden"
    case showAllCast = "Alle %lld Besetzungsmitglieder zeigen"
    /// B-876: Hinweis nach einer falschen PIN, solange noch freie Versuche übrig sind.
    case pinAttemptsLeft = "Falsche PIN. Noch %lld Versuche ohne Wartezeit."
    /// B-906: Rückfragen der Sammelknöpfe auf der Seite „Inhalt“.
    case hideAllCategories = "Alle %lld Kategorien ausblenden?"
    case showAllCategories = "Alle %lld ausgeblendeten Kategorien anzeigen?"
    /// B-970: Zählerzeile im Import-Vollbild („8.412 Titel geladen“).
    case titlesLoaded = "%lld Titel geladen"

    func callAsFunction(_ count: Int) -> String {
        localized(count, bundle: .main, locale: .current)
    }

    /// Bundle und Locale sind wählbar, damit der Host-Test beide Sprachen unabhängig von der
    /// Simulator-Sprache prüft.
    func localized(_ count: Int, bundle: Bundle, locale: Locale) -> String {
        String(format: bundle.localizedString(forKey: rawValue, value: nil, table: nil), locale: locale, count)
    }
}
