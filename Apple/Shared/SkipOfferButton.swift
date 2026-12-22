import SwiftUI
import IPTVDesignSystem
import IPTVPlayback
import IPTVPlayerSession

/// Der schlichte Knopf „Überspringen“ bzw. „Nächste Folge“ im Player (B-907, Plan 3.7). Aussehen seit B-898 R9-5
/// (N7): helle Kapsel mit dunkler Schrift und feiner dunkler Kontur (trägt über hellem Bild); Zählring und Zahl auf der
/// hellen Kapsel dunkel (Amber auf Hell erreicht nur rund 1,6:1). Beide Knöpfe („Nächste Folge“ und „Abbrechen“) teilen
/// das Kapsel-Aussehen.
///
/// **Eine Ansicht für beide Plattformen und beide Engines.** Sie kennt keine Engine: Sie bekommt das
/// veröffentlichte Angebot (mit Ticket) und ruft jede Aktion **mit dem Ticket des gerade angezeigten
/// Angebots** auf. Ob die Aktion noch gilt, prüft allein die Sitzung (`redeem`).
///
/// **Zählung (E2):** Bei `.nextEpisode(countdown: true)` zählt der Knopf die Restsekunden selbst
/// (`SkipOfferCountdownDriver`, bei Pause angehalten) und ruft beim Ablauf mit dem Ticket seines Starts auf.
/// „Abbrechen“ stoppt nur die Zählung, das Bild läuft weiter.
///
/// **Ein Zustand, keine Spiegel:** Die Ansicht hält nur den Treiber. Jeder Eingang (Meldung aus `onChange`, Start aus
/// `.task`, Aufwachen im Lauf) liest Sitzung, Wiedergabe und gespeicherte Abdeckung **in diesem Moment** über `live`
/// und verwirft sich, wenn sein Ticket nicht das der Sitzung ist.
///
/// **Barrierefreiheit:** Der Zustand steht im Wort und in der Zahl, nie nur in der Farbe. Eine Ansage je Angebot
/// (Gate im Automaten). Dynamic Type bricht um statt zu kürzen. Reduce Motion: kein Ring, nur die Zahl.
struct SkipOfferButton: View {
    /// Was die Wurzel in diesem Durchlauf gezeichnet hat: Ticket, Angebot, Abdeckung (alle Lesarten in einem Wert)
    /// und Wiedergabe. Eine offene Fläche (Wiedergabe-Menü, Panel) blendet die Kapsel aus und nimmt ihr Treffer,
    /// VoiceOver und Fokus; eine laufende Zählung pausiert und läuft danach weiter (`SkipOfferVisibility`).
    let stage: SkipOfferStage<PlayerOfferTicket>
    /// Der Zustand dieses Moments aus der Sitzung (nicht aus einer Kopie der Ansicht).
    let live: @MainActor () -> SkipOfferLive<PlayerOfferTicket>?
    /// Fokusziel in der Kapsel; der Zustand gehört der Wurzel, damit ihre Kommando-Tabelle weiß, wo der Fokus liegt
    /// (nur tvOS wertet ihn aus).
    let focus: FocusState<SkipOfferFocusTarget?>.Binding
    /// Nur tvOS: Ist die Bedienung ausgeblendet, nimmt der Knopf den Fokus (Plan 3.7).
    let controlsVisible: Bool
    let onSkip: @MainActor @Sendable (SkipOfferTicket) -> Void
    let onCancelCountdown: @MainActor @Sendable (SkipOfferTicket) -> Void
    let onPlayNext: @MainActor @Sendable (SkipOfferTicket) -> Void
    var onResumeTitle: @MainActor @Sendable (TitleResumeOfferTicket) -> Void = { _ in }

    @State private var driver = SkipOfferCountdownDriver<PlayerOfferTicket>()

    /// Restsekunden des gezeigten Tickets; ein noch unbekanntes Ticket zeigt den Startwert.
    private var remaining: Int { driver.remaining(for: stage.ticket) }

    var body: some View {
        content(stage.presentation)
            .opacity(stage.isFree ? 1 : 0)
            .allowsHitTesting(stage.isFree)
            .accessibilityHidden(!stage.isFree)
            .disabled(!stage.isFree)
            // Jede Meldung (Ticket, Angebot, Abdeckung, Wiedergabe) geht an den Automaten; er liest den Rest des
            // Zustands selbst und verwirft eine veraltete Meldung.
            .onChange(of: stage, initial: true) { _, new in driver.observe(new, live: live) }
            // Je Angebot (Ticket) ein Lauf; ein neues Ticket beendet den Task des alten, der Automat ordnet die Läufe.
            .task(id: stage.ticket) {
                await driver.run(
                    for: stage.ticket, live: live, sleep: { try await Task.sleep(for: $0) },
                    onFire: { ticket in if case .skip(let skipTicket) = ticket { onPlayNext(skipTicket) } }
                )
            }
            #if os(tvOS)
            .focusSection()
            // Bedienung ausgeblendet: der Hauptknopf nimmt den Fokus, aber nur, wenn er nicht schon in der
            // Kapsel liegt (sonst riss das Ausblenden den Fokus von „Abbrechen“ weg, R1). Bedienung sichtbar:
            // kein Fokusraub, die Fokus-Engine navigiert (R2). Die Entscheidung fällt aus **beiden neuen Werten**
            // (Bedienung und Abdeckung als ein Wert), auch wenn nur die Abdeckung endet (F4).
            .onChange(of: SkipOfferControlsFocus(controlsVisible: controlsVisible, isCovered: stage.isCovered), initial: true) { _, new in
                if new.takesFocus(focusInCapsule: focus.wrappedValue != nil) { focus.wrappedValue = .primary }
            }
            #endif
    }

