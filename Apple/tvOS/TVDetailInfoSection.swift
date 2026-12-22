import SwiftUI
import IPTVDesignSystem
import IPTVMetadata

/// **Informationen unter der Bühne der tvOS-Detailseiten** (B-841, Film und Serie; B-898 R6a in Tokens):
/// Besetzung und „Regie · Drehbuch“ — dieselben Blöcke und dieselbe Reihenfolge wie auf iPhone und iPad
/// (`DetailCastRail`, `CrewLine`).
///
/// Die Daten kommen aus denselben Quellen wie auf iOS (`richDetail`, bei Xtream-Serien mit Vorrang des
/// Anbieters); hier wird nichts nachgeladen. **Jeder Block entfällt still, wenn ihm Daten fehlen**
/// (Anreicherung ist Komfort, B-474). Beide Blöcke sind Fokusziele: Ohne sie käme die Seite per
/// Fernbedienung nicht bis hierher, und eine ScrollView ohne erreichbaren Inhalt scrollt auf der Apple TV
/// nicht.
///
/// Maße und Schriften nur aus Tokens: Reihentitel in der Rolle „Reihentitel“, `CastCircle` mit dem
/// Durchmesser der Apple TV (`ControlMetrics.tv`), Abstände aus `GridMetrics`. Fehlt ein Foto, stehen die
/// Initialen auf Fläche 2 (kein Farbverlauf).
struct TVDetailInfoSection: View {
    let cast: [CastMember]
    let director: String?
    let writers: [String]

    @Environment(\.colorScheme) private var colorScheme

    private static var grid: GridMetrics { GridMetrics(windowWidth: 0, isTV: true) }

    /// Folgt unterhalb der Bühne überhaupt etwas aus diesem Abschnitt? Steuert Pfeil der Film-Bühne und
    /// entscheidet, ob der Abschnitt gebaut wird.
    static func hasContent(cast: [CastMember], director: String?, writers: [String]) -> Bool {
        DetailStageContent.hasInfoSection(castCount: cast.count, director: director, writers: writers)
    }

    var body: some View {
        // Abschnitt zu Abschnitt: ein Rollenabstand (`stageToFirstSection`, 64).
        VStack(alignment: .leading, spacing: Self.grid.stageToFirstSection) {
            castSection
            footer
        }
        // Aus der Knopfreihe geht „nach unten“ in den Abschnitt, egal wie weit rechts der Fokus
        // gerade steht.
        .focusSection()
    }

    // MARK: - Besetzung

    @ViewBuilder
    private var castSection: some View {
        if !cast.isEmpty {
            VStack(alignment: .leading, spacing: Self.grid.rowTitleToCards) {
                Text("Besetzung")
                    .font(TextRole.rowTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .accessibilityAddTraits(.isHeader)
                // Die ganze Besetzung, wie auf dem iPhone — die Reihe scrollt waagerecht. Die Kreise haben
                // keine Tap-Aktion; `TVFocusableCastCircle` macht sie erreichbar UND zeigt den Fokus als
                // Ring ums Bild (ein nacktes `focusable()` zeichnet auf tvOS kein verlässliches Chrome).
                // Kein Beschnitt, damit der Ring nicht abreißt.
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: Self.grid.columnGap) {
                        ForEach(Array(cast.enumerated()), id: \.offset) { _, member in
                            TVFocusableCastCircle(
                                name: member.name, role: member.character,
                                imageURL: member.profileURL.flatMap(URL.init(string:))
                            )
                        }
                    }
                    .padding(.vertical, Spacing.s8)
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .focusSection()
            }
        }
    }

    // MARK: - Regie, Drehbuch

    /// „Regie … · Drehbuch …“ als Fokusziel: Es ist Lesestoff, aber ohne Fokusziel bliebe es auf Seiten
    /// ohne Besetzung unerreichbar. `TVReadingBlock` zeigt den Fokus als Akzentstreifen;
    /// der negative Einzug hält den Text bündig mit der Besetzung, der Streifen hängt in den Seitenrand.
    @ViewBuilder
    private var footer: some View {
        if DetailStageContent.hasCrew(director: director, writers: writers) {
            TVReadingBlock(colorScheme: colorScheme) {
                CrewLine(director: director, writers: writers, font: TextRole.description.font)
            }
            .padding(.leading, -Self.readingBlockLeadingInset)
        }
    }

    /// Streifen (8) plus Abstand (20) aus `TVReadingBlock` — so weit rückt der Block nach links.
    private static var readingBlockLeadingInset: CGFloat { Spacing.s8 + Spacing.s20 }
}

/// Besetzungskreis mit sichtbarem Fokus: ein Ring ums runde Bild im Fokusring der Leinwand-Sprache
/// (`iptvTvFocusRing`). Bewusst ohne Vergrößerung — der Kreis löst nichts aus. Name und Rolle stehen
/// darunter (`CastCircle`, ein Element für VoiceOver).
private struct TVFocusableCastCircle: View {
    let name: String
    let role: String?
    let imageURL: URL?

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isFocused: Bool

    private static var diameter: CGFloat { ControlMetrics.tv.castCircle }

    var body: some View {
        CastCircle(name: name, imageURL: imageURL, role: role, diameter: Self.diameter)
            .overlay(alignment: .top) {
                Color.clear
                    .frame(width: Self.diameter, height: Self.diameter)
                    .iptvTvFocusRing(Circle(), isFocused: isFocused, scheme: colorScheme)
            }
            .focusable()
            .focused($isFocused)
    }
}
