import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// Beschriftung des Abspielen-Knopfs (Film und Serie, iPhone und iPad).
///
/// Passt der Text in eine Zeile, steht er in einer Zeile. Sonst (Nutzerbefund 2026-11-14:
/// „Fortsetzen · 10…") teilt er sich am Trenner „ · " in eine Hauptzeile und eine kleinere Zusatzzeile
/// („Fortsetzen" / „noch 10 Min"). So wird nichts abgeschnitten, und die Zusatzzeile bleibt immer
/// zusammen — der alte Umbruch ließ einmal nur „Min" allein in der zweiten Zeile stehen (B-586). Die
/// Farbe kommt vom Knopfstil (`leinwandPrimary`), die Schriften aus den Schriftrollen (B-898 R5a).
struct CTAButtonLabel: View {
    let text: String

    /// Hauptteil und optionaler Zusatz, getrennt am ersten „ · ".
    static func parts(of text: String) -> (main: String, detail: String?) {
        guard let range = text.range(of: " · ") else { return (text, nil) }
        let detail = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        return (String(text[..<range.lowerBound]), detail.isEmpty ? nil : detail)
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let parts = Self.parts(of: text)
        if dynamicTypeSize.isAccessibilitySize {
            // Bedienungshilfe-Schrift (R5c): Die Beschriftung bricht am Trenner auf zwei Zeilen um, ohne Schrumpfen
            // und ohne Abschneiden; die Knopfreihe ist zwei Zeilen hoch (`StageTextMetrics.actionLineCount`). Der
            // Knopfstil schrumpft sonst bis 80 % und kürzt danach — die Einzeiler-Fassung galt dem Layout als
            // „passend" und wurde abgeschnitten.
            // Ohne Trenner („Von vorn beginnen“) bricht der Haupttext selbst auf die zwei Zeilen um (PR #758).
            stacked(parts, minimumScale: 1, mainLineLimit: parts.detail == nil ? DetailStageMetrics.actionLineCount(dynamicTypeSize) : 1)
        } else {
            ViewThatFits(in: .horizontal) {
                Label(text, systemImage: "play.fill")
                    .font(TextRole.lineTitle.font)
                    .lineLimit(1)
                    .designMeasured("cta.single")
                stacked(parts, minimumScale: TextRole.displayMinimumScaleFactor)
            }
        }
    }

    private func stacked(
        _ parts: (main: String, detail: String?), minimumScale: CGFloat, mainLineLimit: Int = 1
    ) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 0) {
                Text(parts.main)
                    .font(TextRole.lineTitle.font)
                    .lineLimit(mainLineLimit)
                    .minimumScaleFactor(minimumScale)
                    .designMeasured("cta.main")
                if let detail = parts.detail {
                    Text(detail)
                        .font(TextRole.meta.font.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(minimumScale)
                        .designMeasured("cta.detail")
                }
            }
        } icon: {
            Image(systemName: "play.fill")
                .font(TextRole.lineTitle.font)
        }
    }
}

#if !os(tvOS)
// Gemeinsame App-Bausteine der drei Detailköpfe auf iPhone und iPad (Film, Xtream-Serie, M3U-Serie;
// B-898 R5a): die Anbindung der Fenstermaße, der Abspielen-Knopf mit Startwahl und die Beschreibung im
// zweigeteilten Kopf. Der Kopf selbst ist `DetailStageView` im Paket.

extension DetailStageMetrics {
    /// Maße des Detailkopfs für ein gemessenes Fenster — **die eine Konstruktion für alle drei Screens.**
    /// `proxy` ist der `GeometryReader` des Screens (innerhalb der Sicherheitsränder); der obere
    /// Sicherheitsrand (Statusleiste plus Leiste) wird überzeichnet. Der Aufbau folgt der gespeicherten
    /// Wahl — aufgelöst über `ArtworkPresentation.style(raw:context:)`, mit „Automatisch“ nach der Fensterform des
    /// Fensters — und der Fensterbreite, nicht dem Gerät.
    static func forDetail(
        style: ArtworkPresentationStyle, proxy: GeometryProxy, dynamicTypeSize: DynamicTypeSize,
        content: DetailHeadContent, reservation: DetailHeadReservation
    ) -> DetailStageMetrics {
        DetailStageMetrics(
            arrangement: DetailStageMetrics.arrangement(for: style), viewport: proxy.size,
            topInset: proxy.safeAreaInsets.top, bottomInset: proxy.safeAreaInsets.bottom, dynamicTypeSize: dynamicTypeSize,
            reservesMetaRow: reservation.reservesMeta(hasMeta: content.meta.hasAny),
            reservesRatingRow: reservation.reservesRatings(hasRatings: !content.ratings.isEmpty)
        )
    }
}

// MARK: - Leisten und Pfeil über der dunklen Bühne

