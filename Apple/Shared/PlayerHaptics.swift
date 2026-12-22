import SwiftUI
import IPTVModels
import IPTVPlayerSession

// B-898 R9-6 (N9): Genau zwei Haptik-Stellen im Player, nur auf dem iPhone.
//
//  1. Ein bestätigter Live-Senderwechsel (leichter Tick).
//  2. Das Erscheinen von „Nächste Folge“ (Kapsel im Abspann oder Countdown am Ende). Keiner bei „Überspringen“.
//
// **Lesend gegenüber der Sitzung.** Die Haptik hängt an Werten, die die Sitzung und die Wurzel ohnehin liefern, und
// schreibt dort nichts. Einen eigenen Zustand hat nur der Modifier (`PlayerHapticEngine`, siehe unten): das gemerkte
// Ziel eines bestätigten Zaps, solange das Jugendschutz-Tor das Ziel noch prüft. „Haptik aus“ in den
// Systemeinstellungen respektiert das System selbst. Auf dem iPad gibt es keinen Vibrationsmotor: Der Modifier hängt
// dort ebenfalls, bleibt aber ohne Wirkung (Nutzerentscheid 2026-12-04, kein Sonderweg).

/// Der Zustand, den die Entscheidung vergleicht. Reiner Wert ohne Bindung an die Hauptakteur-Isolation.
struct PlayerHapticState: Equatable, Sendable {
    /// Kennung des laufenden Inhalts (`PlayerSessionModel.currentItem.streamID`).
    var streamID: String
    /// Ist der laufende Inhalt ein Live-Sender? Ein Folgenwechsel ist es nie.
    var isLive: Bool
    /// „Nächste Folge“ ist tatsächlich sichtbar: die Kapsel frei sichtbar oder der Countdown, jeweils nicht hinter
    /// einer offenen Fläche (`PlayerHapticDecision.nextEpisodeVisible`).
    var nextEpisodeVisible: Bool
    /// Hinter dem Jugendschutz-Tor (Abdeckung). Nach einem Senderwechsel prüft das Tor das neue Ziel und deckt den
    /// Player bis zum Urteil ab (`ParentalTargetGate`, `.lookup`).
    var isCovered: Bool
    /// Bild-in-Bild läuft: Der Player ist nicht auf dem Bildschirm.
    var isPiPActive: Bool
    /// Die Szene ist im Vordergrund.
    var isForeground: Bool

    /// Nur ein sichtbarer, nicht abgedeckter Player im Vordergrund darf ticken.
    var allowsHaptics: Bool { !isCovered && !isPiPActive && isForeground }
}

/// Die zwei Arten von Tick. Die Art entscheidet nicht über das Gefühl (beide leicht), sondern macht die Entscheidung
/// prüfbar.
enum PlayerHapticKind: Equatable, Sendable {
    case zap
    case nextEpisode
}

/// Die Entscheidung „feuert oder nicht“ für den Folgen-Tick und die Sichtbarkeit von „Nächste Folge“.
///
/// **Warum der Zap-Tick an `currentItem` hängt** (F5, Entscheid 2026-12-04): „bestätigter Live-Senderwechsel“ heißt
/// hier `currentItem` wechselt von einem Live-Eintrag auf einen anderen mit anderer Kennung. Für einen Sender schreibt
/// die Sitzung `currentItem` nur in `prepareCommittedZap` (nach der Bestätigung des Zaps, vor dem Laden). Der
/// automatische Folgenwechsel (`switchEpisode`) schreibt es auch, aber nie mit `.live`; der Neuaufbau der Engine
/// schreibt es nicht. Ein eigener Zähler (`controlsRevealRequest`) wäre ein Einblend-Auftrag und würde bei jedem
/// künftigen Aufrufer falsch ticken.
enum PlayerHapticDecision {
    /// „Nächste Folge“ ist tatsächlich sichtbar, abgeleitet aus **derselben Abdeckungsauflösung wie die Kapsel selbst**
    /// (`SkipOfferCoverage.resolve`): Eine frisch gemeldete Abdeckung zählt sofort, nicht erst der nachlaufende
    /// gespeicherte Wert. Öffnet sich ein Blatt in derselben Aktualisierung, in der das Angebot erscheint, ist die
    /// Kapsel schon verdeckt; sie tickt erst beim Schließen. Der Countdown liegt nicht in der Kapsel und zählt nur ohne
    /// offene Fläche.
    static func nextEpisodeVisible(
        capsulePresent: Bool, capsuleOffersNextEpisode: Bool, countdownStands: Bool,
        reportedCovers: Bool, storedCovers: Bool
    ) -> Bool {
        let covers = SkipOfferCoverage.resolve(reported: reportedCovers, stored: storedCovers)
        let capsule = SkipOfferVisibility.isFree(present: capsulePresent, surfaceOpen: covers) && capsuleOffersNextEpisode
        return capsule || (countdownStands && !covers)
    }

