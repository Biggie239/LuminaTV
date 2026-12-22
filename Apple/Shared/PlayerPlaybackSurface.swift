import AVKit
import IPTVPlayerSession
import SwiftUI
import IPTVDesignSystem
import IPTVModels
import IPTVPlayback
import IPTVSync
import IPTVDownloads

/// Rein visuelle Wiedergabefläche. Engine-Lifecycle, Resume und Persistenz bleiben beim Screen.
struct PlayerPlaybackSurface: View {
    let engine: any PlaybackEngine
    let item: PlayableItem
    let source: SourceSnapshot?
    /// B-604: reine Weitergabe in die PiP-Session (AVKit-Pfad).
    let autoplayQueue: EpisodeAutoplayQueue?
    /// B-658: reine Durchreiche des aktuellen Besitzers an die AVKit-/PiP-Sitzung.
    let downloadLease: DownloadLeaseHandle?
    let holder: PiPPlaybackHolder
    let existingController: AVPlayerViewController?
    let playbackState: PlaybackState
    /// B-533④ Task 2: Poster/Kategorie/Kurzbeschreibung fürs künftige tvOS-Overlay (Task 3) — nur
    /// an `VLCPlayerControls` durchgereicht, dort noch ungenutzt. AVKit hat native Controls (B-483)
    /// und braucht den Kontext nicht.
    let context: PlayerOverlayContext?
    /// Live-Kontext für Sendername und EPG im iOS-Overlay. Die Kanalwechsel-Bedienung ist in V1
    /// bewusst entfernt und als V2-Feature geplant; der Kontext bleibt deshalb rein lesend.
    let zapController: PlayerZapController?
    /// Eine bereits geladene Gruppen-Session ist die einzige Wahrheit für Zap-Bedienung.
    let canZap: Bool
    /// B-529: durchgereicht an `VLCPlayerControls` — Root-Play/Pause setzt darüber
    /// den Auto-Hide-Timer synchron zurück.
    let controlsInteractionRevision: Int
    /// Die Kapsel „Überspringen“/„Nächste Folge“ wird gezeichnet: Die VLC-Fläche ist dann kein Fokusziel (tvOS-Fokusregel
    /// R0), sonst landet „Hoch“ vom Knopf auf der Fläche, von der man nicht zurückkommt.
    var videoSurfaceYieldsFocus = false
    /// B-907 PR 4b: Das Angebot des Systemwegs (Apple TV mit AVKit); `nil` auf jedem anderen Weg und ohne Angebot.
    var systemSkipOffer: SkipOfferSystemOffer?
    /// B-582: Spul-Anforderung der Screen-Wurzel bei ausgeblendeten Controls — reine Weitergabe,
    /// unbedingt deklariert wie die übrigen tvOS-Nutzlasten.
    let pendingSeekRequest: PlayerSeekRequest?
    @Binding var controlsVisible: Bool
    @Binding var isPiPActive: Bool
    /// B-908 P5e: Synchroner PiP-Rückruf an die Sitzung im selben Zug wie der Delegate-Aufruf.
    var onPiPChange: @MainActor (Bool) -> Void = { _ in }
    @Binding var videoGravity: VideoGravity
    /// Doppeltipp: nur Einpassen ↔ Füllen.
    let onFitFillToggle: () -> Void
    let onTogglePlayback: () -> Void
    /// B-891 PR 4: „von vorn" — `nil` ohne Angebot/Archiv bzw. ohne Gate; reine Weitergabe.
    let archiveControls: ArchiveControlsState?
    let archiveActions: ArchiveControlActions?
    /// tvOS: Ein Klick auf das ausgeblendete Video bringt die VLC-Controls wieder zurück.
    /// Die Geste liegt direkt auf der Videofläche, damit kein SwiftUI-Vollbild-Layer das VLC-Bild
    /// verdecken kann.
    let onShowControls: () -> Void
    let onRetry: () -> Void
    let onDismiss: () -> Void
    /// B-505: entschlossener Wisch nach unten schließt den Player (iOS/iPadOS).
    let onSwipeDismiss: () -> Void
    /// B-562: Seitwärts-Zap auf der Videofläche. `nil` ohne Gruppen-Kontext.
    let onZap: ((PlayerZapSwipeDecision.Direction) -> Void)?
    /// B-562: B-603 darf während einer versteckten Zap-Folge nicht automatisch einblenden.
    let suppressLoadingAutoReveal: Bool
    /// tvOS: nicht fokussierbares Zapp-Banner während einer versteckten Folge.
    let showsTransientZapBanner: Bool
    let onSelectChannel: ((Int) async -> Bool)?
    let onCancelChannelSelection: (() -> Void)?
    /// Nur halb offen teilt Bild und Steuerung. Zu und ganz offen bleiben der normale Stapel:
    /// beim Zuklappen zieht das System das Fenster auf den anderen Schirm, und die geteilte
    /// Anordnung lässt das Bild dort liegen, wo man es nicht mehr sieht.
    #if os(iOS)
    @State private var duoHingePose: DuoHingePose?
    #endif

