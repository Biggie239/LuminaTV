import SwiftUI
import IPTVSync

// Die gemeinsame Bindung der drei Dialogstellen der Serienseiten (B-908 P5d-3a, Plan §29.29.2 C „Startwahl“, F2, N1):
// Der Dialog „Wiedergabe fortsetzen?“ hält beim Öffnen das Angebot fest, schließt sich bei einem geänderten Angebot und
// beantwortet nur, was noch gilt. **Kein Aufrufer übergibt in diesem PR eine Bindung** — ohne Bindung läuft in
// `DetailPlayButton`, `SeriesEpisodeRow` und `TVSeriesEpisodeRow` wörtlich der bisherige Code.

/// **Das Angebot einer Startwahl**: für welche Folge, in welchem Besuch der Hülle und unter welcher Überlagerung der
/// Dialog geöffnet wurde. `stand` ist `nil`, solange keine Überlagerung gilt (eigener Stand). Zwei Angebote sind gleich,
/// wenn Folge, Besuch und Überlagerung gleich sind; jede Änderung entwertet einen offenen Dialog.
struct EpisodeStartOffer: Equatable, Sendable {
    let episodeID: String
    let visit: Int
    let stand: EpisodeStandIdentity?
}

/// **Die Bindung eines Bedienelements an die Seite.** `now` liefert das Angebot **dieses** Bedienelements von jetzt (N1):
/// beim Hauptknopf die Folge seines jetzigen Ziels, bei einer Zeile ihre eigene Folge; `nil`, wenn nichts anzubieten ist
/// (Besuch oder Einstieg tot, Folge nicht mehr da). `answer` bekommt die Politik und das **beim Öffnen festgehaltene**
/// Angebot — nie das von jetzt; die Seite prüft es gegen ihren Stand.
struct StartChoiceBinding {
    let now: () -> EpisodeStartOffer?
    let answer: (PlaybackResumePolicy, EpisodeStartOffer?) -> Void
}

/// **Die reine Logik der drei Dialogstellen** (Wertetyp, ohne Oberfläche): Jeder Tipp, der einen Dialog öffnet, erzeugt eine
/// **Öffnung** mit eigener Kennung, die das Angebot von jetzt festhält. Eine Antwort gilt nur unter der Kennung, mit der sie
/// aufgebaut wurde: Abbruch, Schließen und ein geändertes Angebot verwerfen die Öffnung, und eine Antwort
/// einer **alten** Öffnung startet nie — auch nicht, wenn eine neue Öffnung dasselbe Angebot trägt. Die Antwort liefert Politik
/// und Festgehaltenes genau einmal und nur, wenn das Festgehaltene dem Angebot von jetzt noch gleicht (N1).
struct StartChoiceGate: Equatable {
    /// Was der Tipp auslöst.
    enum Tap: Equatable {
        /// Kein Resume-Punkt, aber ein gültiges Angebot: direkter Start mit `.automatic`.
        case start
        /// Der Dialog öffnet; die Öffnung (`opening`) hält das Angebot fest.
        case showChoice
        /// Es gibt nichts anzubieten (`now == nil`): weder Dialog noch Start — auch nicht ohne erforderliche Wahl.
        case ignore
    }

    /// Eine Dialogöffnung: laufende Kennung und das beim Öffnen festgehaltene Angebot.
    struct Opening: Equatable, Sendable {
        let id: Int
        let offer: EpisodeStartOffer
    }

    /// Die Antwort des Dialogs: Politik, das beim Öffnen Festgehaltene und das Angebot von jetzt.
    struct Answer: Equatable {
        let policy: PlaybackResumePolicy
        let held: EpisodeStartOffer?
        let now: EpisodeStartOffer?

        /// Das Festgehaltene gilt noch: Es gleicht dem Angebot von jetzt für dasselbe Bedienelement.
        var isCurrent: Bool { held != nil && held == now }
    }

    private(set) var opened = 0
    private(set) var active: Opening?

    /// Das Festgehaltene der aktiven Öffnung.
    var held: EpisodeStartOffer? { active?.offer }

