import SwiftUI
import IPTVDesignSystem
import IPTVModels
import IPTVPlayback
import IPTVPlayerSession

/// Die Ebene des Knopfs „Überspringen“/„Nächste Folge“ (B-907, Plan 3.7).
///
/// **Geschwister der Wiedergabefläche in `PlayerScreenContent.body`** (als `overlayPreferenceValue`), nicht Teil von
/// `VLCPlayerControls`: Der Knopf bleibt bei ausgeblendeter VLC-Bedienung sichtbar (Deckkraft 0 + `disabled` trifft
/// nur die Bedienung) und wirkt für beide Engines gleich.
///
/// **Nie zusammen mit dem Overlay am natürlichen Ende:** Die Sitzung räumt das Angebot (`revokeSegmentWork`),
/// bevor sie `autoplayPrompt` setzt; nach „Abbrechen“ setzt sie nur den Knopf ohne Zählung und kein Overlay. Die
/// Prüfung unten ist nur der zweite Riegel.
extension PlayerScreenContent {
    @ViewBuilder
    func skipOfferLayer(metrics: PlayerControlsMetrics) -> some View {
        if let active = presentedCapsuleOffer {
            // Die Closure fängt die Sitzung ausdrücklich ein, nicht die Ansicht: Die Sitzung ist `@State` in
            // `PlayerScreen` und für die Lebensdauer der Kapsel dieselbe Referenz. Sie liest ausschließlich
            // Sitzung und gespeicherte Abdeckung, nie eine `let`-Eigenschaft dieser Ansicht und nicht `hasSkipOffer`.
            let session = session
            let storedCovered = $skipOfferSurfaceCovers
            GeometryReader { proxy in
                SkipOfferButton(
                    stage: SkipOfferStage(
                        ticket: active.ticket,
                        presentation: active.presentation,
                        isCovered: SkipOfferCoverage.resolve(reported: metrics.coversVideo, stored: skipOfferSurfaceCovers),
                        isPlaying: session.playbackState == .playing
                    ),
                    live: { Self.liveSkipOffer(session, route: .capsule, storedCovered: storedCovered.wrappedValue) },
                    focus: $skipOfferFocus,
                    controlsVisible: controlsVisible,
                    onSkip: { session.skipCurrentSegment($0) },
                    onCancelCountdown: { session.cancelCreditsCountdown($0) },
                    onPlayNext: { session.playNextEpisodeFromCredits($0) },
                    onResumeTitle: { session.acceptTitleResumeOffer($0) }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.horizontal, SkipOfferPlacement.horizontalInset(windowWidth: proxy.size.width))
                .padding(.bottom, bottomInset(containerMaxY: proxy.frame(in: .global).maxY, clusterTop: metrics.clusterTop))
            }
        }
    }

    /// Das aktuelle Angebot für den Kapselweg: entweder ein Abschnitts-Angebot (B-907, Serie) oder ein
    /// Film-Fortsetzangebot (B-908 P5e, Film — gegenseitig ausschließend). Liest `parentalControl.revision` und
    /// `catalogEpoch` mit, damit ein Sperr- oder Katalogwechsel das Film-Angebot synchron ausblendet (J12, KO-H3).
    private var presentedCapsuleOffer: (ticket: PlayerOfferTicket, presentation: SkipOfferPresentation)? {
        guard showsSkipOffer else { return nil }
        _ = (parentalControl.revision, parentalControl.catalogEpoch)
        #if DEBUG
        _ = observedDebugGate
        #endif
        return Self.currentPlayerOffer(session, route: .capsule)
    }

    /// Steht ein Angebot, das die Ebene trägt? Die Ansicht bleibt für die Dauer des Tickets bestehen, auch unter einer
    /// offenen Fläche, damit Zählung und Ansage nicht neu beginnen; ob sie frei sichtbar ist, sagt
    /// `rendersSkipOfferCapsule`.
    ///
    /// Die Sitzung räumt das Angebot auf jedem Weg, der die Ebene entfernt (Jugendschutz-Abdeckung, Overlay am Ende,
    /// neuer Abspielversuch), und vergibt Ticketnummern nie doppelt; die Kapsel kommt deshalb nie mit demselben Ticket
    /// wieder.
    var hasSkipOffer: Bool {
        presentedCapsuleOffer != nil
    }

    /// **Die eine Antwort auf „ist die Kapsel frei sichtbar?“** Das Zeichnen, das Flächen-Tor (die VLC-Fläche gibt den
    /// Fokus ab, solange die Kapsel steht, R0) und die Kommando-Politik der Wurzel lesen nur diese Eigenschaft; die
    /// Abdeckung (`skipOfferSurfaceCovers`) ist eingeschlossen.
    var rendersSkipOfferCapsule: Bool {
        SkipOfferVisibility.isFree(present: hasSkipOffer, surfaceOpen: skipOfferSurfaceCovers)
    }

