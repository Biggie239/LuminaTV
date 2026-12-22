import Foundation
import SwiftUI
import IPTVModels
import IPTVPlayback
import IPTVPlayerSession

/// Gemeinsame Ticket-Identität für die Angebotsfläche im Player (B-907 + B-908 P5e, A10):
/// Jeder Rückruf (Zählung, Ansage, Schließen, Systemaktion) wirkt ausschließlich auf sein eigenes Ticket.
enum PlayerOfferTicket: Equatable, Sendable {
    case skip(SkipOfferTicket)
    case titleResume(TitleResumeOfferTicket)
}

/// Texte des Überspringen-Knopfs (B-907). Der Rohwert ist der Katalogschlüssel in `Localizable.xcstrings`;
/// der Extraktor findet ihn nicht (kein Text-Literal im Quelltext), deshalb stehen die Schlüssel von Hand in beiden
/// Tabellen (de und en) und ein Host-Test prüft sie gegen den Katalog.
enum SkipOfferText: String, CaseIterable, Sendable {
    /// Sichtbar bei Intro und Rückblick.
    case skip = "Überspringen"
    case skipIntro = "Intro überspringen"
    case skipRecap = "Rückblick überspringen"
    case nextEpisode = "Nächste Folge"
    case cancel = "Abbrechen"
    /// B-908 P5e (D5, J12): Film-Fortsetzangebot — nennt ausschließlich eine Uhrzeit, nie eine Fassung.
    case resumeAt = "Bei %@ fortsetzen"

    var key: LocalizedStringKey { LocalizedStringKey(rawValue) }

    /// Gesprochene bzw. gelesene Fassung (Ansage, VoiceOver-Label). Bundle wählbar für den Host-Test.
    func string(in bundle: Bundle = .main) -> String {
        bundle.localizedString(forKey: rawValue, value: nil, table: nil)
    }
}

/// Abbildung eines `SkipOffer` auf das, was der Knopf zeigt und vorliest (B-907). Reine Werte, keine
/// Hauptakteur-Bindung.
enum SkipOfferPresentation: Equatable, Sendable {
    case skip(SkipSegmentKind)
    case nextEpisode(countdown: Bool)
    /// B-908 P5e (D5, K13): Film-Angebot „Bei 40:00 fortsetzen“, ohne Zählung.
    case resumeAt(seconds: Int)

    /// `nil` heißt: kein Knopf.
    init?(_ offer: SkipOffer) {
        switch offer {
        case .none:
            return nil
        case let .skip(kind, _):
            self = .skip(kind)
        case let .nextEpisode(countdown, _):
            self = .nextEpisode(countdown: countdown)
        }
    }

    /// Sichtbare Beschriftung des Hauptknopfs (Schlüssel). Der Zustand steht im Wort, nie nur in der Farbe.
    var title: SkipOfferText {
        switch self {
        case .skip: .skip
        case .nextEpisode: .nextEpisode
        case .resumeAt: .resumeAt
        }
    }

    /// VoiceOver-Label des Hauptknopfs (Schlüssel): nennt bei „Überspringen“ den Abschnitt.
    var spokenLabel: SkipOfferText {
        switch self {
        case let .skip(kind):
            switch kind {
            case .intro: .skipIntro
            case .recap: .skipRecap
            // Ein Abspann wird nie übersprungen, sondern als „Nächste Folge“ angeboten; die Zuordnung
            // bleibt trotzdem total.
            case .outro: .skip
            }
        case .nextEpisode: .nextEpisode
        case .resumeAt: .resumeAt
        }
    }

    /// Aufgelöste sichtbare Beschriftung (mit formatierter Uhrzeit bei `.resumeAt`).
    func titleString(in bundle: Bundle = .main) -> String {
        switch self {
        case .skip, .nextEpisode:
            title.string(in: bundle)
        case .resumeAt(let seconds):
            String(format: SkipOfferText.resumeAt.string(in: bundle), Self.formattedTimestamp(seconds))
        }
    }

    /// Aufgelöstes VoiceOver-Label (nennt bei `.resumeAt` nur die Uhrzeit, J12).
    func spokenString(in bundle: Bundle = .main) -> String {
        switch self {
        case .skip, .nextEpisode:
            spokenLabel.string(in: bundle)
        case .resumeAt:
            titleString(in: bundle)
        }
    }

