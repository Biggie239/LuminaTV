import Foundation
import IPTVPlayback
import IPTVPlayerSession

// B-907 PR 4b: Apple TV mit AVKit zeigt „Überspringen“ und „Nächste Folge“ als Systemaktion
// (`AVPlayerViewController.contextualActions`). Hier stehen nur die reinen Werte; UIKit bleibt in
// `AVPlayerViewControllerRepresentable.swift`.
//
// **Auf dem Systemweg gibt es keine Zählung** (Nutzerentscheid 2026-12-01 nach Messung M2: unter sekündlichem
// Neusetzen gingen 3 von 130 Select verloren). Das Angebot „Nächste Folge“ erscheint im Abspann als ein Knopf
// ohne Zählung und löst nie von selbst aus; am natürlichen Folgenende bleibt das Ende-Fenster.

/// Welcher Weg ein Angebot auf den Bildschirm bringt.
enum SkipOfferRoute: Equatable, Sendable {
    /// Die SwiftUI-Kapsel (`SkipOfferButton`): iPhone, iPad und Apple TV mit VLC.
    case capsule
    /// Die Systemaktion des `AVPlayerViewController`: nur Apple TV mit AVKit.
    case systemActions

    static func route(isTV: Bool, engineIsAVKit: Bool) -> SkipOfferRoute {
        isTV && engineIsAVKit ? .systemActions : .capsule
    }

    /// **Die eine Stelle, an der die Zählung des Systemwegs entfällt**, gleichlautend für Stufe und `live`.
    func presentation(for offer: SkipOffer) -> SkipOfferPresentation? {
        SkipOfferPresentation(offer).map { self == .systemActions ? $0.withoutCountdown : $0 }
    }
}

extension SkipOfferPresentation {
    /// „Nächste Folge“ ohne Zählung; Intro und Rückblick bleiben unverändert.
    var withoutCountdown: SkipOfferPresentation {
        if case .nextEpisode = self { return .nextEpisode(countdown: false) }
        return self
    }
}

/// Eine Systemaktion: sichtbarer Titel und gesprochener Text.
struct SkipOfferSystemAction: Equatable, Sendable {
    enum Role: Equatable, Sendable {
        case skip
        case playNext
        case resumeTitle
    }

    let role: Role
    let title: SkipOfferText
    let spokenLabel: SkipOfferText
    let titleText: String
    let spokenText: String

    init(role: Role, title: SkipOfferText, spokenLabel: SkipOfferText, in bundle: Bundle = .main) {
        self.role = role
        self.title = title
        self.spokenLabel = spokenLabel
        self.titleText = title.string(in: bundle)
        self.spokenText = spokenLabel.string(in: bundle)
    }

    init(role: Role, presentation: SkipOfferPresentation, in bundle: Bundle = .main) {
        self.role = role
        self.title = presentation.title
        self.spokenLabel = presentation.spokenLabel
        self.titleText = presentation.titleString(in: bundle)
        self.spokenText = presentation.spokenString(in: bundle)
    }
}

/// Was `contextualActions` zeigen soll: das Ticket und die Aktionen. Gleichheit entscheidet, ob neu gesetzt wird.
struct SkipOfferSystemActionList<Ticket: Equatable & Sendable>: Equatable, Sendable {
    let ticket: Ticket
    let actions: [SkipOfferSystemAction]

    /// Intro/Rückblick: „Überspringen“. Abspann: „Nächste Folge“, nie mit Zählung. Film-Angebot: „Bei … fortsetzen“.
    init(ticket: Ticket, presentation: SkipOfferPresentation, in bundle: Bundle = .main) {
        self.ticket = ticket
        let shown = presentation.withoutCountdown
        let role: SkipOfferSystemAction.Role
        switch shown {
        case .skip: role = .skip
        case .nextEpisode: role = .playNext
        case .resumeAt: role = .resumeTitle
        }
        actions = [SkipOfferSystemAction(role: role, presentation: shown, in: bundle)]
    }
}

/// Der Zustand der Systemleiste (Transportleiste) aus den Meldungen des Delegates. Die Systemaktion blendet das
/// System selbst aus und ein; die App braucht den Zustand nur für die einmalige Ansage: Sie kommt, wenn die Aktion
/// frei sichtbar ist, nie unter der Leiste.
///
/// **Unbekannt gilt als verdeckt.** „Wird sichtbar“ verdeckt sofort; „wird ausgeblendet“ gibt erst nach dem
/// Abschluss der **neuesten** Überblendung frei. Ein verspäteter Abschluss einer überholten Überblendung (er kommt
/// nach dem neuen „wird sichtbar“, Messung M1 2026-12-01) bleibt dank der Laufnummer wirkungslos; `finished == false`
/// gibt nie frei.
struct SkipOfferTransportBar: Equatable, Sendable {
    private(set) var coversOffer = true
    private var latest = 0
    private var latestHides = false