    // MARK: - Aufbau

    @ViewBuilder
    private func content(_ presentation: SkipOfferPresentation) -> some View {
        if presentation.showsCountdown {
            #if os(tvOS)
            // Bewusst kein `ViewThatFits` auf tvOS: doppelte Button-Bäume stehlen den Default-Fokus (B-813).
            HStack(spacing: Metrics.spacing) {
                primaryButton(presentation)
                cancelButton
            }
            #else
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Metrics.spacing) {
                    primaryButton(presentation)
                    cancelButton
                }
                VStack(alignment: .trailing, spacing: Metrics.spacing) {
                    primaryButton(presentation)
                    cancelButton
                }
            }
            #endif
        } else {
            primaryButton(presentation)
        }
    }

    private func primaryButton(_ presentation: SkipOfferPresentation) -> some View {
        let button = Button(action: primaryAction) {
            HStack(spacing: 10) { // raster-ausnahme: Abstand Ring–Text, Sichtprüfung B-907 PR 4
                if presentation.showsCountdown {
                    countdownBadge
                } else if case .resumeAt = presentation {
                    Image(systemName: "play.fill")
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "forward.fill")
                        .accessibilityHidden(true)
                }
                Text(presentation.titleString())
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .modifier(CapsuleChrome())
        }
        .accessibilityLabel(Text(presentation.spokenString()))
        .accessibilityValue(Text(presentation.showsCountdown ? CountedText.startsInSeconds(remaining) : ""))
        #if os(tvOS)
        return button
            .buttonStyle(SkipOfferCapsuleFocusStyle())
            .focused(focus, equals: .primary)
            .overlay { SkipOfferFocusRing(isFocused: focus.wrappedValue == .primary) }
        #else
        return button.buttonStyle(.plain)
        #endif
    }

    private var cancelButton: some View {
        let button = Button {
            #if os(tvOS)
            // R4: Der Fokus geht zuerst an den Hauptknopf; „Abbrechen“ verschwindet unter der Aktion, und der
            // Fokus darf dabei nicht ins Leere fallen.
            focus.wrappedValue = .primary
            #endif
            if case .skip(let ticket) = stage.ticket { onCancelCountdown(ticket) }
        } label: {
            Text(SkipOfferText.cancel.key)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(CapsuleChrome())
        }
        #if os(tvOS)
        return button.buttonStyle(SkipOfferCapsuleFocusStyle()).focused(focus, equals: .cancel)
            .overlay { SkipOfferFocusRing(isFocused: focus.wrappedValue == .cancel) }
        #else
        return button.buttonStyle(.plain)
        #endif
    }

    /// Restsekunden: Zahl im Ring; mit Reduce Motion nur die Zahl, ohne Ring und ohne Animation.
    private var countdownBadge: some View {
        SkipOfferCountdownRing(remaining: remaining)
    }

    // MARK: - Aktionen

    private func primaryAction() {
        switch (stage.presentation, stage.ticket) {
        case (.skip, .skip(let ticket)):
            onSkip(ticket)
        case (.nextEpisode, .skip(let ticket)):
            onPlayNext(ticket)
        case (.resumeAt, .titleResume(let ticket)):
            onResumeTitle(ticket)
        default:
            break
        }
    }
}

/// Die zwei Fokusziele der Kapsel (tvOS-Fokusregel, B-907).
enum SkipOfferFocusTarget: Hashable, Sendable {
    case primary
    case cancel
}

/// Zählring der Kapsel: Zahl im Ring, mit Reduce Motion nur die Zahl ohne Ring und ohne Animation. Der Ring folgt der
/// Kapselfarbe (N7): dunkel auf der hellen Kapsel. Eigene Ansicht, damit der Prüfstand (`PlayerStageHarness`) denselben
/// Ring zeigt; die Zählung selbst liegt im Automaten (`SkipOfferCountdownDriver`) und kommt als `remaining`.
struct SkipOfferCountdownRing: View {
    let remaining: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .callout) private var ringSize: CGFloat = SkipOfferButton.Metrics.ringSize

    var body: some View {
        ZStack {
            if !reduceMotion {
                Circle()
                    .stroke(PlayerChromePalette.capsuleRingTrack, lineWidth: 3)
                Circle()
                    .trim(from: 0, to: CGFloat(remaining) / CGFloat(AutoplayCountdownState.defaultDuration))
                    .stroke(PlayerChromePalette.capsuleRing, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 1), value: remaining)
            }
            Text(String(remaining))
                .font(SkipOfferButton.Metrics.badgeFont.monospacedDigit())
                .foregroundStyle(PlayerChromePalette.capsuleRing)
        }
        .frame(width: ringSize, height: ringSize)
        // Die Zahl steht schon im Wert des Hauptknopfs („Startet in … Sekunden“).
        .accessibilityHidden(true)
    }
}

