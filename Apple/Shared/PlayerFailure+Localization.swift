import SwiftUI
import IPTVDesignSystem
import IPTVPlayerSession

extension PlayerFailure {
    var localizedMessage: String {
        switch self {
        case .addressUnavailable: String(localized: "Die Wiedergabe-Adresse konnte nicht ermittelt werden.")
        case .localFileMissing: String(localized: "Diese Datei ist auf dem Gerät nicht mehr verfügbar.")
        case .playbackFailed(let error):
            error?.userMessage ?? String(localized: "Die Wiedergabe ist fehlgeschlagen.")
        case .liveStreamUnavailable:
            String(localized: "Dieser Live-Stream ist derzeit nicht erreichbar.")
        case .providerRefusesTitle: String(localized: "Dieser Titel wird vom Anbieter gerade nicht bereitgestellt. Andere Titel funktionieren möglicherweise.")
        case .providerStillBlocked:
            String(localized: "Der Anbieter hat den Zugang in 6 Minuten nicht freigegeben. Läuft über denselben Zugang gerade etwas anderes?")
        case .archiveUnavailable:
            String(localized: "Diese Sendung lässt sich gerade nicht von vorn abspielen.")
        case .resolve(let error): error.userMessage
        }
    }

    /// B-891 F3: Die Fehleransicht bietet dann „Zurück zu Live" statt „Erneut versuchen".
    var isArchiveUnavailable: Bool {
        if case .archiveUnavailable = self { return true }
        return false
    }
}

extension ScenePhase {
    var playerSceneActivity: PlayerSceneActivity {
        switch self {
        case .active: .active
        case .inactive: .inactive
        case .background: .background
        @unknown default: .inactive
        }
    }
}

/// Fehleransicht des Players. Liegt seit B-891 PR 4 hier statt in `PlayerPlaybackSurface.swift`
/// (Datei-Längen-Gate) — neben der Lokalisierung der Fehlergründe, die sie anzeigt.
///
/// **Leinwand (B-898 R9-5, Plan 4.4, A11):** direkt auf Schwarz, ohne Karte und ohne Glas. Symbol im festen Feld,
/// Meldung in der Rolle „Text“, Hauptknopf als Leinwand-Primärknopf (flaches Amber, Beschriftung `onAction`),
/// „Schließen“ als Sekundärknopf. Beide Knöpfe tragen ihre Farben selbst und hängen nicht am App-Modus oder an
/// UIKit-Traits (der frühere `borderedProminent` erbte im hellen Modus das helle App-Amber). Die Fehleransicht hat keine
/// Titel-Kopfzeile, nur ihre tatsächlichen Aktionen.
struct PlayerPlaybackErrorView: View {
    let message: String
    let onRetry: () -> Void
    let onDismiss: () -> Void
    /// B-891 F3: gesetzt → „Zurück zu Live" ersetzt „Erneut versuchen" (beides führte zu Live).
    var onReturnToLive: (() -> Void)?
    /// B-908 P4e-2: gesetzt → dritter Knopf „Andere Fassung wählen“ zwischen Hauptknopf und „Schließen“. Er erscheint nie
    /// zusammen mit „Zurück zu Live“ (Live hat keine Fassungen). Vorgabe `nil`: die Ansicht ist wörtlich die bisherige.
    var onChooseOtherVersion: (() -> Void)?

    var body: some View {
        let chrome = PlayerStageChrome.metrics
        VStack(spacing: chrome.stateSpacing) {
            PlayerStateHeader {
                VStack(spacing: chrome.stateSpacing) {
                    Image(systemName: "exclamationmark.triangle")
                        .resizable()
                        .scaledToFit()
                        .frame(width: chrome.stateSymbolSize, height: chrome.stateSymbolSize)
                        .foregroundStyle(PlayerChromePalette.textSecondary)
                        .designMeasured("state.symbol")
                    Text(message)
                        .font(TextRole.body.font)
                        .foregroundStyle(PlayerChromePalette.textPrimary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: chrome.stateMessageMaxWidth)
                        .designMeasured("state.message")
                        .padding(.horizontal, chrome.stateSideInset)
                }
            }
            VStack(spacing: chrome.stateButtonSpacing) {
                if let onReturnToLive {
                    Button("Zurück zu Live", action: onReturnToLive)
                        .buttonStyle(.leinwandPrimary)
                        .designMeasured("state.primary")
                } else {
                    Button("Erneut versuchen", action: onRetry)
                        .buttonStyle(.leinwandPrimary)
                        .designMeasured("state.primary")
                }
                // B-908 P4e-2: dritter Knopf zwischen Hauptknopf und „Schließen“, nie zusammen mit „Zurück zu Live“.
                if let onChooseOtherVersion, onReturnToLive == nil {
                    Button("Andere Fassung wählen", action: onChooseOtherVersion)
                        .buttonStyle(.leinwandSecondary)
                        .designMeasured("state.otherVersion")
                }
                Button("Schließen", action: onDismiss)
                    .buttonStyle(.leinwandSecondary)
                    .designMeasured("state.secondary")
            }
        }
    }
}

/// B-940 (3): Symbol und Meldung einer Zustandsfläche (Fehleransicht, Wartekarte). Passen sie in voller Länge über die Knöpfe,
/// steht der Inhalt wörtlich wie bisher. Sonst (größte Schrift im iPhone-Querformat) scrollen nur Symbol und Meldung, die
/// Knöpfe darunter bleiben stehen. Vorher drückte der Stapel die Meldung auf „…“ zusammen, und das feste Symbolfeld ragte in
/// den Text.
///
/// `topClearance` hält den Anfang des Scrollbereichs unter einer Kopfzeile frei, die über der Fläche liegt (Wartekarte).
struct PlayerStateHeader<Content: View>: View {
    var topClearance: CGFloat = 0
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView(.vertical) {
                content
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .contentMargins(.top, topClearance, for: .scrollContent)
        }
        .designMeasured("state.header")
    }
}

/// Maße der Zustandsflächen für die Plattform, für die gebaut wird (Fehleransicht, Wartekarte, Countdown). Die
/// Zustandsflächen haben keine Breitenklasse: Sie stehen mittig und messen die Meldung selbst.
enum PlayerStageChrome {
    static var metrics: PlayerChromeMetrics {
        #if os(tvOS)
        PlayerChromeMetrics(windowWidth: 0, isTV: true)
        #else
        PlayerChromeMetrics(windowWidth: 0)
        #endif
    }
}
