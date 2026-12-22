import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

/// iPhone/iPad-Vollbild für Quelle hinzufügen und Quelle aktualisieren. Der Controller bleibt
/// unverändert: Diese View übersetzt ausschließlich dessen vorhandene Zustände in Leinwand-UI.
///
/// Leinwand (B-898 R10a-7, Nutzerentscheid N7a): Bühne auf dem Boden, flacher Ring mit Live-Zähler
/// und Phasen-Chips, ohne Schein, Verlauf, Schimmer und driftende Bänder. Der Ring läuft bewusst
/// UNBESTIMMT (keine erfundene Prozentzahl), siehe `ImportProgressArt`.
struct PhoneImportProgressScreen: View {
    let controller: ImportFlowController

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// B-733 PR 5, Blocker 1: identisches Muster wie `ImportProgressScreen` (tvOS) — der
    /// Zielzustand „Quelleneinstellungen öffnen" geht an den `router`, nicht an den Controller.
    @Environment(AppRouter.self) private var router

    var body: some View {
        ZStack {
            DesignTokens.background(for: colorScheme)
                .ignoresSafeArea()

            // B-970: Filmstreifen hinter der Bühne; den Lese-Schleier trägt der Inhalt.
            FilmStripBackdrop(activity: controller.backdropActivity)
                .ignoresSafeArea()

            // B-1004: Die kompakte Höhenstufe hängt an der gesamten nutzbaren Fensterhöhe, nie an
            // der Knopfzahl darunter — so springen Ring und Abstände bei Phasenwechseln nicht.
            GeometryReader { outer in
                let metrics = ImportProgressStageMetrics(containerHeight: outer.size.height)
                VStack(spacing: 0) {
                    // B-970 / B-1004: Die Bühne steht senkrecht in der Mitte der freien Fläche
                    // (Nutzerwunsch 2026-12-18); reicht der Platz nicht, scrollt sie von oben.
                    GeometryReader { scrollProxy in
                        ScrollView {
                            stage(metrics: metrics)
                                // B-970: Der Lese-Schleier hängt am Inhalt und scrollt mit.
                                .readingScrim()
                                .designMeasured("import.stage")
                                .padding(.horizontal, StatePanelMetrics.pageInset)
                                .padding(.vertical, metrics.verticalInset)
                                .frame(maxWidth: .infinity, minHeight: scrollProxy.size.height)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .designMeasured("import.viewport")
                    }
                    actions
                        .padding(.horizontal, StatePanelMetrics.pageInset)
                        .padding(.vertical, metrics.actionsVerticalInset)
                        .designMeasured("import.actions")
                }
            }
        }
        .accessibilityAddTraits(.isModal)
        .task(id: controller.phase) {
            guard case .finished(let summary) = controller.phase,
                  summary.partialFailures.isEmpty,
                  !summary.epgSkipped
            else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            controller.dismiss()
        }
    }
}

private extension PhoneImportProgressScreen {
    func stage(metrics: ImportProgressStageMetrics) -> some View {
        VStack(spacing: 0) {
            stageHeader(metrics: metrics)
            stageProgress(metrics: metrics)
            stageFooter(metrics: metrics)
        }
    }

    @ViewBuilder
    func stageHeader(metrics: ImportProgressStageMetrics) -> some View {
        let hasQueuePosition = !isQueueSummary && controller.queuePosition != nil
        ImportProgressRing(
            size: metrics.ringSize,
            isRunning: isRunning,
            endStateSymbol: endStateSymbol,
            endStateColor: endStateColor
        )
        .designMeasured("import.ring")

        ImportWordmark()
            .padding(.top, metrics.wordmarkTop)

        if !isQueueSummary, let queuePosition = controller.queuePosition {
            Text("Quelle \(queuePosition.index.formatted()) von \(queuePosition.total.formatted())")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .frame(maxWidth: StatePanelMetrics.readingWidth)
                .padding(.top, metrics.queuePositionTop)
        }

        Text(titleText)
            // Dynamischer Textstil statt fester Punktgröße (gleiche
            // Klasse wie bei den Chips): der Titel dieses blockierenden Modals muss mit der
            // Dynamic-Type-Einstellung wachsen. Alle übrigen Texte hier nutzen bereits Stile.
            .font(.title2.weight(.heavy))
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .multilineTextAlignment(.center)
            .frame(maxWidth: StatePanelMetrics.readingWidth)
            .padding(.top, metrics.titleTop(hasQueuePosition: hasQueuePosition))
            .accessibilityAddTraits(.isHeader)

        if !isQueueSummary, let name = controller.sourceDisplayName {
            Text(name)
                .font(.subheadline)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .frame(maxWidth: StatePanelMetrics.readingWidth)
                .padding(.top, metrics.nameTop)
        }
    }

