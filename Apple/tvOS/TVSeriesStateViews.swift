import IPTVDesignSystem
import SwiftUI

/// **Ladezustand der Serien-Detailseite auf dem Apple TV** (B-898 R6b, Plan R6 4.5, Annahme A8): der Boden, der
/// Titel an der Bühnenposition (links unten im Auslauf, dieselbe Bühne wie die geladene Seite) und die Ladeanzeige
/// an der Stelle der Beschreibung — **kein Bild, keine Knöpfe**. Die geladene Seite erscheint frisch und setzt
/// ihren Startfokus.
///
/// **Fokusziel (Befund aus dem Ist-Protokoll Schritt 15):** Solange nichts auf der Seite fokussierbar war, lag der Fokus
/// in der Tab-Leiste, und „Menü“ verließ die App statt zurückzuführen. Die Ladeanzeige ist deshalb ein
/// (unsichtbar markiertes) Fokusziel: Der Fokus liegt im Inhalt, „Menü“ führt zurück. Es ist kein Knopf und löst
/// nichts aus; VoiceOver sagt „Wird geladen…“.
struct TVSeriesLoadingView: View {
    let title: String
    var isTitleHeld = false
    let arrangement: TVDetailStageMetrics.Arrangement

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let grid = GridMetrics(windowWidth: proxy.size.width, isTV: true)
            let metrics = TVSeriesDetailLayout.stageMetrics(
                for: proxy, arrangement: arrangement,
                rows: TVDetailStageMetrics.Rows(meta: true, ratings: true, description: true),
                contentLeading: proxy.safeAreaInsets.leading + grid.margin
            )
            TVDetailStageView(
                metrics: metrics, kind: .series, title: title, isTitleHeld: isTitleHeld, meta: .init(), ratings: [], descriptionText: nil,
                sceneURL: nil, posterURL: nil, progressFraction: nil,
                notice: { loadingIndicator },
                actions: { EmptyView() }
            )
            .frame(width: metrics.screen.width, height: metrics.stageHeight, alignment: .top)
        }
        .background(DesignTokens.background(for: colorScheme).ignoresSafeArea())
        .ignoresSafeArea()
    }

    private var loadingIndicator: some View {
        ProgressView()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .focusable()
            .focusEffectDisabled()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Wird geladen…"))
    }
}

/// **Fehlerzustand der Serien-Detailseite auf dem Apple TV** (B-898 R6b): zentrierte Meldung auf dem Boden,
/// „Erneut versuchen“ als Sekundärknopf **mit Fokus** — nie eine Seite ohne Fokusziel.
///
/// **Fassungsknopf (B-908 P4d-2, TV6):** Lädt die gewählte Fassung nicht, ist der Rückwechsel der Ausweg: Mit Darstellung
/// steht unter „Erneut versuchen“ der Knopf „Fassung wählen“. Der Startfokus bleibt „Erneut versuchen“; entfällt der Knopf
/// unter dem Fokus, kehrt der Fokus dorthin zurück.
struct TVSeriesErrorView: View {
    let message: String
    var version: DetailVersionPresentation?
    var onSelectVersion: (DetailVersionChoice) -> Void = { _ in }
    let onRetry: () -> Void

    private enum Field: Hashable { case retry, version }

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var focus: Field?

    var body: some View {
        VStack(spacing: Spacing.s24) {
            Image(systemName: "exclamationmark.triangle")
                .font(TextRole.rowTitle.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .accessibilityHidden(true)
            Text(verbatim: message)
                .font(TextRole.description.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .multilineTextAlignment(.center)
                .frame(maxWidth: GridMetrics(windowWidth: 0, isTV: true).columnSpanWidth(TVHomeStageMetrics.textColumns))
            Button("Erneut versuchen", action: onRetry)
                .buttonStyle(.leinwandSecondary(controls: .tv))
                .focused($focus, equals: .retry)
            if let version {
                TVVersionButton(version: version, onSelect: onSelectVersion, showsTitle: true)
                    .focused($focus, equals: .version)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignTokens.background(for: colorScheme).ignoresSafeArea())
        .defaultFocus($focus, .retry)
        .onChange(of: focus) { oldValue, newValue in
            if oldValue == .version, newValue == nil, version == nil { focus = .retry }
        }
        .onChange(of: version == nil) { _, isGone in
            if isGone, focus == .version { focus = .retry }
        }
    }
}