    /// Der Tipp. **Zuerst** wird das Angebot verlangt: ohne eines gibt es weder Direktstart noch Dialog (und Altes wird
    /// vergessen). Ohne erforderliche Wahl startet der Tipp direkt; sonst öffnet er mit einer neuen Kennung.
    mutating func tap(requiresChoice: Bool, now: EpisodeStartOffer?) -> Tap {
        guard let now else {
            active = nil
            return .ignore
        }
        guard requiresChoice else {
            active = nil
            return .start
        }
        opened += 1
        active = Opening(id: opened, offer: now)
        return .showChoice
    }

    /// Die Entwertung **dieser Öffnung**: Ein Zeichnen mit dem Angebot von jetzt (live gelesen). Gilt die Kennung nicht mehr als
    /// die aktive, ändert sich nichts. Weicht das Angebot vom Festgehaltenen ab, verfällt die Öffnung; liefert `true`, wenn der
    /// Dialog deshalb schließen muss. Ein gleiches Angebot lässt alles stehen.
    @discardableResult
    mutating func invalidate(opening id: Int?, now: EpisodeStartOffer?) -> Bool {
        guard let id, let active, active.id == id, active.offer != now else { return false }
        self.active = nil
        return true
    }

    /// Der Dialog schließt (Schreibstelle der Darstellung: Abbrechen, Schließen): Die Öffnung mit **dieser** Kennung verfällt
    /// sofort. Liefert `true`, wenn sie die aktive war — nur dann darf der Aufrufer die Darstellung schließen. Eine fremde,
    /// alte oder fehlende Kennung ändert weder das Gate noch (über den Rückgabewert) die Darstellung einer neueren Öffnung.
    @discardableResult
    mutating func close(opening id: Int?) -> Bool {
        guard let id, active?.id == id else { return false }
        active = nil
        return true
    }

    /// Die Antwort unter der Kennung, mit der ihre Aktion aufgebaut wurde: liefert Politik und Festgehaltenes **einmal** und
    /// verbraucht die Öffnung. Eine andere, alte oder fehlende Kennung verbraucht nichts und liefert nichts.
    mutating func answer(policy: PlaybackResumePolicy, opening id: Int?, now: EpisodeStartOffer?) -> Answer? {
        guard let id, let active, active.id == id else { return nil }
        self.active = nil
        return Answer(policy: policy, held: active.offer, now: now)
    }
}

/// Wo ein Bedienelement der Startwahl steht.
enum StartChoicePlace: Hashable, Sendable {
    case playButton
    case row(String)
}

/// **Die Prüfnaht der Startwahl** (nur Tests und der DEBUG-Prüfstand; in der App `nil`): Jeder Baustein meldet beim
/// Zeichnen seinen Tipp-Weg, den **echten** Antwort-Weg des Dialogs („Dialog-Haken“: dieselbe Funktion, die die Knöpfe
/// „Fortsetzen“ und „Neu beginnen“ rufen), ob der Dialog offen ist, und seine Ansage. Ein Test ruft diese Wege wie ein
/// Nutzer — auch den **alten** einer ersetzten Darstellung.
@MainActor
final class StartChoiceProbe {
    struct Frame {
        let place: StartChoicePlace
        /// Die gesprochene Ansage des Bedienelements (VoiceOver).
        let announcement: String
        let requiresChoice: Bool
        let tap: () -> Void
        /// Der Antwort-Weg, den **diese Darstellung** dem Dialog gab (mit der Kennung ihrer Öffnung erfasst).
        let answer: (PlaybackResumePolicy) -> Void
        /// Was „Abbrechen“ bewirkt: Der Dialog schließt, ohne zu antworten.
        let cancel: () -> Void
        let isOpen: () -> Bool
        /// Ist das Bedienelement gerade bedienbar? Die Naht ruft `tap` auch an einem inaktiven Knopf; Tests prüfen den
        /// Zustand deshalb hier (B-974).
        var isEnabled = true
    }

    private(set) var latest: [StartChoicePlace: Frame] = [:]
    /// Wie oft jedes Bedienelement gemeldet hat.
    private(set) var observations: [StartChoicePlace: Int] = [:]

    func observe(_ frame: Frame) {
        latest[frame.place] = frame
        observations[frame.place, default: 0] += 1
    }
}

extension EnvironmentValues {
    /// Die Prüfnaht der Startwahl; in der App `nil`.
    @Entry var startChoiceProbe: StartChoiceProbe?
}