    @ViewBuilder
    func stageProgress(metrics: ImportProgressStageMetrics) -> some View {
        if !isQueueSummary {
            ImportCountLine(count: controller.loadedTitleCount, font: .subheadline)
                .frame(maxWidth: StatePanelMetrics.readingWidth)
                .padding(.top, metrics.countTop)

            // B-970 / B-1004: Alle Stufen der Quellenart stehen von Anfang an im Raster und
            // bleiben im Endzustand mit ihrem Stand stehen. Bei Standardschrift darf das Raster
            // über die 420-pt-Lesespalte hinaus die freie Breite nutzen, damit zwei Kapseln
            // auf breiten Fenstern als 2×2 stehen statt um wenige Punkte auf 1×4 umzubrechen.
            let rows = controller.stageGridRows
            if !rows.isEmpty {
                ImportStageGridView(rows: rows, sourceKind: controller.sourceKind)
                    .frame(
                        maxWidth: ImportProgressStageMetrics.stageGridMaxWidth(
                            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
                        )
                    )
                    .designMeasured("import.grid")
                    .padding(.top, metrics.stageGridTop)
            }
        }
    }

    @ViewBuilder
    func stageFooter(metrics: ImportProgressStageMetrics) -> some View {
        if isRunning {
            Text(Self.runningHintText)
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .multilineTextAlignment(.center)
                .padding(.horizontal, Spacing.s8)
                .frame(maxWidth: StatePanelMetrics.readingWidth)
                .designMeasured("import.hint")
                .padding(.top, metrics.footerTop)
        } else {
            footer
                .frame(maxWidth: StatePanelMetrics.readingWidth)
                .designMeasured("import.hint")
                .padding(.top, metrics.footerTop)
        }
    }

    /// Ehrlichkeits-Fix (2026-07-24): Der Handoff textet „danach aktualisiert deine Quelle im
    /// Hintergrund" — einen geplanten Hintergrund-Refresh gibt es nicht (jeder Import wird durch
    /// eine Nutzeraktion ausgelöst; seit B-894 läuft ein so gestarteter Import nur im Hintergrund
    /// WEITER, ADR 0011). Der Text nennt deshalb den tatsächlichen Weg.
    static let runningHintText = LocalizedStringKey(
        "Das kann bei großen Quellen dauern. Später jederzeit in den Einstellungen aktualisieren."
    )