    /// Meldet den Beginn einer Überblendung und liefert ihre Laufnummer für den Abschluss.
    mutating func willTransition(toVisible visible: Bool) -> Int {
        latest += 1
        latestHides = !visible
        coversOffer = true
        return latest
    }

    mutating func didFinish(transition: Int, finished: Bool) {
        guard transition == latest, latestHides, finished else { return }
        coversOffer = false
    }

    /// Zurück auf „unbekannt“ (verdeckt), etwa beim Wechsel ins oder aus dem Bild-im-Bild: Der Zustand
    /// von vorher gilt nicht mehr, und ein verspäteter Abschluss einer Überblendung von vorher bleibt dank der neuen
    /// Laufnummer wirkungslos. Frei wird die Aktion erst wieder nach einer gemeldeten und abgeschlossenen Ausblendung.
    mutating func resetToUnknown() {
        latest += 1
        latestHides = false
        coversOffer = true
    }
}

/// **Die eine Abdeckungsregel des Systemwegs**, für die Render-Meldung (Stufe) und den Zustand dieses Moments (`live`)
/// gleich: Die Aktion ist verdeckt unter der Systemleiste (unbekannt zählt dazu), im Bild-im-Bild und
/// unter einer offenen Fläche der Wurzel. Die Wiedergabe spielt hier bewusst keine Rolle: Wie bei der Kapsel (PR 4)
/// hängt die einmalige Ansage nur an der Sichtbarkeit.
enum SkipOfferSystemCoverage {
    static func isCovered(barCovers: Bool, isPiPActive: Bool, surfaceCovers: Bool) -> Bool {
        barCovers || isPiPActive || surfaceCovers
    }
}

/// Die Bindung eines Coordinators an „seinen“ Controller. Sie gilt, bis der Controller abgebaut wird
/// (`dismantleUIViewController`). Geschrieben, gemeldet und ausgelöst wird nur, solange sie aktiv ist **und** der
/// Controller noch diesem Coordinator gehört (`controller.delegate === coordinator`): Ein wiederverwendeter
/// Controller (PiP-Rückkehr) gehört danach dem Nachfolger, ein später Rücklauf des Vorgängers darf nichts mehr tun.
struct SkipOfferSystemBinding: Equatable, Sendable {
    private(set) var isActive = true

    mutating func invalidate() {
        isActive = false
    }

    func allows(controllerOwned: Bool) -> Bool {
        isActive && controllerOwned
    }
}

/// Das Angebot des Systemwegs, wie `PlayerScreen` es der Wiedergabefläche reicht. `presentation` ist schon ohne
/// Zählung (`SkipOfferRoute.presentation(for:)`); `live` liest den Zustand dieses Moments aus der Sitzung.
struct SkipOfferSystemOffer {
    let ticket: PlayerOfferTicket
    let presentation: SkipOfferPresentation
    let isPlaying: Bool
    /// Gespeicherte Abdeckung der Wurzel (`skipOfferSurfaceCovers`) in diesem Durchlauf.
    let surfaceCovers: Bool
    let live: @MainActor () -> SkipOfferLive<PlayerOfferTicket>?
    let onSkip: @MainActor (SkipOfferTicket) -> Void
    let onPlayNext: @MainActor (SkipOfferTicket) -> Void
    var onResumeTitle: @MainActor (TitleResumeOfferTicket) -> Void = { _ in }
}

/// Was die Wiedergabefläche an den `AVPlayerViewController` weitergibt: die Aktionsliste, die Aktionen der Sitzung
/// und die zwei Meldungen der Systemleiste. Auf iOS wird sie nicht gesetzt.
struct SkipOfferSystemWiring {
    let list: SkipOfferSystemActionList<PlayerOfferTicket>?
    let onSkip: @MainActor (SkipOfferTicket) -> Void
    let onPlayNext: @MainActor (SkipOfferTicket) -> Void
    var onResumeTitle: @MainActor (TitleResumeOfferTicket) -> Void = { _ in }
    /// „Leiste wird sichtbar/ausgeblendet“; liefert die Laufnummer für den Abschluss.
    let willTransition: @MainActor (_ toVisible: Bool) -> Int
    let didFinish: @MainActor (_ transition: Int, _ finished: Bool) -> Void
    /// Zustand der Systemleiste zurück auf „unbekannt“. **Synchron an der einen Stelle, an der das Bild-im-Bild
    /// wechselt** (`onPiPActiveChange`), noch bevor der neue Wert die Ansicht erreicht — nicht über ein `.onChange`,
    /// dessen Zeitpunkt und Reihenfolge zur Stufenbeobachtung offen wären.
    let resetBar: @MainActor () -> Void
}
