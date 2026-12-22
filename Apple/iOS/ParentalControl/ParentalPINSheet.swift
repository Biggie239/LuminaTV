import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// **PIN-Blatt für iPhone und iPad** (B-876 PR 4, Plan Abschnitt 5): ein Systemfeld
/// (`SecureField`, Ziffernblock) statt einer eigenen Tastatur, damit Hardware-Tastatur, VoiceOver
/// und Dynamic Type vom System kommen. Vier Punkte zeigen den Stand; Fehler stehen als Text da und
/// werden zusätzlich angesagt, nie nur als Farbe.
///
/// **Die PIN bleibt nicht liegen.** Sobald vier Ziffern da sind, wird das Feld geleert und die PIN
/// als `ParentalPIN` (nicht ausgebbar) sofort an das Modell gereicht. Der Zustand dieses Blatts
/// enthält nur Schritt, Meldung und Arbeitsflag — keine PIN, auch keine halbe: Die alte PIN wird
/// einmal geprüft (danach hält das Modell nur eine kurzlebige Freigabe), die erste neue Eingabe
/// wird dort zu einem gesalzenen Prüfwert. Hintergrund und Schließen widerrufen beides. Nichts davon
/// wird protokolliert.
///
/// **Face ID / Touch ID** (Nachtrag 2026-11-18): Nur beim Entsperren startet die Biometrie einmal von
/// selbst; danach bleibt sie per Knopf erreichbar. Rückfall ist die Jugendschutz-PIN, nie der
/// Gerätecode. Das PIN-Feld bekommt den Fokus erst, wenn die Biometrie erledigt ist.
///
/// Das Blatt ändert selbst nichts am Speicher: Alles läuft über `ParentalControlModel`
/// (Wartezeiten, Hashing abseits des Hauptakteurs, Fail-closed).
struct ParentalPINSheet: View {
    /// `true` = Ablauf abgeschlossen (entsperrt, gespeichert, entfernt), `false` = abgebrochen.
    let onFinish: (Bool) -> Void