    @ViewBuilder
    var footer: some View {
        switch controller.phase {
        case .running:
            EmptyView()
        case .finished(let summary):
            Text(Self.finishedFooterText(summary))
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(DesignTokens.statusRed(for: colorScheme))
                .multilineTextAlignment(.center)
        case .queueSummary(let summary):
            VStack(alignment: .leading, spacing: Spacing.s8) {
                Text("\(summary.succeededCount.formatted()) von \(String(CountedText.sources(summary.total))) aktiviert.")
                    .foregroundStyle(
                        summary.succeededCount == 0 ? DesignTokens.statusRed(for: colorScheme) : DesignTokens.secondaryText(for: colorScheme)
                    )
                ForEach(Array(summary.failures.enumerated()), id: \.offset) { _, failure in
                    Label(
                        "‚\(String(failure.displayName))‘ fehlgeschlagen: \(String(failure.reason))",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(DesignTokens.statusRed(for: colorScheme))
                }
                // W7: Teilfehler bewusst RUHIG (die Quelle zählt weiter als aktiviert); Symbol und
                // Textzusatz tragen den Zustand redundant zur Farbe.
                ForEach(Array(summary.partialFailures.enumerated()), id: \.offset) { _, failure in
                    Label(
                        "‚\(String(failure.displayName))‘: \(String(failure.affectedAreas)) nicht geladen",
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    var actions: some View {
        VStack(spacing: Spacing.s12) {
            switch controller.phase {
            case .running:
                actionButton("Abbrechen") { controller.cancel() }
            case .finished(let summary):
                actionButton("Fertig") { controller.dismiss() }
                if ImportProgressScreen.shouldOfferSourceSettings(for: summary) {
                    actionButton("Quelleneinstellungen") {
                        if let sourceID = controller.source?.id {
                            router.openSourceSettings(sourceID: sourceID)
                        }
                        controller.dismiss()
                    }
                }
            case .failed:
                actionButton("Erneut versuchen") { controller.retry() }
                actionButton("Schließen") { controller.dismiss() }
            case .queueSummary:
                actionButton("Schließen") { controller.dismiss() }
            }
        }
        .frame(maxWidth: StatePanelMetrics.readingWidth)
    }

    /// Alle Knöpfe der Importfläche sind neutral, gleich groß und füllen die Lesespalte (E8, N2). Die Hierarchie
    /// entsteht nur über die Reihenfolge.
    func actionButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            DialogButtonLabel(title: title)
        }
        .dialogButtonStyle()
    }

    var titleText: LocalizedStringKey {
        switch controller.phase {
        case .running: "Deine Quelle wird eingerichtet"
        case .finished: "Import abgeschlossen"
        case .failed: "Import fehlgeschlagen"
        case .queueSummary(let summary):
            summary.succeededCount == 0 ? "Import fehlgeschlagen" : "Import abgeschlossen"
        }
    }

    var isRunning: Bool { controller.phase == .running }

    // Das Symbol der Warteschlangen-Bilanz kommt aus `ImportProgressScreen` — dieselbe Drei-Stufen-Regel
    // auf beiden Plattformen: harte Fehlschläge dürfen nie als reiner Erfolg
    // erscheinen. Die Farbe bestimmt `endStateColor` unten (R10a-7: Statusrot statt Systemorange).
    var endStateSymbol: String? {
        switch controller.phase {
        case .running: nil
        case .finished: "checkmark"
        case .failed: "exclamationmark"
        case .queueSummary(let summary): ImportProgressScreen.queueSummarySymbol(summary)
        }
    }

    var endStateColor: Color {
        switch controller.phase {
        case .running, .finished: DesignTokens.primaryText(for: colorScheme)
        case .failed: DesignTokens.statusRed(for: colorScheme)
        // Wie `ImportProgressScreen.queueSummaryColor`, nur die Warnstufe in Statusrot statt Systemorange.
        case .queueSummary(let summary):
            if summary.succeededCount == 0 || !summary.failures.isEmpty {
                DesignTokens.statusRed(for: colorScheme)
            } else {
                DesignTokens.primaryText(for: colorScheme)
            }
        }
    }

    var isQueueSummary: Bool {
        if case .queueSummary = controller.phase { return true }
        return false
    }

    static func finishedFooterText(_ summary: ImportSummary) -> String {
        var lines = [summary.countsSummary]
        if let partialFailureSummary = summary.partialFailureSummary {
            lines.append(partialFailureSummary)
        } else if summary.epgSkipped {
            // B-600: Wortlaut und Fallunterscheidung identisch zum tvOS-Screen — die Texte leben
            // dort in `ImportProgressScreen.epgSkipText(_:)`, damit sie nicht auseinanderlaufen.
            lines.append(ImportProgressScreen.epgSkipText(summary.epgSkipReason))
        }
        return lines.joined(separator: "\n")
    }
}