    /// **Die eine Bedingung, ob ein Seitwärts-Wisch überhaupt zappen darf** — bewusst an genau
    /// einer Stelle. Die Videofläche und die Bedienebene haben sie bis B-717 in
    /// zwei verschiedenen Schreibweisen getragen; zwei getrennt gepflegte Fassungen derselben
    /// Aussage sind die nächste Fundquelle. `onZap` ist seit B-718 nur gesetzt, wenn der Schalter
    /// an und die Gruppen-Session bereit ist — `canZap` ist darin schon enthalten und steht hier
    /// nur, damit die Aussage ohne Kenntnis der Aufrufstelle lesbar bleibt.
    private var allowsSurfaceZap: Bool { canZap && onZap != nil }

    var body: some View {
        Group {
            if let avEngine = engine as? AVKitPlaybackEngine {
                avkitSurface(avEngine)
            } else {
                vlcSurface
            }
        }
        // B-815: Identität an die laufende Engine binden — Size-Class-/Pose-Wechsel dürfen die
        // Representable-Hierarchie nicht neu aufbauen und so Drawable oder AVPlayerViewController
        // unnötig zerstören. Engine-Wechsel (Zap, Retry) bekommen bewusst eine neue Identität.
        .id(Self.stableSurfaceID(for: engine))
    }

    /// Stabile Surface-ID für SwiftUI — testbar, ohne UIViewRepresentable anzufassen.
    static func stableSurfaceID(for engine: any PlaybackEngine) -> ObjectIdentifier {
        ObjectIdentifier(engine as AnyObject)
    }

    @ViewBuilder
    private var vlcSurface: some View {
        if let vlcEngine = engine as? VLCPlaybackEngine {
            vlcEngineLayout(vlcEngine)
        } else {
            unavailablePlayerView
        }
    }