    @Environment(ParentalControlModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var mode: ParentalPINMode
    @State private var step: ParentalPINStep
    @State private var entry = ""
    @State private var message: ParentalPINMessage?
    @State private var isWorking = false
    /// Zählt die Geräteprüfungen; `.task(id:)` startet je Wert genau eine.
    @State private var authenticationAttempt = 0
    /// Biometrie beim Entsperren: eingerichtete Art, Stand, ob schon einmal von selbst gestartet, und ein
    /// Zähler, der je Wert genau eine Abfrage startet.
    @State private var biometry: DeviceBiometryKind = .none
    @State private var biometricPhase: ParentalBiometricPhase
    @State private var didAutoStartBiometrics = false
    @State private var biometricAttempt = 0
    @FocusState private var isFieldFocused: Bool

    init(mode: ParentalPINMode, onFinish: @escaping (Bool) -> Void) {
        _mode = State(initialValue: mode)
        _step = State(initialValue: mode.steps[0])
        _biometricPhase = State(initialValue: mode.offersBiometricUnlock(at: mode.steps[0]) ? .pending : .settled)
        self.onFinish = onFinish
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: StatePanelMetrics.sectionSpacing) {
                    VStack(spacing: StatePanelMetrics.titleToHint) {
                        Text(ParentalPINCopy.title(mode: mode, step: step))
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                            .accessibilityAddTraits(.isHeader)
                        Text(ParentalPINCopy.hint(mode: mode, step: step))
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    }
                    .multilineTextAlignment(.center)

                    if step == .authenticate {
                        authenticationArea
                    } else {
                        entryArea
                    }
                }
                .frame(maxWidth: StatePanelMetrics.readingWidth)
                .frame(maxWidth: .infinity)
                .padding(StatePanelMetrics.sheetInset)
            }
            .scrollBounceBehavior(.basedOnSize)
            // In den größten Textgrößen läge „PIN vergessen?" unter dem Ziffernblock und wäre nur durch
            // Scrollen erreichbar. Der untere Rand-Einschub folgt der Tastatur und bleibt darüber sichtbar.
            .safeAreaInset(edge: .bottom) {
                if showsForgottenPINAtBottom {
                    VStack(spacing: StatePanelMetrics.tightSpacing) {
                        biometricButton
                        Button { startForgottenPINFlow() } label: {
                            DialogButtonLabel(title: "PIN vergessen?")
                        }
                        .dialogButtonStyle()
                        .disabled(isBusy)
                    }
                    .padding(.vertical, StatePanelMetrics.barInset)
                    .background(DesignTokens.background(for: colorScheme))
                }
            }
            .background(DesignTokens.background(for: colorScheme))
            .navigationTitle("")
            .inlineNavigationTitle()
            .navigationBarNeverMinimizes()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { cancel() }
                }
                .duoVisibilityPriority(.high)
            }
        }
        .interactiveDismissDisabled(isBusy)
        .task(id: authenticationAttempt) {
            guard step == .authenticate else { return }
            await authenticate()
        }
        .task { await prepareBiometrics() }
        .task(id: biometricAttempt) {
            guard biometricAttempt > 0 else { return }
            await unlockWithBiometrics()
        }
        .onDisappear {
            // Die Freigabe der Geräteprüfung gilt nur, solange dieses Blatt offen ist.
            clearSecrets()
            model.cancelPendingAuthorizations()
        }
        .onChange(of: scenePhase) { _, phase in
            // Eine halb getippte PIN überlebt keinen Wechsel aus dem Vordergrund.
            if phase != .active { entry = "" }
            // Erscheint das Blatt, während die Szene noch nicht aktiv ist, startet die Biometrie hier.
            if phase == .active { startBiometricsIfDue() }
        }
    }

    // MARK: - PIN-Eingabe

    private var entryArea: some View {
        // Sekündlich: Die Wartezeit läuft ab, und das Feld wird dann wieder frei.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            // Die Wartezeit gilt nur für das Prüfen der bestehenden PIN, nie für das Festlegen einer
            // neuen (nach „PIN vergessen?" hat der Gerätebesitzer sich bereits ausgewiesen).
            let waitingUntil = step == .current ? model.waitUntil.flatMap { $0 > context.date ? $0 : nil } : nil
            VStack(spacing: StatePanelMetrics.entrySpacing) {
                if let waitingUntil {
                    ParentalPINWaitNotice(until: waitingUntil)
                }
                if let message {
                    Text(message.text)
                        .font(.callout)
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("parentalPIN.message")
                }
                ParentalPINDots(filled: entry.count)

                SecureField("PIN", text: $entry)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.center)
                    .font(.title2.monospacedDigit())
                    .focused($isFieldFocused)
                    // Während das Modell arbeitet, nimmt das Feld nichts an (siehe `handleEntry`).
                    .disabled(waitingUntil != nil || isWorking || biometricPhase == .prompting)
                    .padding(.vertical, StatePanelMetrics.fieldVerticalInset)
                    .padding(.horizontal, StatePanelMetrics.fieldHorizontalInset)
                    .frame(minHeight: StatePanelMetrics.minimumTargetHeight)
                    .background(
                        DesignTokens.elevatedBackground(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: StatePanelMetrics.fieldRadius, style: .continuous)
                    )
                    .accessibilityLabel(Text("PIN"))
                    .accessibilityValue(Text("\(String(entry.count)) von \(String(ParentalPIN.length)) Ziffern"))
                    .onChange(of: entry) { _, newValue in handleEntry(newValue) }
                    .onChange(of: waitingUntil == nil) { _, isFree in
                        if isFree { focusField() }
                    }
                    // Erst nach dem Update, in dem das Feld wieder frei ist — ein Fokus auf das noch
                    // gesperrte Feld verpufft (im Simulator nach Abbruch von Face ID belegt).
                    .onChange(of: biometricPhase == .settled) { _, settled in
                        if settled { focusField() }
                    }
                    .task { focusField() }

                if !showsForgottenPINAtBottom {
                    biometricButton
                }

                if mode.offersForgottenPIN(at: step), !showsForgottenPINAtBottom {
                    Button { startForgottenPINFlow() } label: {
                        DialogButtonLabel(title: "PIN vergessen?")
                    }
                    .dialogButtonStyle()
                    .disabled(isBusy)
                }
            }
        }
    }

    /// Bei Bedienungshilfe-Textgrößen sitzt „PIN vergessen?" am unteren Rand statt unter dem Feld (dort
    /// verschwindet sie sonst hinter dem Ziffernblock). Sonst bleibt sie an ihrer gewohnten Stelle.
    private var showsForgottenPINAtBottom: Bool {
        dynamicTypeSize.isAccessibilitySize && step != .authenticate && mode.offersForgottenPIN(at: step)
    }

    // MARK: - Geräteprüfung („PIN vergessen?")

    private var authenticationArea: some View {
        ParentalPINAuthenticationArea(isWorking: isWorking, message: message) { authenticationAttempt += 1 }
    }

    private func startForgottenPINFlow() {
        clearSecrets()
        model.cancelPendingAuthorizations()
        mode = .forgot
        step = .authenticate
        // Ab hier gibt es keine Biometrie-Entsperrung mehr; das Feld der neuen PIN braucht den Fokus.
        biometricPhase = .settled
        authenticationAttempt += 1
    }

    private func authenticate() async {
        isWorking = true
        message = nil
        let reason = String(localized: "Bestätige, dass du dieses Gerät besitzt, um eine neue PIN festzulegen.")
        let result = await model.authenticateDeviceOwner(reason: reason)
        isWorking = false
        switch result {
        case .succeeded: advance(to: .new)
        case .cancelled: break
        case .failed: show(.deviceOwnerFailed)
        case .unavailable: show(.deviceOwnerUnavailable)
        }
    }

    // MARK: - Ablauf

    private func handleEntry(_ raw: String) {
        switch ParentalPINEntryDecision(raw: raw, isWorking: isWorking) {
        case .keep:
            return
        case .replace(let text):
            entry = text
        case .submit(let pin):
            // Sofort leeren und die Arbeit schon vor dem Task markieren: Die Ziffern liegen nach der
            // Eingabe nirgends mehr, und weitere Eingaben bis zum Ende der Arbeit werden verworfen.
            entry = ""
            isWorking = true
            Task { await submit(pin) }
        }
    }

    private func submit(_ pin: ParentalPIN) async {
        isWorking = true
        message = nil
        defer { entry = "" }
        let result = await ParentalPINSubmitter.submit(pin, mode: mode, step: step, model: model)
        switch result {
        case .finish: finish()
        case .advance(let next): advance(to: next)
        case .stay(let failure): if let failure { show(failure) }
        case .transition(let transition): apply(transition)
        }
        isWorking = false
        // Während der Arbeit ist das Feld gesperrt und verliert den Fokus; ohne diese Zeile fiele die Tastatur
        // nach dem ersten Schritt („PIN festlegen" → „PIN bestätigen") weg.
        focusField()
    }

    private func apply(_ transition: ParentalPINTransition) {
        switch transition {
        case .finish:
            finish()
        case .step(let next, let failure):
            step = next
            focusField()
            if let failure { show(failure) }
        }
    }

    private func advance(to next: ParentalPINStep) {
        step = next
        focusField()
        AccessibilityNotification.Announcement(
            String(localized: ParentalPINCopy.title(mode: mode, step: next))
        ).post()
    }

    private func show(_ newMessage: ParentalPINMessage) {
        message = newMessage
        AccessibilityNotification.Announcement(newMessage.text).post()
    }

    private func finish() {
        clearSecrets()
        onFinish(true)
        dismiss()
    }

    private func cancel() {
        clearSecrets()
        model.cancelPendingAuthorizations()
        onFinish(false)
        dismiss()
    }

    private func clearSecrets() {
        entry = ""
    }
}