/// Liegt die Systemleiste einer Detailseite auf der dunklen Bühne? `nil` ohne Kopf (Fehlerseite). Als Meldung nach oben statt
/// als geteilter Zustand: Beim Wechsel vom Ladekopf zur geladenen Seite verschwindet der alte Kopf erst **nach** dem
/// Erscheinen des neuen und löschte sonst dessen Meldung (die Knöpfe der Serien standen deshalb schwarz auf dem Bild).
struct DetailBarOverStageKey: PreferenceKey {
    static let defaultValue: Bool? = nil
    static func reduce(value: inout Bool?, nextValue: () -> Bool?) { value = value ?? nextValue() }
}

extension View {
    /// Am `ScrollView` einer Detailseite: meldet Systemleiste und Statusleiste, solange sie über der dunklen Bühne liegen,
    /// und unterdrückt den oberen Kanteneffekt (B-467).
    func detailStageBars(_ metrics: DetailStageMetrics) -> some View { modifier(DetailStageBars(metrics: metrics)) }

    /// Am Detailkopf: der Pfeil „darunter geht es weiter“, wenn der Kopf das Fenster füllt (iPad quer).
    func detailScrollHint(_ metrics: DetailStageMetrics, hasContentBelow: Bool = true) -> some View {
        overlay {
            Color.clear
                .stageScrollHint(metrics.stage, hasContentBelow: hasContentBelow)
                .allowsHitTesting(false)
        }
    }
}

private struct DetailStageBars: ViewModifier {
    let metrics: DetailStageMetrics
    @State private var bars = Bars()
    /// Ein verdeckter Tab oder eine überdeckte Seite bleibt im Baum; nur die sichtbare darf die Uhr färben.
    @State private var isAppeared = false

    private struct Bars: Equatable {
        var navigation = true
        var status = true
    }

    func body(content: Content) -> some View {
        content
            .scrollEdgeEffectHidden(true, for: .top)
            .onScrollGeometryChange(for: Bars.self) { geometry in
                let offset = geometry.contentOffset.y
                return Bars(
                    navigation: offset < metrics.navigationBarSwitchOffset, status: metrics.isUnderStatusBar(scrollOffset: offset)
                )
            } action: { _, new in
                bars = new
            }
            .onAppear { isAppeared = true }
            .onDisappear { isAppeared = false }
            .preference(key: DetailBarOverStageKey.self, value: bars.navigation)
            .preference(key: StageUnderStatusBarKey.self, value: isAppeared && bars.status)
    }
}

/// Die Navigationsleiste der Seite folgt der Meldung ihres Kopfes (`detailNavigationBar()`).
struct DetailNavigationBarFollowingStage: ViewModifier {
    @State private var isOverStage: Bool?

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(DetailBarOverStageKey.self) { isOverStage = $0 }
            .detailNavigationBar(isOverImage: isOverStage)
    }
}

// MARK: - Abspielen-Knopf

/// **Der Abspielen-Knopf der Detailköpfe** (Film und Serie): flaches Amber (`leinwandPrimary`) in der
/// Höhe, die der Kopf reserviert (`DetailStageMetrics.controls`), über die Breite der Knopfreihe.
/// Gedeckt-inaktiv, solange `isEnabled` falsch ist (Film: bis der Fortschritt aufgelöst ist — sonst
/// ginge „Neu beginnen" verloren). Mit gespeichertem Fortschritt fragt der Knopf vor dem Start
/// (`playbackStartConfirmation`).
///
/// VoiceOver spricht den vollen Satz (`accessibilityLabel`, MIT Restzeit), auch wenn die sichtbare
/// Beschriftung sie bei den größten Schriftgrößen weglässt.
struct DetailPlayButton: View {
    let title: String
    var accessibilityLabel: String?
    let hint: LocalizedStringKey
    var disabledHint: LocalizedStringKey?
    let isEnabled: Bool
    let requiresStartChoice: Bool
    let controls: ControlMetrics
    let onPlay: (PlaybackResumePolicy) -> Void
    /// Der Stand von jetzt, den der Dialog beim Öffnen festhält (B-908 P4b); Vorgabe `nil` (Serie, Startseite).
    var offerNow: () -> DetailStartOffer? = { nil }
    /// Antwort mit dem beim Öffnen festgehaltenen Stand; ohne sie gilt `onPlay`.
    var onPlayOffered: ((PlaybackResumePolicy, DetailStartOffer?) -> Void)?
    /// Die Bindung des Dialogs an die Seite (B-908 P5d-3a, F2/N1): Der Dialog hält das Angebot dieses Knopfes beim Öffnen
    /// fest, schließt bei einem geänderten Angebot und antwortet nur, wenn das Festgehaltene dem Angebot **von jetzt**
    /// (jetziges Ziel des Knopfes) noch gleicht. Vorgabe `nil`: wörtlich der bisherige Weg (Film, Startseite, Serien heute).
    var startChoice: StartChoiceBinding?

    @State private var isShowingStartChoice = false
    @State private var offered: DetailStartOffer?
    @State private var choiceGate = StartChoiceGate()
    @Environment(\.startChoiceProbe) private var choiceProbe

