import SwiftUI
import IPTVModels
import IPTVSync
import IPTVDesignSystem

/// Vollbild-Overlay während eines blockierenden Imports. Bewusst KEIN `.sheet`/`.fullScreenCover`
/// mit System-Dismiss-Geste — diese View selbst ist die Overlay-Ebene (der Aufrufer zeigt sie in
/// einem `ZStack` über dem Settings-Stack, gesteuert von `controller.isPresented`). Der einzige
/// Weg zurück führt über die hier sichtbaren Aktionen (Abbrechen / Fertig / Erneut versuchen /
/// Schließen), nie über eine Wisch-Geste — es gibt keine, die man sperren müsste.
///
/// Leinwand-Redesign (B-898 R10a-7 iOS/iPadOS, R10b-2 Apple TV): Vollflächige Bühne auf dem
/// Leinwand-Boden mit flachem Ring, Fortschrittsleiste und Phasen-Chips. Die Zustandslogik des
/// Controllers bleibt unangetastet — diese View übersetzt nur.
struct ImportProgressScreen: View {
    let controller: ImportFlowController
    /// B-526-Fix (am Gerät bestätigt): erster Ansatz (`.focusScope`/
    /// `.prefersDefaultFocus`) griff NICHT — `apply(_:)` in `CredentialPairingReceiveView` löscht
    /// zeitgleich zum Alpha≈0-Erscheinen dieses Overlays den Fokus-Anker. Fix: Verantwortung hierher.
    #if os(tvOS)
    // Nicht `private` (nur modul-intern sichtbar): die ausgelagerte Aktionsleiste in
    // `ImportProgressScreen+Actions.swift` (SwiftLint `type_body_length`) greift auf Fokus-Binding
    // und Farbschema zu; Swifts `private` ist datei-scoped und wäre für eine Extension in einer
    // ANDEREN Datei nicht erreichbar — dasselbe SE-0169-Muster wie bei `TVAddSourceFormScreen`.
    enum FocusTarget: Hashable { case primary, secondary }
    @FocusState var focusedButton: FocusTarget?
    @Environment(\.colorScheme) var scheme
    private let metrics = GridMetrics(windowWidth: 0, isTV: true)
    #endif

    var body: some View {
        #if os(tvOS)
        tvOSBody
        #else
        PhoneImportProgressScreen(controller: controller)
        #endif
    }

