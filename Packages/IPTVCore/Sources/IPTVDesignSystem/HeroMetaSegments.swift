import Foundation

/// Ein Segment der Meta-Zeile einer Home-Bühne — Bewertung, Jahr oder Genre (B-597).
public struct HeroMetaSegment: Identifiable, Equatable, Sendable {
    /// Position in der Zeile, ab 0. Die Ansicht setzt den Trennpunkt vor jedem Segment ab dem
    /// zweiten — sie braucht dafür keine eigene Zählung.
    public let id: Int
    public let text: String
    /// Nur die Bewertung trägt die Akzentfarbe; die Farbwahl selbst bleibt bei der Ansicht, damit
    /// diese Datei ohne SwiftUI auskommt und rein prüfbar bleibt.
    public let isRating: Bool
}

/// Die Meta-Zeile beider Home-Bühnen — **eine** Quelle für iPhone/iPad und Apple TV (B-597).
///
/// **Warum geteilt und nicht zweimal geschrieben:** Der Produktentscheid lautet, dass beide Bühnen
/// dieselben drei Angaben in derselben Reihenfolge zeigen — unterschiedliche Angaben auf derselben
/// Bühne wirken beim Gerätewechsel wie ein Fehler. Als geteilte Funktion ist das strukturell
/// garantiert statt eine Frage der Sorgfalt beim nächsten Anfassen.
///
/// Rein und ohne Ansichtsbezug: Reihenfolge, Leerfeld-Verhalten und das Sternchen der Bewertung
/// sind damit ohne Oberfläche prüfbar.
public enum HeroMetaSegments {
    /// Baut die Zeile aus den drei Feldern. Leere und fehlende Felder entfallen geräuschlos — die
    /// Bühnen hängen ihren Inhaltsblock am unteren Rand auf und behalten ihre Höhe, es springt
    /// also nichts, wenn ein Feld im Cache fehlt.
    ///
    /// **`isAccessibilitySize` lässt das Genre weg** (B-800). Die Bühnen haben eine feste Höhe; bei
    /// Accessibility-Textgrößen muss die Zeile einzeilig bleiben, sonst läuft sie über oder drückt
    /// den Inhaltsblock auseinander. Der Entscheid liegt hier und nicht bei den Ansichten: Vorher
    /// trug ihn jede Bühne als eigener Dreisatz an ihrer Aufrufstelle, und die neueste vergaß ihn
    /// prompt. `accessibilityPhrase` bleibt davon unberührt vollständig —
    /// der Platz auf dem Bildschirm ist knapp, die Ansage ist es nicht.
    public static func build(
        ratingText: String?,
        yearText: String?,
        genreText: String?,
        isAccessibilitySize: Bool = false
    ) -> [HeroMetaSegment] {
        let genreText = isAccessibilitySize ? nil : genreText
        var segments: [HeroMetaSegment] = []
        if let ratingText, !ratingText.isEmpty {
            segments.append(HeroMetaSegment(id: segments.count, text: "★ \(ratingText)", isRating: true))
        }
        if let yearText, !yearText.isEmpty {
            segments.append(HeroMetaSegment(id: segments.count, text: yearText, isRating: false))
        }
        // B-594: Genre als drittes Segment statt eigener Zeile — hält den Inhaltsblock flach,
        // damit er nicht weiter ins Bild wächst als nötig.
        if let genreText, !genreText.isEmpty {
            segments.append(HeroMetaSegment(id: segments.count, text: genreText, isRating: false))
        }
        return segments
    }

    /// Dieselben Angaben als ein VoiceOver-Satzteil — die Bühnen hängen ihn an ihr Label an, damit
    /// die Zeile als eine Ansage statt als drei Fragmente vorgelesen wird. Das Sternchen bleibt
    /// draußen: „Stern 7,8" ist keine Aussage, „Bewertung 7,8" schon.
    public static func accessibilityPhrase(
        ratingText: String?, yearText: String?, genreText: String?
    ) -> String {
        var parts: [String] = []
        if let ratingText, !ratingText.isEmpty {
            parts.append(String(localized: "Bewertung \(String(ratingText))"))
        }
        if let yearText, !yearText.isEmpty { parts.append(yearText) }
        if let genreText, !genreText.isEmpty { parts.append(genreText) }
        return parts.joined(separator: ", ")
    }
}