    /// „Nächste Folge“ erscheint: Flanke von „nicht sichtbar“ auf „sichtbar“ **am selben Inhalt**. Der Wechsel des
    /// Inhalts selbst löst nie aus. Ein Angebot, das schon vor Bild-in-Bild, Hintergrund oder Abdeckung stand, tickt
    /// bei der Rückkehr nicht noch einmal (kein Vorher-Wechsel).
    static func nextEpisodeTick(from old: PlayerHapticState, to new: PlayerHapticState) -> Bool {
        guard new.allowsHaptics else { return false }
        return old.streamID == new.streamID && !old.nextEpisodeVisible && new.nextEpisodeVisible
    }
}

/// Der Zustandsautomat des Modifiers: Er entscheidet bei jedem Wechsel von `old` auf `new`, welcher Tick (höchstens
/// einer) kommt, und merkt sich das Ziel eines bestätigten Zaps, das wegen der Abdeckung noch nicht ticken durfte.
///
/// **Der Zap und das Tor.** Ein bestätigter Wechsel A → B (live auf live, andere Kennung) deckt den Player bis zum
/// Urteil über B ab. Zählte nur der Wechsel selbst, bliebe ein erlaubter Zap stumm: Beim Wechsel ist der Player
/// verdeckt, nach der Freigabe gibt es nur noch B → B. Deshalb wird B **gemerkt**, bis es ticken darf:
///
/// - **Tick, genau einmal:** Der Player zeigt B (live), ist nicht abgedeckt, nicht in Bild-in-Bild und im Vordergrund.
///   Das gilt sofort, wenn der Wechsel unabgedeckt ankommt (kein Merken, kein zweiter Tick bei einer späteren
///   Abdeckung), sonst bei der Freigabe.
/// - **Ersatz:** Ein weiterer bestätigter Wechsel ersetzt das Ziel (A → B → C unter Abdeckung ergibt einen Tick für C).
/// - **Verwerfen, ohne Tick:** Der Inhalt ist nicht mehr das gemerkte Ziel (Folgenwechsel, anderer Inhalt), Bild-in-Bild
///   oder Hintergrund beginnen (die Rückkehr tickt nicht), oder der Player verlässt die Szene (`onDisappear`; so endet
///   auch eine Sperre: Das Tor schließt den Player, ein Ziel, das nie freigegeben wird, tickt nie).
///
/// Der Folgen-Tick bleibt zustandslos (`PlayerHapticDecision.nextEpisodeTick`).
struct PlayerHapticEngine: Equatable, Sendable {
    /// Kennung des bestätigten, noch nicht getickten Ziels.
    private(set) var pendingZapTarget: String?

    mutating func advance(from old: PlayerHapticState, to new: PlayerHapticState) -> PlayerHapticKind? {
        if let target = pendingZapTarget, target != new.streamID || !new.isLive {
            pendingZapTarget = nil
        }
        if old.isLive && new.isLive && old.streamID != new.streamID {
            pendingZapTarget = new.streamID
        }
        if pendingZapTarget != nil {
            if new.isPiPActive || !new.isForeground {
                pendingZapTarget = nil
            } else if !new.isCovered {
                pendingZapTarget = nil
                return .zap
            }
        }
        return PlayerHapticDecision.nextEpisodeTick(from: old, to: new) ? .nextEpisode : nil
    }

    /// Der Player verlässt die Szene: Ein gemerktes Ziel verfällt.
    mutating func reset() { pendingZapTarget = nil }
}