    #if os(tvOS)
    private var tvOSBody: some View {
        ZStack {
            DesignTokens.background(for: scheme)
                .ignoresSafeArea()

            // B-970: Filmstreifen hinter der Bühne; den Lese-Schleier trägt der Inhalt.
            FilmStripBackdrop(activity: controller.backdropActivity)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                stage
                    // B-970: Der Lese-Schleier hängt am Inhalt.
                    .readingScrim()
                Spacer(minLength: 0)

                actionButtons
                    .padding(.bottom, Spacing.s32)
            }
            .padding(.horizontal, metrics.margin)
            .padding(.vertical, metrics.verticalMargin)
            #if os(tvOS)
            // `.defaultFocus` ersetzt `.focusScope`/`.prefersDefaultFocus`, liefert `$focusedButton`.
            .focusSection()
            .defaultFocus($focusedButton, .primary)
            #endif
        }
        .accessibilityAddTraits(.isModal)
        .task { await assertFocusUntilBound() }
        // Heilt den Button-Tausch beim Phasenwechsel (`.running`→`.running` löst `onChange` nicht aus).
        .onChange(of: controller.phase) {
            Task { await assertFocusUntilBound() }
        }
    }

    /// Bühne: Ring, Titel, Live-Zeile, Leiste, Chips, Fußnote — je nach Phase.
    private var stage: some View {
        VStack(spacing: 0) {
            ImportProgressRing(
                size: 200, // raster-ausnahme: Ringdurchmesser der Import-Bühne auf Apple TV (B-970)
                isRunning: isRunning,
                endStateSymbol: endStateSymbol,
                endStateColor: endStateColor
            )

            ImportWordmark(font: TextRole.rowTitle.font.weight(.heavy))
                .padding(.top, Spacing.s16)

            if !isQueueSummary, let queuePosition = controller.queuePosition {
                Text("Quelle \(queuePosition.index.formatted()) von \(queuePosition.total.formatted())")
                    .font(TextRole.meta.font.weight(.semibold))
                    .foregroundStyle(DesignTokens.secondaryText(for: scheme))
                    .padding(.top, Spacing.s32)
            }

            Text(titleText)
                .font(TextRole.pageTitle.font.weight(.heavy))
                .foregroundStyle(DesignTokens.primaryText(for: scheme))
                .multilineTextAlignment(.center)
                .padding(.top, isQueueSummary || controller.queuePosition == nil ? Spacing.s32 : Spacing.s16)

            if !isQueueSummary, let name = controller.sourceDisplayName {
                Text(name)
                    .font(TextRole.body.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: scheme))
                    .padding(.top, Spacing.s12)
            }

            if !isQueueSummary {
                ImportCountLine(count: controller.loadedTitleCount, font: TextRole.meta.font)
                    .padding(.top, Spacing.s8)
            }

            if isRunning {
                ImportShimmerBar(width: 760, height: Spacing.progressBarTV)
                    .padding(.top, Spacing.s24)
            }

            // B-970: festes Raster (Xtream 2×2, M3U 1×2), bleibt im Endzustand stehen.
            let rows = controller.stageGridRows
            if !isQueueSummary, !rows.isEmpty {
                ImportStageGridView(rows: rows, sourceKind: controller.sourceKind, fontSize: TextRole.meta.spec.tvPoints)
                    .frame(maxWidth: 760) // raster-ausnahme: Breite der Leiste darüber (B-970)
                    .padding(.top, Spacing.s24)
            }

            if isRunning {
                Text(Self.runningHintText)
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: scheme))
                    .multilineTextAlignment(.center)
                    .padding(.top, Spacing.s32)
            } else {
                footerView
                    .padding(.top, Spacing.s24)
                    .frame(maxWidth: metrics.readableTextWidth)
            }
        }
    }

    /// Ehrlichkeits-Fix (2026-07-24): Der Handoff textet „danach aktualisiert deine Quelle im
    /// Hintergrund" — einen geplanten Hintergrund-Refresh gibt es nicht (jeder Import wird durch
    /// eine Nutzeraktion ausgelöst; seit B-894 läuft ein so gestarteter Import auf iPhone/iPad nur
    /// im Hintergrund WEITER, ADR 0011). Der Text nennt deshalb den tatsächlichen Weg.
    private static let runningHintText = LocalizedStringKey(
        "Das kann bei großen Quellen dauern. Später jederzeit in den Einstellungen aktualisieren."
    )

    /// Gedeckelte Behauptungs-Schleife (max. ~15× 100 ms): `.defaultFocus` scheitert am Gerät
    /// während der ~0,35-s-Einblend-Animation, SwiftUI setzt das Binding dann auf `nil` zurück —
    /// genau das liest die Schleife zurück und wiederholt. Bricht sofort ab, sobald ein Button
    /// fokussiert ist; stiehlt nie aktiv Fokus. Cancellation-sicher über `.task`.
    private func assertFocusUntilBound(maxAttempts: Int = 15) async {
        var attempt = 0
        while focusedButton == nil, attempt < maxAttempts, !Task.isCancelled {
            focusedButton = .primary
            attempt += 1
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
    #endif

    // MARK: - Phasen-Ableitungen

    private var titleText: LocalizedStringKey {
        switch controller.phase {
        case .running: "Deine Quelle wird eingerichtet"
        case .finished: "Import abgeschlossen"
        case .failed: "Import fehlgeschlagen"
        case .queueSummary(let summary): summary.succeededCount == 0 ? "Import fehlgeschlagen" : "Import abgeschlossen"
        }
    }

    private var isQueueSummary: Bool {
        if case .queueSummary = controller.phase { return true }
        return false
    }

    private var isRunning: Bool { controller.phase == .running }

    private var endStateSymbol: String? {
        switch controller.phase {
        case .running: nil
        case .finished: "checkmark"
        case .failed: "exclamationmark"
        case .queueSummary(let summary): Self.queueSummarySymbol(summary)
        }
    }

    #if os(tvOS)
    private var endStateColor: Color {
        switch controller.phase {
        case .running, .finished: DesignTokens.primaryText(for: scheme)
        case .failed: DesignTokens.statusRed(for: scheme)
        case .queueSummary(let summary): Self.queueSummaryColor(summary, scheme: scheme)
        }
    }
    #endif

    /// Eine Warteschlangen-Bilanz mit mindestens einem HARTEN Fehlschlag darf
    /// nie einen reinen Erfolgs-Haken zeigen — sonst wirkt „2 von 3 aktiviert, ‚X' fehlgeschlagen"
    /// im Ring wie ein vollständiger Erfolg, während die Fußzeile den Fehlschlag auflistet
    /// (dieselbe Klasse gemischter Signale wie der frühere #7-Farbfix). Drei Stufen:
    /// nichts aktiviert → Fehler, teilweise aktiviert mit hartem Fehlschlag → Warnung,
    /// sonst → Erfolg. Reine TEILfehler (`partialFailures`, W7) bleiben bewusst ein Erfolg: Die
    /// Quelle zählt weiterhin als aktiviert, die Fußzeile nennt den Vorbehalt ruhig.
    static func queueSummarySymbol(_ summary: ImportQueueSummary) -> String {
        if summary.succeededCount == 0 { return "exclamationmark" }
        return summary.failures.isEmpty ? "checkmark" : "exclamationmark.triangle.fill"
    }

    static func queueSummaryColor(_ summary: ImportQueueSummary, scheme: ColorScheme) -> Color {
        if summary.succeededCount == 0 || !summary.failures.isEmpty {
            return DesignTokens.statusRed(for: scheme)
        }
        return DesignTokens.primaryText(for: scheme)
    }

    // MARK: - Abschluss-/Fehlertext

    /// #7-Fix: vorher färbte ein einziges `isFailed`-Flag JEDE `.queueSummary`
    /// komplett rot — auch eine TEILWEISE erfolgreiche Bilanz („2 von 3 aktiviert", Titel „Import
    /// abgeschlossen") sah dadurch wie ein Komplettfehlschlag aus (gemischtes Signal). Diese
    /// `@ViewBuilder`-Ansicht entscheidet bei `.queueSummary` JE ZEILE: die Bilanzzeile ist
    /// neutral, solange mindestens eine Quelle erfolgreich war; einzelne Fehlschlagszeilen bleiben
    /// immer rot.
    @ViewBuilder
    private var footerView: some View {
        #if os(tvOS)
        switch controller.phase {
        case .running:
            EmptyView()
        case .finished(let summary):
            Text(Self.finishedFooterText(summary))
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.secondaryText(for: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let message):
            Text(message)
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.statusRed(for: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        case .queueSummary(let summary):
            // W6: Abschlussbilanz — Fehlschläge früherer Quellen waren vorher NIE sichtbar, weil
            // `advanceQueueIfNeeded` `phase` sofort mit dem `.running`-Zustand der nächsten Quelle
            // überschrieb. W7 (Produktentscheidung): Teilfehler bekommen eine RUHIGE eigene Zeile —
            // die Quelle zählt weiter als aktiviert.
            VStack(alignment: .leading, spacing: Spacing.s8) {
                Text(String(localized: "\(summary.succeededCount.formatted()) von \(String(CountedText.sources(summary.total))) aktiviert."))
                    .foregroundStyle(
                        summary.succeededCount == 0 ? DesignTokens.statusRed(for: scheme) : DesignTokens.secondaryText(for: scheme)
                    )
                ForEach(Array(summary.failures.enumerated()), id: \.offset) { _, failure in
                    Text(String(localized: "‚\(String(failure.displayName))‘ fehlgeschlagen: \(String(failure.reason))"))
                        .foregroundStyle(DesignTokens.statusRed(for: scheme))
                }
                ForEach(Array(summary.partialFailures.enumerated()), id: \.offset) { _, partialFailure in
                    partialFailureRow(partialFailure)
                }
            }
            .font(TextRole.meta.font)
            .fixedSize(horizontal: false, vertical: true)
        }
        #endif
    }

    #if os(tvOS)
    /// W7 (Produktentscheidung des Users): eine Zeile für eine Quelle, die durchlief, aber
    /// Teilbereiche nicht laden konnte — RUHIG statt rot, weil sie weiterhin als aktiviert zählt.
    /// Projektregel Accessibility: Zustand nie NUR über Farbe — deshalb trägt zusätzlich zur
    /// gedämpften Farbe ein Warndreieck-Symbol UND der Textzusatz „nicht geladen" die Information
    /// redundant; das kombinierte `accessibilityElement` liest beides als einen Satz vor.
    private func partialFailureRow(_ partialFailure: ImportQueuePartialFailure) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(DesignTokens.secondaryText(for: scheme))
                .accessibilityHidden(true)
            Text(String(localized: "‚\(String(partialFailure.displayName))‘: \(String(partialFailure.affectedAreas)) nicht geladen"))
                .foregroundStyle(DesignTokens.secondaryText(for: scheme))
        }
        .accessibilityElement(children: .combine)
    }
    #endif

    private static func finishedFooterText(_ summary: ImportSummary) -> String {
        var lines = [summary.countsSummary]
        if let partialFailureSummary = summary.partialFailureSummary {
            lines.append(partialFailureSummary)
        } else if summary.epgSkipped {
            // By-Design, kein Teilfehler — eigener, weicherer Hinweis statt der
            // Teilfehler-Formulierung. Dieser Zweig ist nachweislich M3U-only; bei Xtream setzt
            // jeder EPG-Fehlschlag zusätzlich `.epg` in `partialFailures` und landet oben.
            lines.append(Self.epgSkipText(summary.epgSkipReason))
        }
        return lines.joined(separator: "\n")
    }

    /// B-733: Ohne bekannte Adresse kann der Nutzer eine eigene XMLTV-Adresse hinterlegen —
    /// deshalb kein „dauerhaft". Unbrauchbarer Kopf und fehlende Geräte-Nutzlast bleiben
    /// eigene Sätze; `nil` bleibt beim neutralen Wortlaut.
    ///
    /// „Quelleneinstellungen" ist der
    /// TITEL des iOS-Knopfs (`ImportProgressScreen+Actions.swift`), den tvOS in diesem Fenster
    /// ABSICHTLICH nicht zeigt — nach dem Import sieht die Apple TV hier nur „Fertig". Der
    /// tvOS-Satz zu `.noAddressInPlaylist` nennt deshalb den ECHTEN Weg (Einstellungen → Quelle →
    /// „Programmführer", d. h. `TVSourceEPGScreen`), nicht den fehlenden Knopf. Der Satz zu
    /// `.customAddressMissingOnDevice` verspricht bewusst KEINE konkrete Aktion mehr: ohne
    /// lokales Secret blockiert `TVSourceEPGScreen` das Eingabefeld hinter der B-517-Hinweiskarte
    /// (`missingSecretCard`) — dort ist „Eingabe" nicht der erste Schritt. Beide Sätze bleiben
    /// deshalb reine Tatsachenaussagen statt Wegbeschreibungen mit Handlungsanweisung.

    static func shouldOfferSourceSettings(for summary: ImportSummary) -> Bool {
        summary.epgSkipped && (summary.epgSkipReason == .noAddressInPlaylist
            || summary.epgSkipReason == .customAddressMissingOnDevice)
    }

    static func epgSkipText(_ reason: ImportSummary.EPGSkipReason?) -> String {
        switch reason {
        case .noAddressInPlaylist:
            #if os(tvOS)
            return String(
                // swiftlint:disable:next line_length
                localized: "Für diese Quelle ist keine Programmführer-Adresse bekannt. Sie lässt sich unter Einstellungen bei der Quelle unter „Programmführer“ eintragen oder vom iPhone übertragen."
            )
            #else
            return String(
                localized: "Für diese Quelle ist keine Programmführer-Adresse bekannt. Sie lässt sich in den Quelleneinstellungen nachtragen."
            )
            #endif
        case .customAddressMissingOnDevice:
            // Bewusst ohne „Eingabe"/„Übertragung" als benannte Aktion — auf tvOS ist Eingabe im
            // B-517-Fall (kein lokales Secret) NICHT der erste Schritt, s. Doku oben.
            return String(
                // swiftlint:disable:next line_length
                localized: "Die eigene Programmführer-Adresse ist auf diesem Gerät noch nicht verfügbar. Bis sie ankommt, kann ein älterer Programmstand sichtbar bleiben."
            )
        case .unusableAddress, nil:
            return String(localized: "Der Programmführer dieser Playlist konnte nicht gelesen werden.")
        }
    }

    // MARK: - Aktionen

}