    /// Zeitstempel `M:SS` oder `H:MM:SS` für `.resumeAt` (z. B. `40:00`, `1:05:30`).
    static func formattedTimestamp(_ totalSeconds: Int) -> String {
        let clamped = max(0, totalSeconds)
        let hours = clamped / 3_600
        let minutes = (clamped % 3_600) / 60
        let seconds = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    /// Mit laufender Zählung: Restsekunden und „Abbrechen“.
    var showsCountdown: Bool {
        if case .nextEpisode(countdown: true) = self { return true }
        return false
    }

    /// Einmalige Ansage beim Erscheinen des Angebots; `remaining` nur bei laufender Zählung.
    func announcement(remaining: Int, in bundle: Bundle = .main) -> String {
        guard showsCountdown else { return spokenString(in: bundle) }
        let seconds = CountedText.startsInSeconds.localized(remaining, bundle: bundle, locale: .current)
        return "\(spokenString(in: bundle)). \(seconds)"
    }
}

/// Verbuchte aktive Zeit: Nur Zeit, in der die Kapsel frei sichtbar ist und die Wiedergabe läuft, zählt. Der
/// Wechsel wird **im Moment des Wechsels** verbucht, nicht erst bei der nächsten Probe; so zählt eine fast ganz
/// pausierte oder verdeckte Sekunde nicht voll. Reiner Wert, die Uhr kommt von außen (Dauer seit einem Nullpunkt).
struct SkipOfferActiveTime: Equatable, Sendable {
    private var accrued: Duration = .zero
    private var activeSince: Duration?

    init(startsActive: Bool, at now: Duration) {
        activeSince = startsActive ? now : nil
    }

    var isActive: Bool { activeSince != nil }

    /// Wechselt den Zustand und verbucht dabei die bis jetzt aktive Zeit. Gleicher Zustand: nichts.
    mutating func setActive(_ active: Bool, at now: Duration) {
        guard active != isActive else { return }
        if let since = activeSince { accrued += max(.zero, now - since) }
        activeSince = active ? now : nil
    }

    /// Bisher verbuchte aktive Zeit, einschließlich des gerade laufenden Abschnitts.
    func elapsed(at now: Duration) -> Duration {
        guard let since = activeSince else { return accrued }
        return accrued + max(.zero, now - since)
    }
}

/// Einmalige Ansage je Ticket, erst wenn die Kapsel frei sichtbar ist: Ein Angebot unter einer offenen Fläche bleibt
/// still, nach dem Freiwerden kommt genau eine Ansage, ein neues Ticket wieder eine. Reiner Wert.
struct SkipOfferAnnouncementGate<Ticket: Equatable>: Equatable {
    private var announced: Ticket?

    /// `true` genau einmal je Ticket, und nur bei freier Sichtbarkeit.
    mutating func shouldAnnounce(ticket: Ticket, isFree: Bool) -> Bool {
        guard isFree, announced != ticket else { return false }
        announced = ticket
        return true
    }
}

extension SkipOfferAnnouncementGate: Sendable where Ticket: Sendable {}

// MARK: - Zählung „Nächste Folge“ aus einem Zustand (B-907)
//
// Die Sitzung entscheidet, welches Ticket gilt (G1). Jeder Eingang (Meldung, Start, Aufwachen) liest die Sitzung in
// diesem Moment und verwirft sich ohne Schreiben, wenn sein Ticket nicht das gezeigte ist. Die Wiedergabe wird nie
// aus einer Meldung übernommen, sondern immer in diesem Moment gelesen (G2). Alles Folgende ist generisch über das
// Ticket, weil Hosted-Tests kein `SkipOfferTicket` bauen können.

/// Der Zustand „in diesem Moment“, gelesen aus der Sitzung und der Wurzel.
struct SkipOfferLive<Ticket: Equatable & Sendable>: Equatable, Sendable {
    let ticket: Ticket
    let presentation: SkipOfferPresentation
    let isPlaying: Bool
    /// Der gespeicherte Wert der Wurzel (`skipOfferSurfaceCovers`), nicht die Meldung dieses Durchlaufs.
    let storedCovered: Bool
}

/// Eingabe der Kapsel: Was die Wurzel in diesem Durchlauf gezeichnet hat. `isPlaying` steht nur hier, damit
/// `onChange` beim Wechsel feuert; gelesen wird die Wiedergabe laut G2 aus `SkipOfferLive`.
struct SkipOfferStage<Ticket: Equatable & Sendable>: Equatable, Sendable {
    let ticket: Ticket
    let presentation: SkipOfferPresentation
    let isCovered: Bool
    let isPlaying: Bool

