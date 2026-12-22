import SwiftUI
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// Blockierendes Vollbild „Zurücksetzen läuft" (B-728, Plan 3.5) — EIN View für den
/// Start-Resume UND den aus den Einstellungen gestarteten Lauf, gehalten auf
/// `AppEntryView`-Ebene nach dem Overlay-Prinzip von `ImportProgressScreen` (kein
/// sheet/fullScreenCover, kein Wisch-Dismiss — der einzige Weg zurück führt über die hier
/// sichtbaren Aktionen).
struct AppResetProgressScreen: View {
    let controller: AppResetController

    @Environment(\.colorScheme) private var colorScheme
    /// Nur ein passiver Lese-Zugriff (B-728): `DownloadService.networkClassUpdates()` würde bei
    /// Bedarf den Download-Aufbau anstoßen — genau das, was dieses Vollbild vor der Freigabe
    /// verhindern soll. `currentNetworkClass()` liest nur einen schon bekannten Stand;
    /// `false`/unbekannt zeigt den sicheren, immer wahren Konditionalsatz statt einer Behauptung.
    @State private var isDefinitelyOffline = false
    #if os(tvOS)
    private enum FocusTarget: Hashable { case primary, abandon }
    @FocusState private var focusedButton: FocusTarget?
    #endif

    var body: some View {
        ZStack {
            DesignTokens.background(for: colorScheme).ignoresSafeArea()
            VStack(spacing: columnSpacing) {
                content
            }
            .padding(.horizontal, columnInset)
            .frame(maxWidth: columnWidth)
            #if os(tvOS)
            .focusSection()
            .defaultFocus($focusedButton, .primary)
            #endif
        }
        .accessibilityAddTraits(.isModal)
        .task(id: isSucceeded) {
            guard isSucceeded else { return }
            #if os(iOS)
            isDefinitelyOffline = await DownloadService.shared.currentNetworkClass() == .offline
            #endif
        }
        #if os(tvOS)
        // B-803 Gerätebefund: Beim Wechsel `.running` → `.succeeded` bleibt „Fertig" ohne Fokus —
        // `.defaultFocus` feuerte beim ersten Erscheinen (noch ohne Knopf) und greift danach nicht
        // erneut. Eine Quelle der Wahrheit: nur `.task(id:)` (cancellable), kein paralleles
        // `.onChange` — sonst zwei Loops. Vertrag wie ImportProgressScreen / B-743: nur setzen,
        // solange noch kein Fokus gebunden ist (kein Diebstahl von „Aufgeben").
        .task(id: controller.phase) {
            await assertFocusUntilBound(for: controller.phase)
        }
        #endif
    }