// MARK: - Face ID / Touch ID beim Entsperren

// Eigene Erweiterung in derselben Datei: Sie greift auf den privaten Zustand des Blatts zu.
extension ParentalPINSheet {
    /// „Mit Face ID entsperren": nur beim Entsperren und mit eingerichteter Biometrie.
    @ViewBuilder private var biometricButton: some View {
        if mode.offersBiometricUnlock(at: step), let title = biometry.unlockButtonTitle {
            Button { biometricAttempt += 1 } label: {
                Label(title, systemImage: biometry.systemImage)
                    .frame(maxWidth: .infinity)
            }
            .dialogButtonStyle()
            .disabled(isBusy)
        }
    }

    /// Eine Prüfung läuft — PIN, Geräteprüfung oder Biometrie. Dann startet kein zweiter Weg, und das
    /// Blatt lässt sich nicht wegwischen (keine parallelen Prüfungen).
    var isBusy: Bool { isWorking || biometricPhase == .prompting }

    private func prepareBiometrics() async {
        guard biometricPhase == .pending else { return }
        biometry = await model.availableBiometry()
        if biometry == .none {
            settleBiometrics()
        } else {
            startBiometricsIfDue()
        }
    }

    /// Startet die Biometrie einmal je Blatt von selbst — nur im Vordergrund (`ParentalAutoPrompt`).
    private func startBiometricsIfDue() {
        guard ParentalAutoPrompt.shouldAutoStartBiometrics(
            isUnlockStep: mode.offersBiometricUnlock(at: step),
            kind: biometry,
            alreadyStarted: didAutoStartBiometrics,
            sceneIsActive: scenePhase == .active
        ) else { return }
        didAutoStartBiometrics = true
        biometricAttempt += 1
    }