    /// Gezeichnet, ansprechbar, ansagefähig: genau die Regel von `SkipOfferVisibility`.
    var isFree: Bool { SkipOfferVisibility.isShown(surfaceOpen: isCovered) }
}

/// Die Abdeckung hat mehrere Lesarten. Frei ist die Kapsel nur, wenn alle frei melden (G3); kein Eingang kann allein
/// „frei“ durchsetzen.
enum SkipOfferCoverage {
    /// Für das Rendern: die Meldung dieses Durchlaufs oder der gespeicherte Wert.
    static func resolve(reported: Bool, stored: Bool) -> Bool { reported || stored }

    /// Für jeden Eingang des Automaten. `rendered == nil` heißt „für dieses Ticket kam noch keine Meldung“ und gilt
    /// als verdeckt.
    static func effective(rendered: Bool?, stored: Bool) -> Bool { (rendered ?? true) || stored }
}

/// Die Eingabe des tvOS-Fokusgriffs: Bedienung und Abdeckung als **ein** Wert, damit `onChange` bei gleichzeitigem
/// Wechsel genau eine Entscheidung aus beiden neuen Werten trifft (statt eine davon aus einer alten Kopie zu lesen).
struct SkipOfferControlsFocus: Equatable, Sendable {
    let controlsVisible: Bool
    let isCovered: Bool

    /// Die bestehende Regel `SkipOfferVisibility.takesFocusWhenControlsHide`.
    func takesFocus(focusInCapsule: Bool) -> Bool {
        SkipOfferVisibility.takesFocusWhenControlsHide(
            controlsVisible: controlsVisible, surfaceOpen: isCovered, focusInCapsule: focusInCapsule
        )
    }
}

/// Ein Lauf der Zählung. Die Nummer zählt über die ganze Lebensdauer des Automaten und wird nie wiederverwendet (G4).
struct SkipOfferRun<Ticket: Equatable & Sendable>: Equatable, Sendable {
    let ticket: Ticket
    let number: Int
}

/// Was der Automat nach außen verlangt. Die Ansage geht durch genau eine Senke des Treibers.
enum SkipOfferEffect: Equatable, Sendable {
    case announce(SkipOfferPresentation, remaining: Int)
}

/// Der nächste Schritt eines Laufs nach dem Aufwachen.
enum SkipOfferWake<Ticket: Equatable & Sendable>: Equatable, Sendable {
    case stop
    case wait(Duration)
    /// Auslösen für genau dieses Ticket; der Automat hat es schon als ausgelöst gebucht.
    case fire(Ticket)
}

/// Der Automat der Zählung: reiner Wert, die Uhr kommt von außen. Er hält den Zustand **eines** Tickets
/// (`current`); ein neues Ticket ersetzt ihn vollständig. Zählt nur aktive Zeit (Kapsel frei sichtbar **und**
/// Wiedergabe läuft **und** ein gültiger Lauf); der Rest ist der getestete `AutoplayCountdownState`.
struct SkipOfferCountdownMachine<Ticket: Equatable & Sendable>: Sendable {
    /// Wartezeit, solange nichts zählt: Danach wird der Zustand neu gelesen.
    static var idlePoll: Duration { .milliseconds(250) }

    /// Zustand des einen Tickets.
    private struct Entry: Sendable {
        let ticket: Ticket
        let presentation: SkipOfferPresentation
        /// `nil`: für dieses Ticket kam noch keine Render-Meldung (gilt als verdeckt).
        var renderedCovered: Bool?
        /// `nil`: das Angebot hat keine Zählung.
        var countdown: AutoplayCountdownState?
        var wholeSeconds = 0
        var time: SkipOfferActiveTime
        var gate = SkipOfferAnnouncementGate<Ticket>()
        /// Bereits ausgelöst: danach kein Lauf und kein Polling mehr für dieses Ticket.
        var finished = false
        /// Nummer des einen gültigen Laufs.
        var run: Int?

        var remaining: Int { countdown?.remaining ?? AutoplayCountdownState.defaultDuration }

        /// **Die einzige Stelle, die die aktive Zeit umstellt.**
        mutating func book(_ active: Bool, at now: Duration) {
            time.setActive(active, at: now)
        }

        mutating func tick() -> AutoplayCountdownState.Tick {
            countdown?.tick() ?? .finished
        }
    }

    private let duration: Int
    private var nextRun = 1
    private var current: Entry?

    init(duration: Int = AutoplayCountdownState.defaultDuration) {
        self.duration = duration
    }

    /// Rest dieses Tickets; kennt der Automat es noch nicht, der Startwert.
    func remaining(for ticket: Ticket) -> Int {
        guard let current, current.ticket == ticket else { return AutoplayCountdownState.defaultDuration }
        return current.remaining
    }