    #if os(tvOS)
    /// Gedeckelte Behauptungs-Schleife (max. ~15× 100 ms), sobald die Phase einen Knopf hat.
    /// Bricht ab, sobald irgendein Fokus gebunden ist — stiehlt nie aktiv von `.abandon`.
    private func assertFocusUntilBound(for phase: AppResetPhase) async {
        switch phase {
        case .succeeded, .remoteResetPending,
             .failed, .unreadableMarker, .identityUnavailable, .failedWithoutMarker:
            break
        // B-886: Die Karte „Datenbank startet nicht" führt ihren Fokus selbst.
        case .checkingMarker, .resuming, .running, .released, .emergencyWiping, .storeUnavailable:
            return
        }
        var attempt = 0
        while focusedButton == nil, attempt < 15, !Task.isCancelled {
            focusedButton = .primary
            attempt += 1
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
    #endif

    @ViewBuilder
    private var content: some View {
        switch controller.phase {
        case .checkingMarker, .resuming, .running:
            runningContent
        case .emergencyWiping:
            wipingContent
        case .storeUnavailable(let lage):
            AppResetStoreUnavailableCard(controller: controller, lage: lage)
        case .failed(let state):
            failureContent(offer: AppResetFailureOffer(state: state))
        case .unreadableMarker:
            failureContent(offer: .unreadableMarker)
        case .identityUnavailable:
            failureContent(offer: .identityUnavailable)
        case .failedWithoutMarker(let error):
            failureContent(offer: .failedWithoutMarker(error))
        case .succeeded:
            successContent
        case .remoteResetPending:
            remoteNoticeContent
        case .released:
            EmptyView()
        }
    }

    /// **Die Erklärkarte nach einem Zurücksetzen auf einem anderen Gerät** (B-743, Entscheid 2).
    ///
    /// Bewusst ein Fall dieses Vollbilds statt eines eigenen Screens — abweichend vom Plan §9,
    /// begründet: Diese Ansicht löst Fokus, Overscan, Inertheit des Baums darunter und die
    /// Plattformunterschiede bereits für fünf Phasen. Ein zweiter Screen hätte dieses Gerüst
    /// verdoppelt, ohne etwas hinzuzufügen.
    ///
    /// **Kein Gerätename** (Entscheid 2) und nur ein Ausgang: Die Karte ist eine Erklärung,
    /// keine Wahl. Deshalb auch kein Abbrechen — der Bestand dieses Geräts gehört zu Quellen,
    /// die es nicht mehr gibt.
    private var remoteNoticeContent: some View {
        VStack(spacing: stackSpacing) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.statePanelSymbol)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .accessibilityHidden(true)
            Text("App zurückgesetzt")
                .font(.statePanelTitle)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            Text(AppResetRemoteText.notice)
                .font(.statePanelBody)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .multilineTextAlignment(.center)

            // **Die Fokus-Bindung ist auf tvOS nicht optional** (B-743, Gerätebefund 2026-08-26):
            // Die Ansicht setzt oben `.defaultFocus($focusedButton, .primary)`. Fehlt hier die
            // Gegenstelle, zeigt der Standardfokus auf ein Ziel, das es in dieser Phase nicht
            // gibt — der Knopf bleibt unfokussiert, und weil die Karte **nur diesen einen
            // Ausgang** hat, ist das Gerät danach nicht mehr bedienbar. Genau das ist am
            // Apple TV passiert: Auswahltaste ohne Wirkung, Richtungstaste ohne Hervorhebung.
            // Die drei anderen Knöpfe dieser Datei tragen die Bindung seit jeher.
            DialogButtonStack(spacing: actionSpacing) {
                Button {
                    Task { await controller.confirmRemoteReset() }
                } label: {
                    DialogButtonLabel(title: "Fortfahren")
                }
                .dialogButtonStyle()
                #if os(tvOS)
                .focused($focusedButton, equals: .primary)
                #endif
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var runningContent: some View {
        VStack(spacing: progressSpacing) {
            ProgressView()
                .controlSize(.large)
                .tint(DesignTokens.primaryText(for: colorScheme))
            Text("App wird zurückgesetzt")
                .font(.statePanelTitle)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            Text(currentStepLabel)
                .font(.statePanelBody)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
    }

    private var currentStepLabel: LocalizedStringKey {
        // B-743: MIT Scope — der Aufräum-Weg hat eine andere Schrittfolge. Ohne ihn
        // beschriftete die Anzeige die Schritte eines Ablaufs, der gar nicht läuft.
        let scope = controller.activeScope
        let naechster = AppResetPlan.next(after: controller.lastCompletedStep, scope: scope)
        return AppResetStepText.label(
            for: naechster ?? AppResetPlan.steps(for: scope).last ?? .sweep
        )
    }

    private func failureContent(offer: AppResetFailureOffer) -> some View {
        VStack(spacing: stackSpacing) {
            // B-743: Bei einem ferngesteuerten Lauf steht ein erklärender Vorsatz VOR der
            // Fehlermeldung. Ohne ihn läse der Nutzer eine Fehlermeldung über einen Vorgang,
            // den er auf DIESEM Gerät nie ausgelöst hat.
            if offer.isRemoteRun {
                Text(AppResetRemoteText.failurePreamble)
                    .font(.statePanelBody)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .multilineTextAlignment(.center)
            }
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.statePanelSymbol)
                .foregroundStyle(warningSymbolColor)
                .accessibilityHidden(true)
            Text(failureTitle(offer: offer))
                .font(.statePanelTitle)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .multilineTextAlignment(.center)
            if let step = offer.failedStep {
                Text(AppResetStepText.label(for: step))
                    .font(.statePanelBody)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .multilineTextAlignment(.center)
            }
            if offer.failureCount > 1 {
                Text(failureCountText(offer: offer))
                    .font(.statePanelNoteStrong)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            if let detail = offer.errorToken {
                Text(UserFacingErrorText.token(domain: detail.domain, code: detail.code))
                    .font(.statePanelCode)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            if offer.isIdentityUnavailable {
                Text(AppResetScopeText.identityUnavailableNotice)
                    .font(.statePanelNote)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .multilineTextAlignment(.center)
            } else if offer.allowsAbandon {
                Text(AppResetScopeText.abandonNotice)
                    .font(.statePanelNote)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .multilineTextAlignment(.center)
            }
            failureActions(offer: offer)
        }
        // Wie Success/Remote: `.combine` würde den Fokus der Aktionsknöpfe verschlucken.
        .accessibilityElement(children: .contain)
    }

    private func failureActions(offer: AppResetFailureOffer) -> some View {
        // E8, N2/N7: alle Knöpfe neutral und gleich groß, untereinander (Fokusweg senkrecht, N10).
        DialogButtonStack(stacked: true, spacing: actionSpacing) {
            if offer.allowsRetry {
                Button {
                    Task { await controller.retry() }
                } label: {
                    DialogButtonLabel(title: "Wiederholen")
                }
                .dialogButtonStyle()
                #if os(tvOS)
                .focused($focusedButton, equals: .primary)
                #endif
            }
            if offer.allowsAbandon {
                abandonButton(offer: offer)
            }
        }
    }

    private func failureTitle(offer: AppResetFailureOffer) -> LocalizedStringKey {
        if offer.isIdentityUnavailable { return "Die Installations-Kennung ist gerade nicht lesbar" }
        if offer.isUnreadableMarker { return "Der Fortschritt-Zettel ist nicht lesbar" }
        if offer.isMarkerClearFailure { return "Der Abschluss konnte nicht vermerkt werden" }
        if offer.isMarkerWriteFailure { return "Der Fortschritt-Zettel konnte nicht angelegt werden" }
        return "Ein Schritt ist fehlgeschlagen"
    }

    private func failureCountText(offer: AppResetFailureOffer) -> LocalizedStringKey {
        if offer.isMarkerClearFailure || offer.failedStep == nil {
            "\(offer.failureCount). Fehlversuch"
        } else {
            "\(offer.failureCount). Fehlversuch an diesem Schritt"
        }
    }

    private var successContent: some View {
        VStack(spacing: stackSpacing) {
            Image(systemName: "checkmark.circle.fill")
                .font(.statePanelSymbol)
                // E8 (N6): Text primär; das Häkchen trägt den Zustand.
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .accessibilityHidden(true)
            Text("Zurückgesetzt")
                .font(.statePanelTitle)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            Text(offlineText)
                .font(.statePanelNote)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .multilineTextAlignment(.center)
            DialogButtonStack(spacing: actionSpacing) {
                Button {
                    controller.finishAfterSuccess()
                } label: {
                    DialogButtonLabel(title: "Fertig")
                }
                .dialogButtonStyle()
                #if os(tvOS)
                .focused($focusedButton, equals: .primary)
                #endif
            }
        }
        .accessibilityElement(children: .contain)
        // B-747 PR 2, Invariante N4: Nach dem Zuruecksetzen darf die tvOS-Buehne keine Titel
        // mehr zeigen, die es nicht mehr gibt. Eine geschriebene LEERE Datei statt einer
        // geloeschten — ein Altbestand, den niemand mehr aufraeumt, ist der schlechtere Zustand.
        // Hier und nicht in der Reset-Maschine: Der geteilte Bereich ist eine Eigenheit der
        // tvOS-App, kein Bestandteil des plattformneutralen Loeschlaufs.
        .task { await clearTopShelfStage() }
    }

    /// Auf iOS und iPadOS passiert hier nichts — dort gibt es keine Buehne.
    private func clearTopShelfStage() async {
        #if os(tvOS)
        await TopShelfStagePublisher.publishEmpty()
        #endif
    }

    private var offlineText: LocalizedStringKey {
        isDefinitelyOffline ? AppResetScopeText.offlineNoticeIOS : AppResetScopeText.offlineConditionalTVOS
    }

    private var isSucceeded: Bool {
        controller.phase == .succeeded
    }
}

/// B-898 R10a-6: Maße ausgelagert, damit der Typ unter der Längengrenze bleibt.
extension AppResetProgressScreen {
    /// „Aufgeben“: gleiche Form wie „Wiederholen“, das Zeichen steht immer in Statusrot (E8; vorher nach der zweiten
    /// Fehlmeldung betont auf Amber ohne Zeichen). Reihenfolge und Vorfokus unverändert (N10).
    func abandonButton(offer: AppResetFailureOffer) -> some View {
        let button = Button(role: .destructive) {
            Task { await controller.abandon() }
        } label: {
            DialogButtonLabel(title: "Aufgeben", symbol: "xmark.circle", role: .destructive)
        }
        .dialogButtonStyle()
        .accessibilityHint(Text(AppResetScopeText.abandonNotice))
        #if os(tvOS)
        return button.focused($focusedButton, equals: offer.allowsRetry ? .abandon : .primary)
        #else
        return button
        #endif
    }

    // MARK: Maße (B-898 R10a-6, Apple TV R10b-3)

    // Alle Zahlen stehen in `StatePanelMetrics` (iPhone/iPad) und `StatePanelMetrics.AppleTV` (Apple TV); die Weiche
    // `resolved(tv:touch:)` wählt je Plattform.

    /// Abstand der Blöcke in der Spalte.
    private var columnSpacing: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.progressColumnSpacing, touch: StatePanelMetrics.stackSpacing)
    }

    /// Seitenrand der Spalte.
    private var columnInset: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.narrowColumnInset, touch: StatePanelMetrics.pageInset)
    }

    /// Breite der Spalte: Lesebreite auf iPhone und iPad, Fließtextbreite auf Apple TV.
    private var columnWidth: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.columnWidth, touch: StatePanelMetrics.readingWidth)
    }

    /// Abstand von Symbol, Titel, Text und Knöpfen innerhalb einer Karte.
    private var stackSpacing: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.stackSpacing, touch: StatePanelMetrics.stackSpacing)
    }

    /// Abstand in den Fortschrittsansichten (Lauf, Notlöschen).
    private var progressSpacing: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.progressSpacing, touch: StatePanelMetrics.stackSpacing)
    }

    /// Abstand zweier Knöpfe untereinander.
    private var actionSpacing: CGFloat {
        StatePanelMetrics.resolved(tv: StatePanelMetrics.AppleTV.actionSpacing, touch: StatePanelMetrics.actionSpacing)
    }

    /// Farbe des Warnzeichens: die Rolle Statusrot auf allen Plattformen.
    private var warningSymbolColor: Color {
        DesignTokens.statusRed(for: colorScheme)
    }
}

/// B-886: ausgelagert, damit der Typ unter der Längengrenze bleibt.
extension AppResetProgressScreen {
    /// B-886: Das Notlöschen hat keine Schrittanzeige — es ist ein einziger, kurzer Vorgang.
    var wipingContent: some View {
        VStack(spacing: progressSpacing) {
            ProgressView()
                .controlSize(.large)
                .tint(DesignTokens.primaryText(for: colorScheme))
            Text(AppResetEmergencyText.wiping)
                .font(.statePanelTitle)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
    }
}