    /// B-815 P2: `ArrangementView` nur bei halb offenem Duo. Zu und ganz offen nutzen denselben
    /// Stapel wie das normale iPhone — sonst liegt das Bild nach dem Zuklappen auf dem Schirm,
    /// den man nicht mehr sieht. Auf dem iPad rückt dieselbe Anordnung die Steuerung in die
    /// Bildmitte. tvOS und iOS vor 27.1 bleiben beim Stapel. AVKit bleibt System-Chrome.
    @ViewBuilder
    private func vlcEngineLayout(_ vlcEngine: VLCPlaybackEngine) -> some View {
        #if os(iOS)
        // Sonde NEBEN dem Wechsel: als Modifier am Zweig baute „halb offen“ sie neu, sie meldete
        // „unbekannt“, und die Anordnung sprang mehrmals pro Sekunde zurück.
        ZStack {
            duoHingeProbe
            if #available(iOS 27.1, *), usesDuoSplit {
                duoFoldLayout(vlcEngine)
            } else {
                classicStackedLayout(vlcEngine)
            }
        }
        .onChange(of: duoHingePose) { _, pose in
            // Maske am neuen Schirm neu anbieten; die alte stammt oft noch vom Außen-Display.
            AppOrientationLock.refreshOrientationMaskForTraitChange()
            AppOrientationLock.playerFoldChanged(isFoldActive: pose == .partial)
        }
        #else
        classicStackedLayout(vlcEngine)
        #endif
    }

    #if os(iOS)
    /// Geteilte Anordnung nur, wenn das Scharnier wirklich halb offen ist. Solange die Lage
    /// noch fehlt, bleibt der Stapel — ein Zuklappen darf nicht erst als Falte durchgehen.
    private var usesDuoSplit: Bool {
        // Kein eigener iPad-Ausschluss mehr (B-818): `currentWindowIsDuo` verlangt selbst ein
        // iPhone-Fenster (`isDuoDevice`).
        guard #available(iOS 27.1, *),
              AppOrientationLock.currentWindowIsDuo() else { return false }
        return duoHingePose == .partial
    }

    @ViewBuilder
    private var duoHingeProbe: some View {
        if #available(iOS 27.1, *),
           AppOrientationLock.currentWindowIsDuo() {
            DuoHingeProbe { pose in
                if duoHingePose != pose {
                    duoHingePose = pose
                }
            }
            .frame(width: 1, height: 1) // raster-ausnahme: unsichtbarer Faltsensor (Duo), kein Abstand
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
    #endif

    #if os(iOS)
    @available(iOS 27.1, *)
    private func duoFoldLayout(_ vlcEngine: VLCPlaybackEngine) -> some View {
        DuoPlayerArrangement(controlsVisible: controlsVisible) {
            vlcControls(vlcEngine)
        } video: {
            ZStack {
                vlcVideoLayer(vlcEngine)
                radioSurface
                // B-470 / B-562 / B-717: Gesten bleiben auf der Bildfläche. Die Controls
                // fangen denselben Zap, solange sie darüberliegen.
                baseGestureCatcher
                    .playerSurfaceGesture(
                        allowsZap: allowsSurfaceZap,
                        onDecision: handleSurfaceGesture
                    )
            }
        }
    }

    #endif

    private func classicStackedLayout(_ vlcEngine: VLCPlaybackEngine) -> some View {
        ZStack(alignment: .bottom) {
            vlcVideoLayer(vlcEngine)
            radioSurface
            #if os(iOS)
            baseGestureCatcher
                .playerSurfaceGesture(
                    allowsZap: allowsSurfaceZap,
                    onDecision: handleSurfaceGesture
                )
                .ignoresSafeArea()
            #endif
            vlcControls(vlcEngine)
                .opacity(controlsVisible ? 1 : 0)
                .accessibilityHidden(!controlsVisible)
                // B-551: Ein ausgeblendetes Control darf nicht im Fokus bleiben und seinen letzten
                // Klick-Handler ausführen. Die native VLC-Zeichenfläche übernimmt dann die Remote-
                // Eingabe, ohne eine SwiftUI-Fläche über dem Video zu erzeugen.
                .allowsHitTesting(controlsVisible)
                .disabled(!controlsVisible)
            #if os(tvOS)
            transientZapBanner
            #endif
        }
    }

    /// B-893 Teil 3: Radiosender liefern kein Bild — diese Fläche liegt zwischen Videoebene und
    /// Gesten bzw. Bedienung, in beiden Anordnungen (klassisch und Duo-Falte). Nur bei Radio
    /// entsteht überhaupt eine Ansicht. Rein dekorativ, ohne Treffer und für VoiceOver versteckt.
    @ViewBuilder
    private var radioSurface: some View {
        if item.isRadio {
            RadioPlaybackSurface(title: item.title, logoURL: item.logoURL)
        }
    }

    private func vlcVideoLayer(_ vlcEngine: VLCPlaybackEngine) -> some View {
        VLCVideoSurface(
            engine: vlcEngine,
            isRemoteInputActive: !controlsVisible && !videoSurfaceYieldsFocus,
            onRemoteSelect: onShowControls
        )
        #if os(tvOS)
        .takingRemoteFocus()
        #endif
        .ignoresSafeArea()
    }

    private func vlcControls(_ vlcEngine: VLCPlaybackEngine) -> some View {
        VLCPlayerControls(
            engine: vlcEngine,
            item: item,
            playbackState: playbackState,
            controlsVisible: $controlsVisible,
            gravity: $videoGravity,
            context: context,
            zapController: zapController,
            canZap: canZap,
            controlsInteractionRevision: controlsInteractionRevision,
            pendingSeekRequest: pendingSeekRequest, onTogglePlayback: onTogglePlayback,
            archiveControls: archiveControls, archiveActions: archiveActions,
            // B-533⑤ Task 1: derselbe Dismiss-Callback wie `unavailablePlayerView` unten —
            // das 11a-Overlay (`PhonePlayerOverlay`) zeichnet jetzt den X-Button, kein
            // neuer Schließen-Weg.
            onDismiss: onDismiss,
            suppressLoadingAutoReveal: suppressLoadingAutoReveal,
            onSelectChannel: onSelectChannel,
            onCancelChannelSelection: onCancelChannelSelection,
            allowsSurfaceZap: allowsSurfaceZap,
            onSurfaceGesture: handleSurfaceGesture
        )
    }

    #if os(tvOS)
    /// Zapp-Rückmeldung bei versteckten Bedienelementen — bewusst ein Geschwister der Controls,
    /// nicht ihr Kind: Der Controls-Baum steht in genau dieser Lage auf Deckkraft 0, das Banner
    /// wäre dort unsichtbar. Sichtbare Controls zeigen stattdessen ihr eigenes Live-Banner.
    @ViewBuilder
    private var transientZapBanner: some View {
        if showsTransientZapBanner,
           !controlsVisible,
           item.kind == .live,
           let zapController,
           let channel = zapController.currentChannel,
           let position = zapController.position {
            PlayerZapBanner(
                channelName: channel.name,
                logoURL: channel.logoURL,
                epgIcon: channel.epgIconKey,
                position: position,
                previousChannelName: zapController.previousChannel?.name,
                nextChannelName: zapController.nextChannel?.name,
                nowNext: zapController.currentNowNext,
                isEmbeddedInControls: false,
                showsNavigationHints: true
            )
            .allowsHitTesting(false)
        }
    }
    #endif

    #if os(iOS)
    private var baseGestureCatcher: some View {
        Color.clear
            .contentShape(.rect)
            .onTapGesture(count: 2) {
                onFitFillToggle()
            }
            .onTapGesture(count: 1) {
                withAnimation(.easeInOut(duration: 0.2)) { controlsVisible.toggle() }
            }
            .accessibilityAction(named: Text("Einpassen oder Füllen")) {
                onFitFillToggle()
            }
            .modifier(ZapAccessibilityActions(
                enabled: allowsSurfaceZap,
                onPrevious: { onZap?(.previous) },
                onNext: { onZap?(.next) }
            ))
            .accessibilityLabel(Text("Steuerung ein- oder ausblenden"))
            .accessibilityHint(Text("Doppeltippen wechselt Einpassen und Füllen"))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    #endif

    private var unavailablePlayerView: some View {
        PlayerPlaybackErrorView(
            message: String(localized: "Kein passender Player für diesen Stream verfügbar."),
            onRetry: onRetry,
            onDismiss: onDismiss
        )
    }
}

/// VLC- und Lade-/Fehler-Pfade: Top-Bar mit Titel und Schließen.
/// AVKit: keine eigene Chrome (B-483) — System-Player reicht; Fit/Fill per Doppeltipp.
///
/// **Leinwand (B-898 R9-5, Plan 4.2):** derselbe Schließen-Knopf (Glaskreis 44, Apple TV 64) an derselben Stelle wie in
/// der Bedienung (Rand und Oberkante aus `PlayerChromeMetrics`, gemessene Breite), der Titel in „Meta“ linksbündig neben
/// dem Knopf statt mittig. Titel und Knopf stehen auf Schwarz (Laden, verdrängt, Wartekarte) ohne Abdunklung; der Titel
/// ist Text primär (nie über Deckkraft gedimmt).
struct PlayerTopBar: View {
    let title: String
    let onDismiss: () -> Void

    /// Gemessene Breite der Fläche: Rand 20 unter 520 pt, sonst 32 (Apple TV 80), wie die Bedienung.
    @State private var width: CGFloat = 0

    private var chrome: PlayerChromeMetrics {
        #if os(tvOS)
        PlayerChromeMetrics(windowWidth: width, isTV: true)
        #else
        PlayerChromeMetrics(windowWidth: width)
        #endif
    }

    var body: some View {
        VStack {
            HStack(spacing: chrome.headerButtonGap) {
                GlassEffectContainer(spacing: chrome.headerButtonGap) {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(Self.glyphFont)
                            #if os(iOS)
                            .dynamicTypeSize(.large)
                            #endif
                            .frame(width: chrome.headerButtonDiameter, height: chrome.headerButtonDiameter)
                    }
                    .buttonStyle(.iptvGlass)
                    .foregroundStyle(PlayerChromePalette.glyph)
                    .iptvGlassCircle(interactive: true)
                    .accessibilityLabel(Text("Schließen"))
                    .designMeasured("player.close")
                }
                Text(title)
                    .font(TextRole.meta.font)
                    .foregroundStyle(PlayerChromePalette.textPrimary)
                    .lineLimit(1)
                    .designMeasured("player.topTitle")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, chrome.margin)
            .padding(.top, chrome.verticalEdge)
            .background { GeometryReader { Color.clear.preference(key: PlayerTopBarBottomKey.self, value: $0.size.height) } }
            Spacer()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// Symbolschrift des Knopfs wie `PlayerGlyph.header` (iPhone, iPad: fester Textstil, im Kreis); auf dem Apple TV die
    /// Rolle „Zeilentitel“.
    private static var glyphFont: Font {
        #if os(tvOS)
        TextRole.lineTitle.font
        #else
        .system(.body, weight: .semibold)
        #endif
    }
}

#if os(iOS)
/// B-815: Sichtbarkeit der Player-Controls im `ArrangementView`. Die Controls sind dort
/// bewusst die Primärfläche, das Bild die Sekundärfläche (siehe `DuoPlayerArrangement`).
/// Entscheidend ist allein das Falt-Signal, nicht der Z-Index der Anordnung.
enum ArrangementControlsVisibility {
    /// Auto-Hide nur ohne Falte. Im Partial Fold bleiben die Controls sichtbar,
    /// sonst ist die untere Hälfte leer (Geräteabnahme 2026-09-21).
    static func showsControls(controlsVisible: Bool, foldActive: Bool) -> Bool {
        if foldActive { return true }
        return controlsVisible
    }
}

/// Lage des Scharniers, wenn das System sie nennt. Zu und ganz offen sind keine Falte,
/// auch wenn die Fläche beim Zuklappen kurz halb so breit ist oder eine Division meldet.
enum DuoHingePose: Equatable {
    case closed
    case partial
    case fullyOpen
}

/// Falt-Signal für den Player. Kennt das System die Scharnierlage, gilt die: nur halb offen
/// ist eine Falte. Sonst zuerst die Division, die das System meldet. Meldet es keine,
/// zählt nur ein Scharnier: eine Achse etwa halb, die andere fast voll. Ein allgemein
/// kleinerer Slot ist keine Falte.
enum DuoFoldSignal {
    static func isActive(
        divisionReported: Bool,
        slot: CGSize,
        outer: CGSize,
        pose: DuoHingePose? = nil
    ) -> Bool {
        switch pose {
        case .partial:
            return true
        case .closed, .fullyOpen:
            return false
        case nil:
            if divisionReported { return true }
            return isHingeSplit(slot: slot, outer: outer)
        }
    }

    /// Buch-Falte, nicht „irgendetwas unter 65 %“. Die kurze Achse liegt bei der Hälfte,
    /// die lange bleibt die volle Player-Kante.
    static func isHingeSplit(slot: CGSize, outer: CGSize) -> Bool {
        guard outer.width > 1, outer.height > 1, slot.width > 1, slot.height > 1 else { return false }
        let width = slot.width / outer.width
        let height = slot.height / outer.height
        let short = min(width, height)
        let long = max(width, height)
        return short >= 0.40 && short <= 0.60 && long >= 0.90
    }
}

/// B-815 P2: Controls sind die Primärfläche, das Bild die Sekundärfläche. Mit dem Bild als
/// Primärfläche lag es auf dem Duo über den Controls und im Partial Fold unten; so liegen die
/// Controls ohne Falte über dem Bild und in der Falte unten bzw. trailing.
/// Eine gemeldete Division oder ein Scharnier-Slot hält die Controls sichtbar
/// und nimmt die Querformat-Zwangsdrehung zurück.
@available(iOS 27.1, *)
private struct DuoPlayerArrangement<Controls: View, Video: View>: View {
    let controlsVisible: Bool
    @ViewBuilder var controls: () -> Controls
    @ViewBuilder var video: () -> Video
    @State private var foldActive = false
    @State private var hingePose: DuoHingePose?

    var body: some View {
        GeometryReader { outer in
            let outerSize = outer.size
            let pose = hingePose
            ArrangementView {
                PlayerArrangementControlsChrome(
                    controlsVisible: controlsVisible,
                    foldActive: foldActive
                ) {
                    controls()
                }
                .onGeometryChange(for: Bool.self) { slot in
                    let divisionReported = slot.reservedRegions(kind: .division)
                        .contains { $0.isActive }
                    return DuoFoldSignal.isActive(
                        divisionReported: divisionReported,
                        slot: slot.size,
                        outer: outerSize,
                        pose: pose
                    )
                } action: { _, folded in
                    foldActive = folded
                    AppOrientationLock.playerFoldChanged(isFoldActive: folded)
                }
            } secondary: {
                video()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
            .arrangementViewStyle(.overlay)
        }
        .onHingeChange { _, context in
            let pose = DuoHingePose(context.hinge?.status)
            hingePose = pose
            guard let pose else { return }
            let folded = pose == .partial
            foldActive = folded
            AppOrientationLock.playerFoldChanged(isFoldActive: folded)
        }
        .ignoresSafeArea()
    }
}

@available(iOS 27.1, *)
private struct DuoHingeProbe: UIViewRepresentable {
    var onPose: (DuoHingePose?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPose: onPose)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        let interaction = UIHingeInteraction { _, update in
            let pose = update.hinge.flatMap { DuoHingePose($0.status) }
            context.coordinator.onPose(pose)
        }
        view.addInteraction(interaction)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onPose = onPose
    }

    final class Coordinator {
        var onPose: (DuoHingePose?) -> Void
        init(onPose: @escaping (DuoHingePose?) -> Void) {
            self.onPose = onPose
        }
    }
}

@available(iOS 27.1, *)
private extension DuoHingePose {
    init?(_ status: UIHinge.Status) {
        switch status {
        case .closed:
            self = .closed
        case .partiallyOpen:
            self = .partial
        case .fullyOpen:
            self = .fullyOpen
        case .unknown:
            return nil
        @unknown default:
            return nil
        }
    }

    init?(_ status: DeviceHinge.Status?) {
        guard let status else { return nil }
        if status == .closed {
            self = .closed
        } else if status == .partiallyOpen {
            self = .partial
        } else if status == .fullyOpen {
            self = .fullyOpen
        } else {
            return nil
        }
    }
}

/// B-815 P2: Controls im `ArrangementView`. Primärfläche, damit sie ohne Falte über dem Bild
/// liegen. Bei aktiver Falte deckt ein schwarzer Grund die eigene Region.
@available(iOS 27.1, *)
private struct PlayerArrangementControlsChrome<Content: View>: View {
    let controlsVisible: Bool
    let foldActive: Bool
    @ViewBuilder var content: () -> Content

    private var shown: Bool {
        ArrangementControlsVisibility.showsControls(
            controlsVisible: controlsVisible,
            foldActive: foldActive
        )
    }

    var body: some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if foldActive {
                    Color.black
                }
            }
            .opacity(shown ? 1 : 0)
            .accessibilityHidden(!shown)
            .allowsHitTesting(shown)
            .disabled(!shown)
    }
}
#endif

// Ausgelagert aus dem Typrumpf (SwiftLint `type_body_length`, B-891 PR 4) — unverändert.
extension PlayerPlaybackSurface {
    private func handleSurfaceGesture(_ decision: PlayerSurfaceGestureDecision) {
        switch decision {
        case .dismiss:
            onSwipeDismiss()
        case .zap(let direction):
            onZap?(direction)
        case .none:
            break
        }
    }
}