    /// Eine Render-Meldung. Eine veraltete Meldung (Ticket nicht mehr das der Sitzung) wird ohne Schreiben verworfen.
    mutating func observe(
        _ stage: SkipOfferStage<Ticket>, live: SkipOfferLive<Ticket>?, now: Duration
    ) -> [SkipOfferEffect] {
        guard let live, live.ticket == stage.ticket else { return [] }
        var entry = entry(for: live, now: now)
        entry.renderedCovered = stage.isCovered
        refresh(&entry, live: live, now: now)
        let effects = announcement(&entry, live: live)
        current = entry
        return effects
    }

    /// Der Start eines Laufs. Kein Lauf ohne Sitzung, ohne Zählung oder nach dem Auslösen (dann gibt es auch kein
    /// Polling). Das Ticket kommt aus `live`, nicht aus einer Kopie der Ansicht.
    mutating func begin(
        _ live: SkipOfferLive<Ticket>?, now: Duration
    ) -> (run: SkipOfferRun<Ticket>?, effects: [SkipOfferEffect]) {
        guard let live else { return (nil, []) }
        var entry = entry(for: live, now: now)
        guard entry.countdown != nil, !entry.finished else {
            current = entry
            return (nil, [])
        }
        let run = SkipOfferRun(ticket: live.ticket, number: nextRun)
        nextRun += 1
        entry.run = run.number
        refresh(&entry, live: live, now: now)
        let effects = announcement(&entry, live: live)
        current = entry
        return (run, effects)
    }

    /// Das Aufwachen eines Laufs: liest den Zustand dieses Moments, bevor es etwas entscheidet. Gilt der Lauf oder
    /// das Ticket nicht mehr, endet es ohne Schreiben.
    mutating func wake(_ run: SkipOfferRun<Ticket>, live: SkipOfferLive<Ticket>?, now: Duration) -> SkipOfferWake<Ticket> {
        guard var entry = current, entry.ticket == run.ticket, entry.run == run.number,
              let live, live.ticket == run.ticket else { return .stop }
        defer { current = entry }
        refresh(&entry, live: live, now: now)
        // Inaktiv gibt es keine Takte: Ein verspätetes Aufwachen löst weder unter einer Fläche noch in der Pause aus.
        guard entry.time.isActive else { return .wait(Self.idlePoll) }
        let elapsed = entry.time.elapsed(at: now)
        let reached = Int(elapsed.components.seconds)
        while entry.wholeSeconds < reached {
            entry.wholeSeconds += 1
            switch entry.tick() {
            case .counting:
                continue
            case .fire:
                entry.finished = true
                entry.book(false, at: now)
                return .fire(entry.ticket)
            case .finished:
                return .stop
            }
        }
        return .wait(.seconds(entry.wholeSeconds + 1) - elapsed)
    }

    /// Das Ende eines Laufs. Wirkt nur, wenn Ticket und Laufnummer noch die gültigen sind.
    mutating func end(_ run: SkipOfferRun<Ticket>, now: Duration) {
        guard var entry = current, entry.ticket == run.ticket, entry.run == run.number else { return }
        entry.run = nil
        entry.book(false, at: now)
        current = entry
    }

    // MARK: Intern

    /// Der Zustand für das Ticket von `live`: der bestehende, oder ein vollständig neuer (Rest 10, keine Meldung,
    /// kein Lauf, nicht ausgelöst). Schreibt nichts; der Aufrufer legt ihn in `current` ab.
    private func entry(for live: SkipOfferLive<Ticket>, now: Duration) -> Entry {
        if let current, current.ticket == live.ticket { return current }
        return Entry(
            ticket: live.ticket,
            presentation: live.presentation,
            countdown: live.presentation.showsCountdown ? AutoplayCountdownState(duration: duration) : nil,
            time: SkipOfferActiveTime(startsActive: false, at: now)
        )
    }

    /// Bestimmt „aktiv“ neu: Zählung da, nicht ausgelöst, ein Lauf gültig, Wiedergabe läuft, Kapsel in allen
    /// Lesarten frei.
    private func refresh(_ entry: inout Entry, live: SkipOfferLive<Ticket>, now: Duration) {
        let covered = SkipOfferCoverage.effective(rendered: entry.renderedCovered, stored: live.storedCovered)
        let active = entry.countdown != nil && !entry.finished && entry.run != nil
            && SkipOfferVisibility.countdownAdvances(isPlaying: live.isPlaying, surfaceOpen: covered)
        entry.book(active, at: now)
    }

