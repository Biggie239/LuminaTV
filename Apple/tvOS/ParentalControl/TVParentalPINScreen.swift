import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// **PIN-Eingabe für Apple TV** (B-876 PR 5, Plan Abschnitt 5): ein eigenes Ziffernfeld mit den
/// Tasten 1–9, 0 und „Löschen" statt einer Bildschirmtastatur. Jede Taste ist ein `Button` im
/// Hausstil (`leinwandFocusableButtonStyle()`: nur der Bernstein-Ring zeigt den Fokus), das Feld ist
/// eine eigene Fokus-Sektion, der Vorfokus liegt auf „1", die Menü-Taste bricht ab.
///
/// **Dieselben Sicherheitseigenschaften wie das iOS-Blatt.** Der Zustand dieser Fläche enthält nur
/// Schritt, Meldung, Arbeitsflag und die Eingabe bis zur vierten Ziffer. Mit der vierten wird sie
/// geleert und die PIN als `ParentalPIN` (nicht ausgebbar) sofort an `ParentalPINSubmitter`
/// gereicht; solange das Modell arbeitet oder eine Wartezeit läuft, wird jede Taste verworfen. Nach
/// einem Speicherfehler beginnt die Bestätigung wieder bei der ersten neuen Eingabe, eine erloschene
/// Freigabe führt zum passenden Nachweis (`ParentalPINTransition`). Nichts davon wird protokolliert.
///
/// **VoiceOver:** Die fokussierte Taste wird als Ziffer bzw. „Löschen" gelesen. Der Stand sagt
/// „2 von 4 Ziffern" — nie die Ziffern. Fehler stehen als Text da und werden angesagt.
struct TVParentalPINScreen: View {
    /// `true` = Ablauf abgeschlossen (entsperrt, gespeichert, entfernt), `false` = abgebrochen.
    let onFinish: (Bool) -> Void
    /// „PIN vergessen?" — nur dort angeboten, wo eine bestehende PIN verlangt wird. Der Aufrufer
    /// schließt dieses Feld und führt zu „Lokal löschen".
    var onForgotPIN: (() -> Void)?

    @Environment(ParentalControlModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    @State private var mode: ParentalPINMode
    @State private var step: ParentalPINStep
    @State private var pad = ParentalDigitPadState()
    @State private var message: ParentalPINMessage?
    @State private var isWorking = false
    @FocusState private var focusedControl: Control?

    /// Fokusziele dieser Fläche: die zwölf Tasten und „PIN vergessen?".
    private enum Control: Hashable {
        case key(ParentalPadKey)
        case forgot
    }

    private static let keyWidth: CGFloat = StatePanelMetrics.AppleTV.pinKeyWidth
    private static let keyHeight: CGFloat = StatePanelMetrics.AppleTV.pinKeyHeight

    init(mode: ParentalPINMode, onForgotPIN: (() -> Void)? = nil, onFinish: @escaping (Bool) -> Void) {
        _mode = State(initialValue: mode)
        _step = State(initialValue: mode.steps[0])
        self.onFinish = onFinish
        self.onForgotPIN = onForgotPIN
    }

    var body: some View {
        // Sekündlich: Die Wartezeit läuft ab, und das Feld wird dann wieder frei.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let waitingUntil = model.waitUntil.flatMap { $0 > context.date ? $0 : nil }
            // Die Wartezeit gilt nur für das Prüfen der bestehenden PIN, nie für das Festlegen einer neuen.
            let activeWait = step == .current ? waitingUntil : nil
            content(waitingUntil: activeWait)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .leinwandScreenBackground(colorScheme)
        .onExitCommand { cancel() }
        .onDisappear {
            // Die Freigabe gilt nur, solange diese Fläche offen ist.
            pad.clear()
            model.cancelPendingAuthorizations()
        }
        .onChange(of: scenePhase) { _, phase in
            // Eine halb getippte PIN überlebt keinen Wechsel aus dem Vordergrund.
            if phase != .active { pad.clear() }
        }
    }

    private func content(waitingUntil: Date?) -> some View {
        VStack(spacing: Spacing.s32) {
            VStack(spacing: Spacing.s12) {
                Text(ParentalPINCopy.title(mode: mode, step: step))
                    .font(TextRole.pageTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .accessibilityAddTraits(.isHeader)
                Text(ParentalPINCopy.hint(mode: mode, step: step))
                    .font(TextRole.body.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            .multilineTextAlignment(.center)

            statusArea(waitingUntil: waitingUntil)
            TVParentalPINDots(filled: pad.count)
            keyPad(isBlocked: isWorking || waitingUntil != nil)
            if let onForgotPIN, mode.offersForgottenPIN(at: step) {
                DialogButtonStack {
                    Button {
                        forgot(onForgotPIN)
                    } label: {
                        DialogButtonLabel(title: "PIN vergessen?")
                    }
                    .dialogButtonStyle()
                    .focused($focusedControl, equals: .forgot)
                    .disabled(isWorking)
                }
            }
        }
        .padding(.horizontal, Spacing.s80)
        .padding(.vertical, Spacing.s40)
        .frame(maxWidth: StatePanelMetrics.AppleTV.pinColumnMaxWidth)
    }

    // MARK: - Meldungen

    @ViewBuilder
    private func statusArea(waitingUntil: Date?) -> some View {
        // Fester Platz, damit das Ziffernfeld beim Erscheinen einer Meldung nicht springt.
        VStack(spacing: Spacing.s8) {
            if let waitingUntil {
                Text("Zu viele Fehlversuche. Nächster Versuch in:")
                    .font(TextRole.body.font)
                Text(timerInterval: Date.now...max(waitingUntil, Date.now), countsDown: true)
                    .font(TextRole.rowTitle.font.monospacedDigit())
                    .accessibilityHidden(true)
            } else if let message {
                Text(message.text)
                    .font(TextRole.body.font)
                    .accessibilityIdentifier("parentalPIN.message")
            }
        }
        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: StatePanelMetrics.AppleTV.pinStatusMinHeight)
        .accessibilityElement(children: .combine)
        .onChange(of: waitingUntil == nil) { _, isFree in
            if isFree { focusedControl = .key(.digit(1)) }
        }
        .onChange(of: waitingUntil != nil) { _, isWaiting in
            if isWaiting {
                AccessibilityNotification.Announcement(
                    String(localized: "Zu viele Fehlversuche. Bitte warte.")
                ).post()
            }
        }
    }

    // MARK: - Ziffernfeld

    private func keyPad(isBlocked: Bool) -> some View {
        VStack(spacing: Spacing.s16) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: Spacing.s16) {
                    ForEach(1...3, id: \.self) { column in
                        keyButton(.digit(row * 3 + column), isBlocked: isBlocked)
                    }
                }
            }
            HStack(spacing: Spacing.s16) {
                keyButton(.delete, isBlocked: isBlocked)
                keyButton(.digit(0), isBlocked: isBlocked)
                Color.clear.frame(width: Self.keyWidth, height: Self.keyHeight)
                    .accessibilityHidden(true)
            }
        }
        // Eigene Fokus-Sektion, Vorfokus auf „1".
        .focusSection()
        .defaultFocus($focusedControl, .key(.digit(1)), priority: .userInitiated)
    }

