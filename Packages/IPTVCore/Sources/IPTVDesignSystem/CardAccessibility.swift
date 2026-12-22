import Foundation

/// VoiceOver-Inhalt einer Karte (B-898 R2, Plan 8): **Eine Karte ist ein Element**
/// mit Titel, Meta und Restzeit im Label und dem Fortschritt als lokalisiertem Wert. Der Balken
/// selbst und die Abzeichen bleiben stumm; ihre Auskunft steht hier.
public enum CardAccessibility {
    /// Fortschritt in ganzen Prozent (0 bis 100), `nil` ohne Fortschritt.
    public static func progressPercent(_ progress: Double?) -> Int? {
        guard let progress, progress.isFinite else { return nil }
        return Int((min(max(progress, 0), 1) * 100).rounded())
    }

    /// Lokalisierter Wert, z. B. „37 Prozent gesehen“; `nil` ohne Fortschritt.
    ///
    /// **Host-Lokalisierungsvertrag (B-808):** Der Schlüssel liegt in `Apple/Shared/Localizable.xcstrings`
    /// (App-Bundle). Die Zahl bleibt eine Zeichenkette bis in die Einsetzung (`%@`, Projektregel
    /// B-598/B-593).
    public static func progressValue(_ progress: Double?) -> String? {
        guard let percent = progressPercent(progress) else { return nil }
        return String(localized: "\(String(percent)) Prozent gesehen")
    }

    /// Label aus den gefüllten Teilen, mit Komma verbunden; leere Teile entfallen.
    public static func label(parts: [String?]) -> String {
        parts.compactMap { part -> String? in
            guard let trimmed = part?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else { return nil }
            return trimmed
        }.joined(separator: ", ")
    }
}