    /// Die Ansage, genau einmal je Ticket und nur bei in allen Lesarten freier Kapsel.
    private func announcement(_ entry: inout Entry, live: SkipOfferLive<Ticket>) -> [SkipOfferEffect] {
        let covered = SkipOfferCoverage.effective(rendered: entry.renderedCovered, stored: live.storedCovered)
        guard entry.gate.shouldAnnounce(ticket: entry.ticket, isFree: SkipOfferVisibility.isShown(surfaceOpen: covered))
        else { return [] }
        return [.announce(entry.presentation, remaining: entry.remaining)]
    }
}

/// Die Systemanbindung des Treibers: monotone Uhr und Ansage. Nicht generisch, damit Vorgaben am Initialisierer stehen.
enum SkipOfferSystem {
    /// Eine monotone Uhr für den Betrieb.
    static func continuousNow() -> @MainActor () -> Duration {
        let clock = ContinuousClock()
        let origin = clock.now
        return { origin.duration(to: clock.now) }
    }

    /// Sagt das Angebot per VoiceOver an.
    @MainActor
    static func announce(_ presentation: SkipOfferPresentation, remaining: Int) {
        AccessibilityNotification.Announcement(presentation.announcement(remaining: remaining)).post()
    }
}

/// Treiber der Zählung: besitzt den Automaten, die Uhr und die **eine** Senke für Ansagen. Die Ansicht ruft ihn aus
/// `onChange` (`observe`) und `.task` (`run`) und liest die Restsekunden. Der Initialisierer hat keine Nebenwirkung.
@MainActor
@Observable
final class SkipOfferCountdownDriver<Ticket: Equatable & Sendable> {
    private var machine: SkipOfferCountdownMachine<Ticket>
    @ObservationIgnored private let now: @MainActor () -> Duration
    @ObservationIgnored private let announce: @MainActor (SkipOfferPresentation, Int) -> Void

    /// `now` liefert eine monotone Dauer seit einem festen Nullpunkt. `announce` ist die Senke für Ansagen.
    init(
        duration: Int = AutoplayCountdownState.defaultDuration,
        now: @escaping @MainActor () -> Duration = SkipOfferSystem.continuousNow(),
        announce: @escaping @MainActor (SkipOfferPresentation, Int) -> Void = { SkipOfferSystem.announce($0, remaining: $1) }
    ) {
        machine = SkipOfferCountdownMachine(duration: duration)
        self.now = now
        self.announce = announce
    }

    func remaining(for ticket: Ticket) -> Int {
        machine.remaining(for: ticket)
    }

    /// Eine Render-Meldung der Kapsel; die Wiedergabe liest der Automat aus `live`, nicht aus der Meldung.
    func observe(_ stage: SkipOfferStage<Ticket>, live: @MainActor () -> SkipOfferLive<Ticket>?) {
        deliver(machine.observe(stage, live: live(), now: now()))
    }

    /// Der Lauf der Zählung für `ticket`, das Ticket, für das der Task angelegt wurde. Ein abgebrochener Task
    /// schreibt nie; `onFire` kommt höchstens einmal je Ticket und ohne `await` zwischen dem Lesen von `live` und
    /// dem Aufruf.
    ///
    /// Zeigt die Sitzung beim Start schon ein anderes Ticket, endet der Lauf ohne jede Änderung:
    /// Ein spät startender Task des alten Angebots darf sich den Lauf des neuen nicht aneignen;
    /// dessen eigener Task (`.task(id:)`) startet ihn.
    func run(
        for ticket: Ticket,
        live: @MainActor () -> SkipOfferLive<Ticket>?,
        sleep: @MainActor (Duration) async throws -> Void,
        onFire: @MainActor (Ticket) -> Void
    ) async {
        guard !Task.isCancelled else { return }
        let current = live()
        guard current?.ticket == ticket else { return }
        let started = machine.begin(current, now: now())
        deliver(started.effects)
        guard let run = started.run else { return }
        defer { machine.end(run, now: now()) }
        while !Task.isCancelled {
            switch machine.wake(run, live: live(), now: now()) {
            case .stop:
                return
            case let .fire(ticket):
                onFire(ticket)
                return
            case let .wait(duration):
                do {
                    try await sleep(duration)
                } catch {
                    return
                }
            }
        }
    }

    private func deliver(_ effects: [SkipOfferEffect]) {
        for case let .announce(presentation, remaining) in effects {
            announce(presentation, remaining)
        }
    }
}