    private func unlockWithBiometrics() async {
        guard mode.offersBiometricUnlock(at: step), biometry != .none else { return }
        biometricPhase = .prompting
        message = nil
        let result = await model.unlockWithBiometrics(
            reason: String(localized: "Entsperre den Jugendschutz."),
            fallbackTitle: String(localized: "Jugendschutz-PIN eingeben")
        )
        switch result {
        case .succeeded:
            finish()
            return
        case .cancelled:
            break
        case .failed:
            show(.biometricsFailed(biometry))
        case .unavailable:
            // Gesperrt nach Fehlversuchen oder abgeschaltet: Der Knopf verschwindet, die PIN bleibt.
            biometry = await model.availableBiometry()
        }
        settleBiometrics()
    }

    /// Den Fokus setzt danach das `onChange` am Feld, sobald es wieder frei ist.
    private func settleBiometrics() {
        biometricPhase = .settled
    }

    /// Fokus für das PIN-Feld — erst, wenn keine Biometrie mehr offen ist (sonst öffnet sich die
    /// Tastatur hinter dem Face-ID-Dialog).
    private func focusField() {
        guard biometricPhase == .settled else { return }
        isFieldFocused = true
    }
}

/// Vier Punkte als Fortschritt. Gefüllt gegen Umriss unterscheidet sich in der Form, nicht nur in
/// der Farbe; VoiceOver liest den Stand am Feld, die Punkte selbst sind verborgen.
private struct ParentalPINDots: View {
    let filled: Int
    @ScaledMetric(relativeTo: .title2) private var size: CGFloat = StatePanelMetrics.pinDotSide
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: size) {
            ForEach(0..<ParentalPIN.length, id: \.self) { index in
                Circle()
                    .strokeBorder(DesignTokens.primaryText(for: colorScheme), lineWidth: StatePanelMetrics.pinDotStroke)
                    .background(
                        Circle().fill(index < filled ? DesignTokens.primaryText(for: colorScheme) : .clear)
                    )
                    .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }
}

/// „Zu viele Fehlversuche": Text mit ablaufendem Zähler. Die Ansage kommt einmal beim Erscheinen,
/// nicht bei jedem Sekundenschritt.
private struct ParentalPINWaitNotice: View {
    let until: Date
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: StatePanelMetrics.tightSpacing) {
            Text("Zu viele Fehlversuche. Nächster Versuch in:")
                .font(.callout)
            Text(timerInterval: Date.now...max(until, Date.now), countsDown: true)
                .font(.title3.monospacedDigit().weight(.semibold))
        }
        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .onAppear {
            AccessibilityNotification.Announcement(
                String(localized: "Zu viele Fehlversuche. Bitte warte.")
            ).post()
        }
    }
}

/// Schritt „Geräteprüfung" bei „PIN vergessen?": wartet auf Face ID oder Gerätecode, meldet ein
/// Scheitern als Text und bietet „Erneut versuchen" an.
private struct ParentalPINAuthenticationArea: View {
    let isWorking: Bool
    let message: ParentalPINMessage?
    let retry: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: StatePanelMetrics.entrySpacing) {
            if isWorking {
                ProgressView()
                    .controlSize(.large)
                    .accessibilityLabel(Text("Warte auf Face ID oder Gerätecode"))
            }
            if let message {
                Text(message.text)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            }
            if !isWorking {
                Button(action: retry) { DialogButtonLabel(title: "Erneut versuchen") }
                    .dialogButtonStyle()
            }
        }
    }
}