    private func keyButton(_ key: ParentalPadKey, isBlocked: Bool) -> some View {
        Button {
            press(key, isBlocked: isBlocked)
        } label: {
            Group {
                switch key {
                case .digit(let value):
                    Text(String(value)).font(.statePanelPINDigit)
                case .delete:
                    Text("Löschen").font(TextRole.lineTitle.font)
                }
            }
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .frame(width: Self.keyWidth, height: Self.keyHeight)
            .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
        }
        .leinwandFocusableButtonStyle()
        .focused($focusedControl, equals: .key(key))
        .accessibilityLabel(Text(key.spokenLabel))
    }

    // MARK: - Ablauf

    private func press(_ key: ParentalPadKey, isBlocked: Bool) {
        switch pad.press(key, isWorking: isBlocked) {
        case .discarded:
            return
        case .progressed:
            announceProgress()
        case .submit(let pin):
            // Das Feld ist bereits geleert; weitere Tasten werden bis zum Ende der Arbeit verworfen.
            isWorking = true
            Task { await submit(pin) }
        }
    }

    private func announceProgress() {
        // Der Stand, nie die Ziffern.
        AccessibilityNotification.Announcement(ParentalDigitPadState.progressText(count: pad.count)).post()
    }

    private func submit(_ pin: ParentalPIN) async {
        isWorking = true
        message = nil
        defer { pad.clear() }
        let result = await ParentalPINSubmitter.submit(pin, mode: mode, step: step, model: model)
        switch result {
        case .finish: finish()
        case .advance(let next): advance(to: next)
        case .stay(let failure): if let failure { show(failure) }
        case .transition(let transition): apply(transition)
        }
        isWorking = false
    }

    private func apply(_ transition: ParentalPINTransition) {
        switch transition {
        case .finish:
            finish()
        case .step(let next, let failure):
            step = next
            focusedControl = .key(.digit(1))
            if let failure { show(failure) }
        }
    }

    private func advance(to next: ParentalPINStep) {
        step = next
        focusedControl = .key(.digit(1))
        AccessibilityNotification.Announcement(
            String(localized: ParentalPINCopy.title(mode: mode, step: next))
        ).post()
    }

    private func show(_ newMessage: ParentalPINMessage) {
        message = newMessage
        AccessibilityNotification.Announcement(newMessage.text).post()
    }

    private func finish() {
        pad.clear()
        onFinish(true)
        dismiss()
    }

    private func cancel() {
        pad.clear()
        model.cancelPendingAuthorizations()
        onFinish(false)
        dismiss()
    }

    private func forgot(_ action: () -> Void) {
        pad.clear()
        model.cancelPendingAuthorizations()
        onFinish(false)
        dismiss()
        action()
    }
}

/// Vier Punkte als Fortschritt. Gefüllt gegen Umriss unterscheidet sich in der Form, nicht nur in
/// der Farbe. Die Punkte sind für VoiceOver ein einziges Element mit dem Stand „2 von 4 Ziffern".
private struct TVParentalPINDots: View {
    let filled: Int
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: Spacing.s32) {
            ForEach(0..<ParentalPIN.length, id: \.self) { index in
                Circle()
                    .strokeBorder(DesignTokens.primaryText(for: colorScheme), lineWidth: StatePanelMetrics.AppleTV.pinDotStroke)
                    .background(
                        Circle().fill(index < filled ? DesignTokens.primaryText(for: colorScheme) : .clear)
                    )
                    .frame(width: StatePanelMetrics.AppleTV.pinDotSide, height: StatePanelMetrics.AppleTV.pinDotSide)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("PIN"))
        .accessibilityValue(Text(ParentalDigitPadState.progressText(count: filled)))
    }
}