    var body: some View {
        // Die Kennung der Öffnung wird beim Aufbau der Antwortaktionen erfasst: Eine Aktion einer alten
        // Darstellung trägt die Kennung ihrer Öffnung und verbraucht nie eine neuere.
        let opening = choiceGate.active?.id
        // swiftlint:disable:next redundant_discardable_let
        let _ = reportToProbe(opening: opening)
        Button(action: start) {
            CTAButtonLabel(text: title).frame(maxWidth: .infinity)
        }
        .buttonStyle(.leinwandPrimary(controls: controls))
        .disabled(!isEnabled)
        .accessibilityLabel(Text(accessibilityLabel ?? title))
        .accessibilityHint(Text(isEnabled ? hint : (disabledHint ?? hint)))
        .playbackStartConfirmation(
            isPresented: presentation(opening: opening),
            onContinue: { answer(.automatic, opening: opening) },
            onRestart: { answer(.fromStart, opening: opening) }
        )
        .onChange(of: startChoice?.now()) {
            // Die Entwertung gilt der Öffnung dieser Darstellung und liest das Angebot live.
            if choiceGate.invalidate(opening: opening, now: startChoice?.now()) { isShowingStartChoice = false }
        }
    }

    private func answer(_ policy: PlaybackResumePolicy, opening: Int?) {
        if let startChoice {
            // Das Angebot dieses Knopfes wird bei der Antwort neu bestimmt (N1): ein reiner Zielwechsel vor dem
            // `onChange` macht das Festgehaltene ungültig.
            guard let answer = choiceGate.answer(policy: policy, opening: opening, now: startChoice.now()) else { return }
            isShowingStartChoice = false // erst verbraucht, dann geschlossen: genau einmal
            guard answer.isCurrent else { return }
            startChoice.answer(answer.policy, answer.held)
            return
        }
        if let onPlayOffered { onPlayOffered(policy, offered) } else { onPlay(policy) }
    }

    private func start() {
        if let startChoice {
            switch choiceGate.tap(requiresChoice: requiresStartChoice, now: startChoice.now()) {
            case .start: onPlay(.automatic)
            case .showChoice: isShowingStartChoice = true
            case .ignore: break
            }
            return
        }
        if requiresStartChoice {
            offered = offerNow()
            isShowingStartChoice = true
        } else {
            onPlay(.automatic)
        }
    }

    /// Die Darstellung des Dialogs. Ohne Bindung wörtlich der gemeinsame Schalter. Mit Bindung schreibt das Schließen
    /// (`false`) **sofort und synchron** über die Kennung der eigenen Öffnung: erst das Gate (`close`), dann — nur wenn diese
    /// Öffnung noch die aktive war — der Schalter. Ein Schließbefehl einer alten Öffnung ändert weder Gate noch Darstellung
    /// einer neueren.
    private func presentation(opening: Int?) -> Binding<Bool> {
        guard startChoice != nil else { return $isShowingStartChoice }
        return Binding(
            get: { isShowingStartChoice },
            set: { shown in
                if shown {
                    isShowingStartChoice = true
                } else if choiceGate.close(opening: opening) {
                    isShowingStartChoice = false
                }
            }
        )
    }

    /// Prüfnaht (nur Tests): meldet Tipp-Weg, den echten Antwort-Weg des Dialogs, „ist offen“ und die Ansage.
    private func reportToProbe(opening: Int?) {
        choiceProbe?.observe(
            StartChoiceProbe.Frame(
                place: .playButton, announcement: accessibilityLabel ?? title, requiresChoice: requiresStartChoice,
                tap: start, answer: { answer($0, opening: opening) }, cancel: { presentation(opening: opening).wrappedValue = false },
                isOpen: { isShowingStartChoice }
            )
        )
    }
}

// MARK: - Beschreibung

/// **Beschreibung unter dem Kopf** (Film, Xtream-Serie, M3U-Serie; B-898 R5b): höchstens vier Zeilen in der
/// Schriftrolle Beschreibung, höchstens 640 pt breit (Lesebreite), „mehr" nur bei echtem Überlauf
/// (`ExpandableText`). Sie steht **immer unter dem Kopf**, auch beim zweigeteilten iPad-Kopf (Nutzerentscheid
/// 2026-11-23); neben dem Plakat stehen nur Titelblock, Wertung und Knopfreihe.
struct DetailPlotText: View {
    let plot: String?
    let metrics: DetailStageMetrics
    let isExpanded: Bool
    let onExpand: () -> Void

    var body: some View {
        if let plot = plot?.trimmingCharacters(in: .whitespacesAndNewlines), !plot.isEmpty {
            ExpandableText(
                text: plot,
                lineLimit: ExpandableTextRule.descriptionLineLimit,
                isExpanded: isExpanded,
                font: TextRole.description.font,
                maxWidth: metrics.grid.readableTextWidth,
                onToggle: onExpand
            )
        }
    }
}
#endif
