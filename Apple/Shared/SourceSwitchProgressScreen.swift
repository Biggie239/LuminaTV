import SwiftUI
import IPTVDesignSystem
import IPTVSync

struct SourceSwitchProgressScreen: View {
    let coordinator: SourceSwitchCoordinator

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Gestaffelter Eintritt (B-970): Der Boden steht sofort, die Inhalte folgen.
    @State private var isRevealed = false
    #if os(tvOS)
    private enum FocusTarget: Hashable { case retry, returnAction }
    @FocusState private var focus: FocusTarget?
    #endif

    var body: some View {
        ZStack {
            DesignTokens.background(for: colorScheme)
                .ignoresSafeArea()

            // B-970: Filmstreifen hinter der Bühne; den Lese-Schleier trägt der Inhalt.
            FilmStripBackdrop(activity: backdropActivity)
                .ignoresSafeArea()

            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: columnSpacing) {
                        Spacer(minLength: 24)
                        // B-970: Der Lese-Schleier hängt an der Inhaltsgruppe, nicht an den Abstandshaltern.
                        VStack(spacing: columnSpacing) {
                            // B-970: Glyph im Ring, Wortmarke darunter (wie beim Import).
                            VStack(spacing: StatePanelMetrics.resolved(tv: Spacing.s16, touch: Spacing.s12)) {
                                ring
                                wordmark
                            }
                            .staggeredReveal(isRevealed, step: 0)
                            title
                                .staggeredReveal(isRevealed, step: 1)
                            // B-970: Die Stufen bleiben auch im kurzen Bereit-Zustand mit allen Haken stehen.
                            if coordinator.isPreparing || isReady {
                                progress
                                    .staggeredReveal(isRevealed, step: 2)
                            }
                            if coordinator.isRestoringPrevious { restoreHint }
                            if coordinator.isFailed { failureActions }
                        }
                        .readingScrim()
                        Spacer(minLength: 24)
                    }
                    .frame(maxWidth: columnWidth)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    .padding(.horizontal, columnInset)
                    .padding(.vertical, pageInset)
                }
                .scrollIndicators(.hidden)
            }
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityElement(children: .contain)
        // Erst nach dem ersten Bild umschalten, damit die Einblendung sichtbar animiert.
        .task { isRevealed = true }
        #if os(tvOS)
        .onExitCommand {
            // Während der Arbeit/Bestätigung nicht abbrechbar; ein Fehler darf sicher zurück.
            if coordinator.isFailed { coordinator.returnToPreviousSource() }
        }
        .onChange(of: coordinator.isFailed, initial: true) { _, failed in
            if failed { focus = .retry }
        }
        #endif
    }

    private var wordmark: some View {
        ImportWordmark(font: .statePanelWordmark)
    }

    private var ring: some View {
        ImportProgressRing(
            size: ringSize,
            isRunning: coordinator.isPreparing || coordinator.isRestoringPrevious,
            endStateSymbol: endStateSymbol,
            endStateColor: endStateColor,
            // „Quelle ist bereit“ steht nur rund 0,6 s; der Ring schließt sich deshalb schneller.
            closeDuration: Motion.ringCloseShort
        )
    }

    private var title: some View {
        VStack(spacing: Spacing.s8) {
            Text(titleText)
                .font(.statePanelHeadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            if let name = coordinator.targetDisplayName {
                Text(name)
                    .font(.statePanelSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            if let error = coordinator.errorMessage {
                Text(error)
                    .font(.statePanelBody)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .multilineTextAlignment(.center)
                    .padding(.top, Spacing.s8)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// Abstände der Fortschrittsspalte, auf allen Plattformen auf der Skala (R12 F3a/F3b): 18 zu 20
    /// und 10 zu 12 (je Gleichstand, der größere Wert).
    private static let progressGap = Spacing.s20
    private static let stageColumnGap = Spacing.s12

    private var progress: some View {
        VStack(spacing: Self.progressGap) {
            if coordinator.isPreparing {
                ImportShimmerBar(width: shimmerWidth, height: 8)
            }
            // B-970: drei gleich breite Kapseln nebeneinander; reicht die Breite nicht oder ist
            // Bedienungshilfen-Schrift eingestellt, untereinander in voller Breite.
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: Self.stageColumnGap) { stageViews }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Spacing.s12) { stageViews }
                    VStack(spacing: Self.stageColumnGap) { stageViews }
                }
            }
            if coordinator.isPreparing {
                Text("Dieser Wechsel kann nicht abgebrochen werden.")
                    .font(.statePanelNote)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Fortschritt: \(Text(verbatim: stageAccessibilityText))"))
        .accessibilityAddTraits(.updatesFrequently)
    }

    @ViewBuilder
    private var stageViews: some View {
        ForEach(SourceSwitchState.Stage.allCases, id: \.self) { stage in
            HStack(spacing: Spacing.s8) {
                Image(systemName: symbol(for: stage))
                    .accessibilityHidden(true)
                Text(label(for: stage))
                    .lineLimit(1)
            }
            .font(.statePanelStage)
            .foregroundStyle(stageColor(for: stage))
            #if os(tvOS)
            .padding(.horizontal, Spacing.s24)
            .frame(minHeight: Self.tvGrid.chip.height)
            #else
            .padding(.horizontal, Spacing.s16)
            .frame(minHeight: ControlMetrics.phone.minTarget.height)
            #endif
            // B-970: alle drei Kapseln gleich breit.
            .frame(minWidth: 0, maxWidth: .infinity)
            .background(
                Capsule().fill(DesignTokens.elevatedBackground(for: colorScheme))
            )
        }
    }

    private var restoreHint: some View {
        Text("Die bisherige Startseite wird wiederhergestellt.")
            .font(.statePanelNote)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.updatesFrequently)
    }

    /// E8, N2/N7: beide Knöpfe neutral und gleich groß. Apple TV: nebeneinander, solange sie passen; iPhone und iPad:
    /// untereinander in voller Spaltenbreite. Reihenfolge und Vorfokus unverändert (N10).
    private var failureActions: some View {
        #if os(tvOS)
        DialogButtonStack(spacing: buttonRowSpacing) { failureButtons }
        #else
        DialogButtonStack(spacing: buttonColumnSpacing) { failureButtons }
        #endif
    }

    @ViewBuilder
    private var failureButtons: some View {
        Button {
            coordinator.retry()
        } label: {
            DialogButtonLabel(title: "Erneut versuchen", symbol: "arrow.clockwise")
        }
        .dialogButtonStyle()
        #if os(tvOS)
        .focused($focus, equals: .retry)
        #endif

        Button {
            coordinator.returnToPreviousSource()
        } label: {
            DialogButtonLabel(title: returnButtonLabel, symbol: "arrow.uturn.backward")
        }
        .dialogButtonStyle()
        #if os(tvOS)
        .focused($focus, equals: .returnAction)
        #endif
    }

    private var ringSize: CGFloat {
        #if os(tvOS)
        200 // raster-ausnahme: Ringdurchmesser, gleich dem Import (B-970)
        #else
        150 // raster-ausnahme: Ringdurchmesser, gleich dem Import (B-970)
        #endif
    }

    private var shimmerWidth: CGFloat {
        #if os(tvOS)
        700
        #else
        300
        #endif
    }

    private var titleText: LocalizedStringKey {
        if coordinator.state.phase == .ready { return "Quelle ist bereit" }
        if coordinator.isRestoringPrevious { return "Zurück zur bisherigen Quelle" }
        if coordinator.isFailed { return "Quelle konnte nicht vorbereitet werden" }
        // **„gewechselt", nicht „aktualisiert"** (Gerätebefund 2026-08-17): Dieser Bildschirm lädt
        // nichts nach — er bereitet Kategorien, Startseite und Poster der ZIELquelle vor und schaltet
        // erst danach um. „Aktualisiert" beschrieb den Import und stand damit im Widerspruch zur
        // eigenen Fußzeile („Dieser Wechsel kann nicht abgebrochen werden"); am Gerät war deshalb
        // unklar, ob gerade der Katalog neu geladen wird.
        return "Quelle wird gewechselt"
    }

    private var isReady: Bool { coordinator.state.phase == .ready }

    /// Streifen laufen, solange vorbereitet oder zurückgebaut wird; bereit bremst sie aus, Fehler hält an.
    private var backdropActivity: FilmStripBackdrop.Activity {
        if coordinator.isPreparing || coordinator.isRestoringPrevious { return .running }
        return isReady ? .finished : .stopped
    }

    private var endStateSymbol: String? {
        if coordinator.state.phase == .ready { return "checkmark" }
        if coordinator.isFailed { return "exclamationmark" }
        return nil
    }

    private var endStateColor: Color {
        coordinator.isFailed ? failureColor : DesignTokens.primaryText(for: colorScheme)
    }

    private var returnButtonLabel: LocalizedStringKey {
        coordinator.previousSourceExists ? "Zur bisherigen Quelle" : "Zu den Quellen"
    }

    private func label(for stage: SourceSwitchState.Stage) -> LocalizedStringKey {
        switch stage {
        case .categories: "Kategorien"
        case .home: "Startseite"
        case .images: "Bilder"
        }
    }

    private func symbol(for stage: SourceSwitchState.Stage) -> String {
        if stageIsComplete(stage) { return "checkmark.circle.fill" }
        return coordinator.currentStage == stage ? "circle.dotted" : "circle"
    }

    private func stageColor(for stage: SourceSwitchState.Stage) -> Color {
        stageIsComplete(stage) || coordinator.currentStage == stage
            ? DesignTokens.primaryText(for: colorScheme)
            : DesignTokens.secondaryText(for: colorScheme)
    }

    private func stageIsComplete(_ stage: SourceSwitchState.Stage) -> Bool {
        guard let current = coordinator.currentStage else { return coordinator.state.phase == .ready }
        let stages = SourceSwitchState.Stage.allCases
        guard let currentIndex = stages.firstIndex(of: current),
              let stageIndex = stages.firstIndex(of: stage) else { return false }
        return stageIndex < currentIndex
    }

    private var stageAccessibilityText: String {
        guard let current = coordinator.currentStage else {
            return coordinator.state.phase == .ready
                ? String(localized: "Abgeschlossen")
                : String(localized: "Fehlgeschlagen")
        }
        switch current {
        case .categories:
            return String(localized: "Kategorien")
        case .home:
            return String(localized: "Startseite")
        case .images:
            return String(localized: "Bilder")
        }
    }
}

/// B-898 R10a-6: Maße ausgelagert, damit der Typ unter der Längengrenze bleibt.
extension SourceSwitchProgressScreen {
    // MARK: Maße (B-898 R10a-6, Apple TV R10b-3)

    // Alle Zahlen stehen in `StatePanelMetrics` (iPhone/iPad) und `StatePanelMetrics.AppleTV` (Apple TV); die Weiche
    // `resolved(tv:touch:)` wählt je Plattform.

    private static let tvGrid = GridMetrics(windowWidth: 0, isTV: true)

    private var columnSpacing: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.sourceSwitchColumnSpacing, touch: StatePanelMetrics.sectionSpacing)
    }

    /// Seitenrand: Apple TV folgt dem Raster (80), iPhone und iPad 24.
    private var columnInset: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.gridColumnInset, touch: StatePanelMetrics.pageInset)
    }

    /// Rand oben und unten: Apple TV nimmt den sicheren Rand des Rasters (60), iPhone und iPad 24.
    private var pageInset: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.gridVerticalInset, touch: StatePanelMetrics.pageInset)
    }

    private var columnWidth: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.unboundedColumnWidth, touch: StatePanelMetrics.readingWidth)
    }

    private var buttonRowSpacing: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.stackSpacing, touch: StatePanelMetrics.stackSpacing)
    }

    private var buttonColumnSpacing: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.actionSpacing, touch: StatePanelMetrics.actionSpacing)
    }

    /// Farbe des Fehlerzeichens im Ring: die Rolle Statusrot auf allen Plattformen.
    private var failureColor: Color {
        DesignTokens.statusRed(for: colorScheme)
    }
}
