import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels

/// Sprachpräfixe aus Provider-Titeln sind für Suche und Metadaten weiterhin relevant, sollen aber
/// in der sichtbaren Detail-Bühne nicht vor dem eigentlichen Werkstitel stehen.
enum DetailHeroTitle {
    /// Derselbe Anzeigename wie im Raster (B-716) — und ausdrücklich **nicht** der Suchschlüssel:
    /// Auf einer Detail-Bühne gehören Qualität und Erscheinungsjahr zur Auskunft.
    static func display(_ rawTitle: String) -> String {
        TitleSanitizer.displayTitle(rawTitle)
    }
}

// MARK: - CrewLine

/// „Regie … · Drehbuch …" als eine Zeile. Fehlen beide Angaben → nichts.
struct CrewLine: View {
    let director: String?
    let writers: [String]
    /// Schrift der Zeile. iPhone und iPad nehmen den Standard; die Apple TV reicht eine feste
    /// Größe ab 24 pt durch (B-841).
    var font: Font = .subheadline

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if hasContent {
            // `AttributedString` statt `Text`-Konkatenation (`+` ist ab iOS 26 deprecated) —
            // erlaubt gemischte Label-/Wert-Farben in einer umbrechenden Zeile.
            Text(attributed)
                .font(font)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hasContent: Bool {
        DetailStageContent.hasCrew(director: director, writers: writers)
    }

    private var cleanedWriters: [String] {
        writers.filter { !$0.isEmpty }
    }

    private var attributed: AttributedString {
        let secondary = DesignTokens.secondaryText(for: scheme)
        let primary = DesignTokens.primaryText(for: scheme)
        var result = AttributedString()
        var needsSeparator = false
        if let director, !director.isEmpty {
            result += styled(String(localized: "Regie "), secondary)
            result += styled(director, primary)
            needsSeparator = true
        }
        if !cleanedWriters.isEmpty {
            if needsSeparator {
                result += styled("   ·   ", secondary)
            }
            result += styled(String(localized: "Drehbuch "), secondary)
            result += styled(cleanedWriters.joined(separator: ", "), primary)
        }
        return result
    }

    private func styled(_ string: String, _ color: Color) -> AttributedString {
        var attributed = AttributedString(string)
        attributed.foregroundColor = color
        return attributed
    }
}