#if os(tvOS)
/// Fokus der Kapsel auf dem Apple TV (R9-5). Der gemeinsame Stil `.iptvTvFocusCapsule` zeichnet den Amberrand
/// von außen nach innen über die Kapsel und überdeckt damit die dunkle Kontur, die die helle Kapsel über Weiß trägt; der Amberring
/// allein hat gegen Weiß 1,75:1. Dieser Stil ist **`.iptvTvFocusCapsule` ohne die Ringzeichnung** (`IPTVTvFocusButtonStyle`):
/// gleiche rechteckige Interaktionskontur (`.contentShape(.rect)`), Druck 0,78, Animation 0,15 s (aus bei „Bewegung reduzieren“),
/// kein Skalieren. Den Ring zeichnet `SkipOfferFocusRing` **außerhalb des Knopfs** als Überlagerung an der Aufrufstelle: Zeichnung
/// außerhalb der Kapselform vergrößert sonst den gemeldeten Rahmen des Knopfs (gemessen: 80 → 100 pt), auch ohne Padding und
/// versteckt. Fokusziele und Fokusbindungen bleiben unberührt.
struct SkipOfferCapsuleFocusStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
    }
}

/// Der Fokusring der Kapsel (Apple TV), nur gezeichnet: von innen nach außen dunkler Spalt (4), Amberring (4), dunkle Außenkante
/// (2) als drei mittig gezogene Striche auf der nach außen versetzten Kapselform. Kein Padding, keine Layoutänderung, keine
/// Trefferfläche, für VoiceOver versteckt. Der Ring ragt über den Rahmen des Knopfs hinaus, liegt aber ganz außerhalb der Kapsel.
struct SkipOfferFocusRing: View {
    let isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let metrics = PlayerStageChrome.metrics
        ZStack {
            band(from: 0, width: metrics.capsuleFocusGap, color: PlayerChromePalette.capsuleFocusGap)
            band(from: metrics.capsuleFocusGap, width: metrics.capsuleFocusRing, color: PlayerChromePalette.capsuleFocusRing)
            band(
                from: metrics.capsuleFocusGap + metrics.capsuleFocusRing, width: metrics.capsuleFocusEdge,
                color: PlayerChromePalette.capsuleFocusEdge
            )
        }
        .opacity(isFocused ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Ein Band im Abstand `from` bis `from + width` außerhalb der Kapselkante.
    private func band(from offset: CGFloat, width: CGFloat, color: Color) -> some View {
        Capsule().inset(by: -(offset + width / 2)).stroke(color, lineWidth: width)
    }
}
#endif

/// Helle Kapsel mit dunkler Schrift und feiner dunkler Kontur (Zustand nie nur über Farbe: das Wort steht in der Kapsel),
/// Trefferfläche mindestens 44 pt. Die Farben kommen aus `PlayerChromePalette` und gelten unabhängig vom App-Modus:
/// Schrift auf Kapsel 16,6:1, Kontur gegen Weiß mindestens 3:1, Kapsel gegen schwarzes Bild mehr als 7:1.
struct CapsuleChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(SkipOfferButton.Metrics.font)
            .foregroundStyle(PlayerChromePalette.capsuleText)
            .padding(.horizontal, SkipOfferButton.Metrics.horizontalPadding)
            .padding(.vertical, SkipOfferButton.Metrics.verticalPadding)
            .frame(minHeight: SkipOfferButton.Metrics.minimumHeight)
            .background(Capsule().fill(PlayerChromePalette.capsuleFill))
            .overlay(Capsule().strokeBorder(PlayerChromePalette.capsuleOutline, lineWidth: PlayerStageChrome.metrics.capsuleOutlineWidth))
            .contentShape(Capsule())
    }
}

extension SkipOfferButton {
    /// Plattformmaße: tvOS lebt von Distanz, iOS von Dynamic Type. Schrift aus den Schriftrollen (Zeilentitel, Meta).
    enum Metrics {
        static let font = TextRole.lineTitle.font
        static let badgeFont = TextRole.meta.font.weight(.bold)
        #if os(tvOS)
        static let ringSize: CGFloat = Spacing.s48
        static let horizontalPadding: CGFloat = Spacing.s32
        static let verticalPadding: CGFloat = Spacing.s16
        static let minimumHeight: CGFloat = Spacing.s80
        static let spacing: CGFloat = Spacing.s24
        #else
        static let ringSize: CGFloat = 30 // raster-ausnahme: Zählring passt zur Callout-Zeile
        static let horizontalPadding: CGFloat = Spacing.s16
        static let verticalPadding: CGFloat = Spacing.s8
        static let minimumHeight: CGFloat = ControlMetrics.phone.minTarget.height
        static let spacing: CGFloat = Spacing.s8
        #endif
    }
}