    /// Nur tvOS gibt die Videofläche ab (R0); auf iOS bleibt alles wie vorher.
    var skipOfferYieldsVideoFocus: Bool {
        #if os(tvOS)
        rendersSkipOfferCapsule
        #else
        false
        #endif
    }

    /// Wo der Fokus in der Kapsel liegt (tvOS-Fokusregel, B-907). Ohne frei sichtbare Kapsel oder bei Fokus außerhalb:
    /// `.none`. Die Zählung entscheidet, ob die Kapsel einen oder zwei Knöpfe trägt.
    var capsuleFocus: SkipOfferCapsuleFocus {
        let countdown = session.presentedSkipOffer
            .flatMap { SkipOfferPresentation($0.offer) }?.showsCountdown ?? false
        return SkipOfferVisibility.capsuleFocus(
            isFree: rendersSkipOfferCapsule, focusInCapsule: skipOfferFocus != nil, showsCountdown: countdown
        )
    }

    /// Der Zustand dieses Moments aus der Sitzung — **die eine Fassung** für die Kapsel und den Systemweg. Die Route
    /// bestimmt, ob die Zählung entfällt (`SkipOfferRoute.presentation(for:)`).
    static func liveSkipOffer(
        _ session: PlayerSessionModel, route: SkipOfferRoute, storedCovered: Bool
    ) -> SkipOfferLive<PlayerOfferTicket>? {
        currentPlayerOffer(session, route: route).map { active in
            SkipOfferLive(
                ticket: active.ticket,
                presentation: active.presentation,
                isPlaying: session.playbackState == .playing,
                storedCovered: storedCovered
            )
        }
    }

    /// Das jeweils aktive Angebot der Sitzung (Abschnitt bei Serien oder Fortsetzangebot bei Filmen).
    static func currentPlayerOffer(
        _ session: PlayerSessionModel, route: SkipOfferRoute
    ) -> (ticket: PlayerOfferTicket, presentation: SkipOfferPresentation)? {
        if let presented = session.presentedSkipOffer,
           let presentation = route.presentation(for: presented.offer) {
            return (.skip(presented.ticket), presentation)
        }
        if let titleOffer = session.activeTitleResumeOffer {
            return (.titleResume(titleOffer.ticket), .resumeAt(seconds: titleOffer.displaySeconds))
        }
        return nil
    }

    /// Wo und wann der Knopf überhaupt erscheint. Live, zeitversetzt, Radio und Film liefern von der Sitzung aus
    /// ohnehin kein Angebot; die Fläche prüft nur, was sie selbst kennt.
    private var showsSkipOffer: Bool {
        skipOfferGate && skipOfferRoute == .capsule
    }

    /// Das Grundtor beider Wege: läuft ein Bild, ohne Abdeckung und ohne Ende-Fenster.
    private var skipOfferGate: Bool {
        guard case .playing = session.phase, !isCovered, session.autoplayPrompt == nil,
              session.engine != nil else { return false }
        return true
    }

    /// Apple TV mit AVKit: Systemaktion statt Kapsel (PR 4b). Überall sonst die Kapsel.
    private var skipOfferRoute: SkipOfferRoute {
        #if os(tvOS)
        let isTV = true
        #else
        let isTV = false
        #endif
        return .route(isTV: isTV, engineIsAVKit: session.engine is AVKitPlaybackEngine)
    }

    /// Das Angebot des Systemwegs; `nil` auf jedem anderen Weg und ohne Angebot.
    var systemSkipOffer: SkipOfferSystemOffer? {
        let route = skipOfferRoute
        _ = (parentalControl.revision, parentalControl.catalogEpoch)
        #if DEBUG
        _ = observedDebugGate
        #endif
        guard route == .systemActions, skipOfferGate,
              let active = Self.currentPlayerOffer(session, route: route) else { return nil }
        let session = session
        let storedCovered = $skipOfferSurfaceCovers
        return SkipOfferSystemOffer(
            ticket: active.ticket,
            presentation: active.presentation,
            isPlaying: session.playbackState == .playing,
            surfaceCovers: skipOfferSurfaceCovers,
            live: { Self.liveSkipOffer(session, route: .systemActions, storedCovered: storedCovered.wrappedValue) },
            onSkip: { session.skipCurrentSegment($0) },
            onPlayNext: { session.playNextEpisodeFromCredits($0) },
            onResumeTitle: { session.acceptTitleResumeOffer($0) }
        )
    }

