import SwiftUI
import IPTVDesignSystem
import IPTVPlayback
import IPTVSync

/// Der „Nächste Folge"-Countdown nach dem Wiedergabeende (B-604) — das Bild, das das Onboarding
/// seit jeher verspricht: Amber-Ring mit Restsekunden, Folgen-Beschriftung, „Jetzt abspielen"
/// und „Abbrechen".
///
/// **Leinwand (B-898 R9-5, Plan 4.4):** Schriftrollen statt fester Größen (Titel „Reihentitel“, Folge „Beschreibung“),
/// „Jetzt abspielen“ als Leinwand-Primärknopf, „Abbrechen“ als Sekundärknopf. Die Folgenzeile steht in Text primär: Text
/// sekundär erreicht über einem weißen Endbild unter der Abdunklung nur 3,7:1 (Rechentest).
///
/// **Eine Ansicht für beide Plattformen und beide Engines:** Sie liegt als oberste Ebene über der
/// Player-Fläche (`PlayerScreen.body`), nicht in den Engine-Overlays — die AVKit-Fläche bringt
/// eigene Controls mit, das VLC-Overlay ebenso; das Angebot gehört über beide.
///
/// **Die Zeit ist bewusst nur der Treiber:** Die Politik (Reihenfolge, genau EIN Feuern, Abbruch
/// endgültig) liegt getestet in `AutoplayCountdownState`; hier läuft lediglich ein Sekundentakt
/// der echten Uhr, der den Automaten tickt. Der Player ist zu diesem Zeitpunkt beendet — der Takt
/// konkurriert mit nichts.
struct AutoplayCountdownOverlay: View {
    let entry: EpisodeAutoplayQueue.Entry
    let onPlayNow: () -> Void
    let onCancel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var countdown = AutoplayCountdownState()
    #if os(tvOS)
    private enum FocusTarget { case playNow, cancel }
    @FocusState private var focusedTarget: FocusTarget?
    #endif

    var body: some View {
        ZStack {
            // Abdunkelung über dem Endbild — kein Vollschwarz, das letzte Bild bleibt als Kontext
            // erkennbar (Streaming-Konvention, und das Onboarding zeigt es genauso).
            PlayerChromePalette.ground.opacity(PlayerChromePalette.countdownCoverage)
                .ignoresSafeArea()

            // Die Knopfreihe allein waagerecht zu stapeln reicht nicht — im
            // Querformat bleiben einem iPhone bei Accessibility-Textgrößen nur rund 320–430 Punkte
            // Höhe, und Ring, Überschriften und die gestapelten Knöpfe liefen darüber hinaus:
            // „Abbrechen" landete außerhalb des Bildes und war damit unerreichbar. Deshalb prüft
            // `ViewThatFits` jetzt die HÖHE: erst die volle Darstellung, dann eine gedrängte
            // (kleinerer Ring, engere Abstände, weniger Rand) — und als letzter Ausweg dieselbe
            // gedrängte Fassung scrollbar, damit die Knöpfe in jedem Fall erreichbar bleiben.
            ViewThatFits(in: .vertical) {
                content(compact: false)
                content(compact: true)
                ScrollView { content(compact: true) }
            }
        }
        // Ein Element für VoiceOver: Titel, Folge und Restzeit in einer Ansage statt vier
        // Einzelfragmenten; die Knöpfe bleiben eigenständig fokussierbar.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Nächste Folge: \(String(entry.displayLabel))"))
        .accessibilityValue(Text(CountedText.startsInSeconds(countdown.remaining)))
        .task {
            // Sekundentakt der echten Uhr — die Entscheidungslogik sitzt im getesteten Automaten.
            let clock = ContinuousClock()
            while !Task.isCancelled {
                try? await clock.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                switch countdown.tick() {
                case .counting:
                    continue
                case .fire:
                    onPlayNow()
                    return
                case .finished:
                    return
                }
            }
        }
        #if os(tvOS)
        .focusSection()
        .defaultFocus($focusedTarget, .playNow)
        .onAppear { focusedTarget = .playNow }
        .task { focusedTarget = .playNow }
        #endif
    }

