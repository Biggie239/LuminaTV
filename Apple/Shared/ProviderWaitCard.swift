import IPTVDesignSystem
import IPTVPlayerSession
import SwiftUI

/// Die Wartekarte „Der Anbieter gibt den Zugang noch nicht frei“ (B-863): nicht-modal auf der schwarzen
/// Player-Fläche, weil der Zustand Fortschritt ist und keine Frage — er verschwindet von selbst, sobald
/// ein Bild kommt. Der Countdown ist reine Anzeige; die Zeitsteuerung liegt im Sitzungsmodell.
///
/// **Leinwand (B-898 R9-5, Plan 4.4, A11):** wie die Fehleransicht gebaut — direkt auf Schwarz, Symbol im festen Feld,
/// Hinweis in der Rolle „Text“, Zeile mit Countdown in „Meta“ mit Tabellenziffern, „Abbrechen“ als Leinwand-Primärknopf.
struct ProviderWaitCard: View {
    let wait: PlayerSessionModel.ProviderWait
    let onCancel: () -> Void
    /// Freiraum über dem Scrollbereich für die Kopfzeile, die über der Karte liegt (gemessen in `ProviderWaitLayer`).
    var topClearance: CGFloat = 0
    @FocusState private var cancelHasFocus: Bool

    var body: some View {
        let chrome = PlayerStageChrome.metrics
        return VStack(spacing: chrome.stateSpacing) {
            // B-940 (3): Symbol und Meldung scrollen, wenn sie über „Abbrechen“ nicht passen; der Anfang bleibt unter der
            // Kopfzeile mit „Schließen“ frei, die über der Karte liegt (`ProviderWaitLayer`).
            PlayerStateHeader(topClearance: topClearance) {
                VStack(spacing: chrome.stateSpacing) {
                    Image(systemName: "clock")
                        .resizable()
                        .scaledToFit()
                        .frame(width: chrome.stateSymbolSize, height: chrome.stateSymbolSize)
                        .foregroundStyle(PlayerChromePalette.textSecondary)
                        .accessibilityHidden(true)
                        .designMeasured("state.symbol")
                    waitMessage(chrome)
                }
            }
            // Leinwand-Primärknopf: flaches Amber mit dunkler Beschriftung (10,4:1), unabhängig vom App-Modus.
            Button("Abbrechen", action: onCancel)
                .buttonStyle(.leinwandPrimary)
                .focused($cancelHasFocus)
                .designMeasured("state.primary")
        }
        .onAppear {
            cancelHasFocus = true
            #if os(iOS)
            // Nur beim Eintritt: Die Karte kehrt jede Minute wieder, die Ansage nicht.
            if wait.round == 1 {
                AccessibilityNotification.Announcement(
                    String(localized: "Der Anbieter gibt den Zugang noch nicht frei. Das dauert nach einem Netzwechsel bis zu 5 Minuten.")
                ).post()
            }
            #endif
        }
    }

    /// Hinweis und Countdown.
    private func waitMessage(_ chrome: PlayerChromeMetrics) -> some View {
        // Hinweis und Countdown sind für VoiceOver ein Element; `.updatesFrequently` verhindert,
        // dass der Sekundentakt vorgelesen wird.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = remainingSeconds(at: context.date)
            VStack(spacing: Spacing.s8) {
                Text("Der Anbieter gibt den Zugang noch nicht frei. Das dauert nach einem Netzwechsel bis zu 5 Minuten.")
                    .font(TextRole.body.font)
                    .foregroundStyle(PlayerChromePalette.textPrimary)
                Text("Nächster Versuch in \(String(seconds)) s · Versuch \(String(wait.nextAttemptNumber)) von \(String(wait.totalStarts))")
                    .font(TextRole.meta.font)
                    .foregroundStyle(PlayerChromePalette.textSecondary)
                    .monospacedDigit()
            }
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Der Anbieter gibt den Zugang noch nicht frei. Das dauert nach einem Netzwechsel bis zu 5 Minuten."))
            .accessibilityValue(Text(
                "Nächster Versuch in \(String(spokenDuration(seconds))) · Versuch \(String(wait.nextAttemptNumber)) von \(String(wait.totalStarts))"
            ))
            .accessibilityAddTraits(.updatesFrequently)
        }
        .frame(maxWidth: chrome.stateMessageMaxWidth)
        .designMeasured("state.message")
        .padding(.horizontal, chrome.stateSideInset)
    }

    private func remainingSeconds(at date: Date) -> Int {
        max(0, Int(wait.nextRetryAt.timeIntervalSince(date).rounded(.up)))
    }

    /// „45 Sekunden“ statt „45 s“: VoiceOver liest die Abkürzung nicht zuverlässig als Zeit.
    private func spokenDuration(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.seconds], width: .wide))
    }
}

/// B-940 (3): Unterkante der Kopfzeile ohne Bedienung (`PlayerTopBar`: Rand plus Knopf oder Titel, der bei großer Schrift höher
/// ist), von der Oberkante ihrer Fläche aus gemessen.
struct PlayerTopBarBottomKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Wartekarte mit der Kopfzeile darüber. B-940 (3): Die Karte hält den Anfang ihres Scrollbereichs unter der **gemessenen**
/// Unterkante der Kopfzeile frei; bei großer Schrift ist der Titel höher als der Knopf „Schließen“.
struct ProviderWaitLayer<TopBar: View>: View {
    let wait: PlayerSessionModel.ProviderWait
    let onCancel: () -> Void
    @ViewBuilder let topBar: TopBar
    @State private var topBarBottom: CGFloat = 0

    var body: some View {
        ZStack {
            ProviderWaitCard(wait: wait, onCancel: onCancel, topClearance: topBarBottom)
            topBar
        }
        .onPreferenceChange(PlayerTopBarBottomKey.self) { topBarBottom = $0 }
    }
}

extension PlayerScreenContent {
    /// Phase `.waitingForProvider` (B-863): Karte statt Alert, Titelzeile mit „Schließen“ bleibt.
    func waitingContent(_ wait: PlayerSessionModel.ProviderWait, onCancel: @escaping () -> Void) -> some View {
        ProviderWaitLayer(wait: wait, onCancel: onCancel, topBar: { playerTopBar })
    }
}
