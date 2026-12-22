import Foundation

/// Kanonischer Schlüssel für die Verknüpfung eines Live-Senders mit XMLTV-Programmen.
/// Anbieter liefern denselben Wert häufig mit abweichender Groß-/Kleinschreibung oder umgebendem
/// Whitespace. Ohne eine gemeinsame Normalisierung wirkt ein vorhandener Programmführer dann wie
/// eine echte EPG-Lücke.
public enum EPGChannelID {
    /// Leere Kennungen bleiben `nil`; sonst wird nur umgebender Whitespace entfernt und der
    /// Vergleich unabhängig von Groß-/Kleinschreibung gemacht. Inhaltliche Zeichen und innere
    /// Leerzeichen bleiben unverändert, damit unterschiedliche Anbieterkennungen nicht
    /// versehentlich zusammenfallen.
    public static func normalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }
}