extension PlayerScreenContent {
    /// Alles, was die Haptik von der Wurzel liest. `isPiPActive` reicht die Aufrufstelle, weil es dort `private` ist.
    /// Die gemeldete Abdeckung (`PlayerControlsMetrics.coversVideo`) ergänzt der Modifier selbst aus derselben
    /// Meldung, die auch die Kapsel zeichnet.
    func hapticInput(isPiPActive: Bool) -> PlayerHapticInput {
        PlayerHapticInput(
            streamID: session.currentItem.streamID,
            isLive: session.currentItem.kind == .live,
            capsulePresent: hasSkipOffer,
            capsuleOffersNextEpisode: session.presentedSkipOffer.flatMap { SkipOfferPresentation($0.offer) }?.isNextEpisode == true,
            countdownStands: session.autoplayPrompt != nil,
            storedCovers: skipOfferSurfaceCovers,
            isCovered: isCovered,
            isPiPActive: isPiPActive
        )
    }
}

private extension SkipOfferPresentation {
    var isNextEpisode: Bool {
        if case .nextEpisode = self { return true }
        return false
    }
}

/// Der Teil des Zustands, den die Wurzel liefert; die Szenenphase und die gemeldete Abdeckung ergänzt der Modifier.
struct PlayerHapticInput: Equatable, Sendable {
    var streamID: String
    var isLive: Bool
    /// Ein Angebot steht (`hasSkipOffer`); ob es „Nächste Folge“ ist, sagt das nächste Feld.
    var capsulePresent: Bool
    var capsuleOffersNextEpisode: Bool
    var countdownStands: Bool
    /// Der gespeicherte, nachlaufende Wert der Wurzel (`skipOfferSurfaceCovers`).
    var storedCovers: Bool
    var isCovered: Bool
    var isPiPActive: Bool

    /// Der Zustand mit der Meldung dieses Durchlaufs und der Szenenphase.
    func state(reportedCovers: Bool, isForeground: Bool) -> PlayerHapticState {
        PlayerHapticState(
            streamID: streamID, isLive: isLive,
            nextEpisodeVisible: PlayerHapticDecision.nextEpisodeVisible(
                capsulePresent: capsulePresent, capsuleOffersNextEpisode: capsuleOffersNextEpisode,
                countdownStands: countdownStands, reportedCovers: reportedCovers, storedCovers: storedCovers
            ),
            isCovered: isCovered, isPiPActive: isPiPActive, isForeground: isForeground
        )
    }
}

#if DEBUG
/// Messnaht der Hosted-Tests (nach dem Muster `parentalGateResolveOverride`): meldet jede Entscheidung des Modifiers mit
/// dem neuen Zustand (samt Szenenphase). In der App immer `nil`, im Release-Build gibt es sie nicht.
@MainActor enum PlayerHapticsProbe {
    static var onDecision: ((PlayerHapticState, PlayerHapticKind?) -> Void)?
    /// Meldet jede Auswertung des Zustands, auch ohne Änderung: So lässt sich in einem Test beobachten, dass eine
    /// Aktualisierung wirklich lief, wenn die richtige Antwort „keine Entscheidung“ lautet.
    static var onEvaluate: ((PlayerHapticState) -> Void)?
}
#endif

#if os(iOS)
private struct PlayerHapticsModifier: ViewModifier {
    let input: PlayerHapticInput
    @Environment(\.scenePhase) private var scenePhase
    /// Lokaler Ansichtszustand: das gemerkte Ziel. Geschrieben wird nur synchron aus `onChange` auf dem Hauptakteur,
    /// nie aus einem asynchronen Rücklauf.
    @State private var engine = PlayerHapticEngine()
    @State private var ticks = 0

    func body(content: Content) -> some View {
        // Die Abdeckung kommt aus derselben Meldung wie bei der Kapsel (`overlayPreferenceValue`), nicht aus dem
        // nachlaufenden gespeicherten Wert.
        content
            .overlayPreferenceValue(PlayerControlsMetricsKey.self) { metrics in
                let state = input.state(reportedCovers: metrics.coversVideo, isForeground: scenePhase == .active)
                #if DEBUG
                PlayerHapticsProbe.onEvaluate?(state)
                #endif
                return Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onChange(of: state) { old, new in
                        let kind = engine.advance(from: old, to: new)
                        #if DEBUG
                        PlayerHapticsProbe.onDecision?(new, kind)
                        #endif
                        if kind != nil { ticks += 1 }
                    }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: ticks)
            .onDisappear { engine.reset() }
    }
}

extension View {
    /// Die zwei Haptik-Stellen des Players (iPhone).
    func playerHaptics(_ input: PlayerHapticInput) -> some View {
        modifier(PlayerHapticsModifier(input: input))
    }
}
#else
extension View {
    /// Apple TV hat keine Haptik.
    func playerHaptics(_ input: PlayerHapticInput) -> some View { self }
}
#endif