    /// VLC mit sichtbarer Bedienung: über dem gemessenen unteren Bedienblock. Ausgeblendete Bedienung: unten.
    /// AVKit: über der Systemleiste, deren Höhe die App nicht messen kann (konservativer fester Wert).
    private func bottomInset(containerMaxY: CGFloat, clusterTop: CGFloat?) -> CGFloat {
        guard let engine = session.engine else { return SkipOfferPlacement.hiddenBottomInset }
        if engine is AVKitPlaybackEngine { return SkipOfferPlacement.systemBarBottomInset }
        guard controlsVisible else { return SkipOfferPlacement.hiddenBottomInset }
        return SkipOfferPlacement.inset(
            containerMaxY: containerMaxY, clusterTop: clusterTop, fallback: SkipOfferPlacement.controlsFallbackInset
        )
    }
}

#if os(tvOS)
extension SkipOfferRootDirection {
    /// Übersetzt das System-Kommando; unbekannte Richtungen (künftige Fälle) tun nichts.
    init?(_ direction: MoveCommandDirection) {
        switch direction {
        case .left: self = .left
        case .right: self = .right
        case .up: self = .up
        case .down: self = .down
        @unknown default: return nil
        }
    }
}
#endif

/// Abstände des Knopfs.
enum SkipOfferPlacement {
    /// Luft zwischen Knopf und Oberkante des Bedienblocks.
    static let gapAboveCluster: CGFloat = Spacing.s16

    #if os(tvOS)
    static func horizontalInset(windowWidth: CGFloat) -> CGFloat {
        PlayerChromeMetrics(windowWidth: windowWidth, isTV: true).margin
    }
    static let hiddenBottomInset: CGFloat = Spacing.s80
    /// Nur Rückfall, falls der Bedienblock noch nicht gemessen ist.
    static let controlsFallbackInset: CGFloat = 320 // raster-ausnahme: Rückfall ohne Messung
    static let systemBarBottomInset: CGFloat = Spacing.s80
    #else
    /// Rand der Bedienung (`PlayerChromeMetrics.margin`, R9-5): 20 unter 520 pt Breite, sonst 32. Die Kapsel steht
    /// auf der Randlinie des Bedienblocks; `windowWidth` ist dieselbe Breite, aus der `PhonePlayerOverlay` seinen Rand
    /// berechnet (Breite der Fläche, die beide füllen). Reine Funktion.
    static func horizontalInset(windowWidth: CGFloat) -> CGFloat {
        PlayerChromeMetrics(windowWidth: windowWidth).margin
    }
    static let hiddenBottomInset: CGFloat = Spacing.s24
    /// Nur Rückfall, falls der Bedienblock noch nicht gemessen ist.
    static let controlsFallbackInset: CGFloat = 180 // raster-ausnahme: Rückfall ohne Messung
    /// Über der Systemleiste von `AVPlayerViewController`: Ihre Höhe ist nicht ableitbar. Der Wert liegt bewusst
    /// über der gängigen Leiste (Zeitleiste, Zeiten, Tastenreihe), gerechnet ab Unterkante der Safe Area.
    static let systemBarBottomInset: CGFloat = 150 // raster-ausnahme: Höhe der AVKit-Systemleiste nicht ableitbar
    #endif

    /// Abstand von der Unterkante des Containers bis zum Knopf: bis über die gemessene Oberkante des Blocks plus
    /// Luft, mindestens der Abstand bei ausgeblendeter Bedienung. Ohne Messung gilt `fallback`. Reine Funktion.
    static func inset(containerMaxY: CGFloat, clusterTop: CGFloat?, fallback: CGFloat) -> CGFloat {
        guard let clusterTop, containerMaxY.isFinite, clusterTop.isFinite else { return fallback }
        return max(hiddenBottomInset, containerMaxY - clusterTop + gapAboveCluster)
    }
}

/// B-908 P5e: Beobachtet den Debug-Öffner des Lese-Tors für die Entwertung eines sichtbaren
/// Film-Angebots auch bei pausiertem Film; im Release-Build ein No-op.
struct TitleResumeGateObserver: ViewModifier {
    let onGateChange: @MainActor () -> Void
    #if DEBUG
    @AppStorage(TitleGroupingReadGate.debugKey) private var observedDebugGate: Bool?
    #endif

    func body(content: Content) -> some View {
        #if DEBUG
        content.onChange(of: observedDebugGate) { _, _ in onGateChange() }
        #else
        content
        #endif
    }
}

private struct PlayerUserSeekKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}

/// B-908 P5e: Meldung eines manuellen Spulens aus den VLC-Bedienelementen an die Sitzung (`noteUserSeek`),
/// damit ein sichtbares Film-Fortsetzangebot sofort verfällt.
extension EnvironmentValues {
    var onPlayerUserSeek: @MainActor () -> Void {
        get { self[PlayerUserSeekKey.self] }
        set { self[PlayerUserSeekKey.self] = newValue }
    }
}
