import SwiftUI

/// Seitentitel der Leinwand-Sprache (B-898 R7a): Text in der Rolle Seitentitel als erste Zeile des
/// scrollenden Inhalts. Kein Hintergrund, kein Anhängsel, nichts bleibt oben stehen.
///
/// Für VoiceOver ist er eine Überschrift. Der gesetzte `navigationTitle` der Seite bleibt dem System
/// für das Rücksprung-Menü erhalten; die Leiste selbst zeichnet ihn nicht
/// (`hidesNavigationBarTitle`). Bei Bedienungshilfe-Schriftgrößen gilt wie bisher: zwei Zeilen und
/// Schrumpfen bis 80 % (Regel des früheren festen Kopfs).
public struct LeinwandPageTitle: View {
    public let content: Text
    public let metrics: PageTitleMetrics
    /// `false`, wenn der Container (etwa `contentMargins` einer `List`) den Rand schon trägt (B-898 R7d): Der Titel
    /// steht dann ohne eigene seitliche Einrückung und damit trotzdem auf der Randlinie, nicht doppelt eingerückt.
    public let appliesHorizontalMargin: Bool
    /// Der wörtliche Titel, wenn der Baustein ihn als Zeichenkette bekommen hat (nur dafür meldet ihn die Debug-Marke).
    private let verbatimTitle: String?

    /// Kennung der Messmarke (nur Debug, `DesignMeasure`).
    public static let measureID = "page-title"

    @Environment(\.colorScheme) private var colorScheme

    public init(_ content: Text, metrics: PageTitleMetrics, appliesHorizontalMargin: Bool = true) {
        self.content = content
        self.metrics = metrics
        self.appliesHorizontalMargin = appliesHorizontalMargin
        self.verbatimTitle = nil
    }

    /// Wörtlicher Titel (Name vom Anbieter, nie ein Übersetzungsschlüssel). Unter `measureID` meldet die Debug-Marke
    /// genau diese Zeichenkette — damit ein Test belegen kann, **welcher Name im Kopf steht**.
    public init(verbatim title: String, metrics: PageTitleMetrics, appliesHorizontalMargin: Bool = true) {
        self.content = Text(verbatim: title)
        self.metrics = metrics
        self.appliesHorizontalMargin = appliesHorizontalMargin
        self.verbatimTitle = title
    }

    public var body: some View {
        content
            .font(metrics.role.font)
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .lineLimit(PageTitleMetrics.lineLimit)
            .minimumScaleFactor(PageTitleMetrics.minimumScaleFactor)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            // Nur Debug: Messmarke für den gehosteten Messtest der Kategorienliste (Randlinie).
            .designMeasured(Self.measureID)
            .designReportedText(Self.measureID, verbatimTitle)
            .padding(.horizontal, appliesHorizontalMargin ? metrics.horizontalMargin : 0)
            .padding(.top, metrics.topSpacing)
            .padding(.bottom, metrics.bottomSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
