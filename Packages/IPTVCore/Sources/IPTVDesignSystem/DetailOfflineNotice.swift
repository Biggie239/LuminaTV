import SwiftUI

/// Einheitliche Offline-Erklärung unter dem bekannten Detail-Hero (B-653). Der aufrufende
/// Screen entscheidet, welche Online-Daten fehlen; diese View entscheidet nur über die Form.
///
/// **Warum hier und nicht in der Download-Anbindung einer einzelnen Seite (B-697).** Der Baustein
/// stand in `MovieDetailScreen+Downloads.swift`, wurde aber von drei Bildschirmen benutzt — Film,
/// Xtream-Serie und M3U-Serie. Er hängt an keinem Modell und an keiner Download-Buchführung,
/// sondern nur an SwiftUI: reine Form, wie `ContentPosterCard`. Reine
/// Verschiebung, kein Verhaltensunterschied.
///
/// Die sichtbaren Texte bleiben in den App-Tabellen: `title` und `message` kommen fertig übersetzt
/// von der Aufrufstelle, und SwiftUI löst den Schlüssel des Knopfes weiterhin gegen das
/// Haupt-Bundle auf. Die Lokalisierungsprüfung durchsucht die Paketquellen ohnehin mit.
///
/// **Neu eingekleidet in R5b (B-898):** eine Hinweiszeile in Tokens statt des Systembausteins — Fläche 2,
/// Radius Karte, Texte in den Schriftrollen, „Erneut versuchen“ als Sekundärknopf (nie Amber). Die
/// Wortlaute und die B-653-Regeln, wann der Hinweis erscheint, sind unverändert. Auf dem Apple TV gibt es
/// diesen Baustein nicht (kein Aufrufer).
public struct DetailOfflineNotice: View {
    private let title: String
    private let message: String
    private let onRetry: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    public init(title: String, message: String, onRetry: @escaping () -> Void) {
        self.title = title
        self.message = message
        self.onRetry = onRetry
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s12) {
            Label(title, systemImage: "wifi.slash")
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(TextRole.description.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .fixedSize(horizontal: false, vertical: true)
            Button("Erneut versuchen", action: onRetry)
                .buttonStyle(.leinwandSecondary)
        }
        .detailNoticeCard()
    }
}

public extension View {
    /// Fläche einer Hinweiszeile auf der Detailseite (B-898 R5b): Fläche 2, Radius Karte, Innenabstand 16,
    /// über die volle Breite linksbündig.
    func detailNoticeCard() -> some View {
        modifier(DetailNoticeCard())
    }
}

private struct DetailNoticeCard: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.s16)
            .background(
                DesignTokens.surface2(for: colorScheme),
                in: RoundedRectangle(cornerRadius: Radius.current.card, style: .continuous)
            )
    }
}