    /// Der Inhalt in zwei Größen — `compact` ist die Fassung für flache Fenster (iPhone im
    /// Querformat mit großen Textgrößen), siehe `ViewThatFits` in `body`.
    private func content(compact: Bool) -> some View {
        VStack(spacing: compact ? chrome.countdownContentSpacing * 0.5 : chrome.countdownContentSpacing) {
            countdownRing(size: compact ? chrome.countdownRingSize * PlayerChromeMetrics.countdownCompactFactor : chrome.countdownRingSize)

            VStack(spacing: compact ? Spacing.s4 : Spacing.s8) {
                Text("Nächste Folge")
                    .font(TextRole.rowTitle.font)
                    .foregroundStyle(PlayerChromePalette.textPrimary)
                Text(entry.displayLabel)
                    .font(TextRole.description.font)
                    .foregroundStyle(PlayerChromePalette.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }

            buttons
        }
        .padding(compact ? Spacing.s16 : Spacing.s40)
        .frame(maxWidth: .infinity)
    }

    /// Der Ring aus dem Onboarding (`OnboardingCountdownRing`), produktionsfest: Design-Token statt
    /// Hex, Füllstand folgt der Restzeit. Reduce Motion: keine Trim-Animation, nur die Zahl zählt.
    private func countdownRing(size: CGFloat) -> some View {
        ZStack {
            Circle()
                .stroke(PlayerChromePalette.countdownRingTrack, lineWidth: size * 0.13)
            Circle()
                .trim(from: 0, to: remainingFraction)
                .stroke(
                    PlayerChromePalette.fill,
                    style: StrokeStyle(lineWidth: size * 0.13, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .linear(duration: 1), value: remainingFraction)
            Text(String(countdown.remaining))
                .font(.system(size: size * 0.42, weight: .heavy)) // raster-ausnahme: Zahl im Ring folgt dem Ringmaß
                .foregroundStyle(PlayerChromePalette.fill)
                .contentTransition(.numericText(countsDown: true))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// Bei Accessibility-Textgrößen auf kompakten iPhones passt die feste Reihe nicht
    /// mehr — `ViewThatFits` stapelt die Knöpfe dann untereinander, statt sie aus der sichtbaren
    /// Fläche zu drängen (Projektregel: Dynamic Type mitpflegen).
    ///
    /// tvOS: bewusst **kein** `ViewThatFits` — doppelte Button-Bäume stehlen den Default-Fokus
    /// (B-813); auf dem Fernseher reicht die waagerechte Reihe.
    private var buttons: some View {
        #if os(tvOS)
        HStack(spacing: chrome.stateButtonSpacing) {
            playNowButton
            cancelButton
        }
        #else
        ViewThatFits(in: .horizontal) {
            HStack(spacing: chrome.stateButtonSpacing) {
                playNowButton
                cancelButton
            }
            VStack(spacing: Spacing.s12) {
                playNowButton
                cancelButton
            }
        }
        #endif
    }

    private var playNowButton: some View {
        Button {
            countdown.cancel()
            onPlayNow()
        } label: {
            Label("Jetzt abspielen", systemImage: "play.fill")
        }
        .buttonStyle(.leinwandPrimary)
        .designMeasured("countdown.play")
        #if os(tvOS)
        .focused($focusedTarget, equals: .playNow)
        #endif
    }

    private var cancelButton: some View {
        Button {
            countdown.cancel()
            onCancel()
        } label: {
            Text("Abbrechen")
        }
        .buttonStyle(.leinwandSecondary)
        .designMeasured("countdown.cancel")
        #if os(tvOS)
        .focused($focusedTarget, equals: .cancel)
        #endif
    }

    private var remainingFraction: CGFloat {
        CGFloat(countdown.remaining) / CGFloat(AutoplayCountdownState.defaultDuration)
    }

    /// Maße der Plattform aus `PlayerChromeMetrics` (Ring 88, Apple TV 140; Abstände auf der Skala).
    private var chrome: PlayerChromeMetrics { PlayerStageChrome.metrics }
}
