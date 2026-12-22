#if DEBUG
import Foundation
import IPTVModels
import IPTVPlayerSession

/// Nur DEBUG, nur für Abnahme und UI-Tests (B-907, Plan A8): Ein lokaler Testanbieter liefert für **jede**
/// Serienfolge feste Marken, damit der Knopf „Überspringen“/„Nächste Folge“ in der Demo-Playlist ohne den echten
/// Dienst erscheint (PR 5 verdrahtet ihn erst).
///
/// Auslöser ist ausschließlich das Startargument `-UITestEpisodeSegments YES`; jeder andere Wert und jeder
/// gespeicherte Wert tut nichts (Muster `UITestStoreFixture`). Der Block steht nicht im Release-Build: kein
/// Argument-String, kein Code, kein Weg dorthin.
///
/// Marken: Intro 10–70 s; Abspann ab Dauer minus 180 s bis zum Ende. Der Anbieter kennt die Dauer nicht aus der
/// Anfrage und liest sie deshalb über `durationSource` von der laufenden Engine (bis zu 10 s Geduld). Bei Folgen
/// bis 360 s gibt es keinen Abspann, weil er in der zweiten Hälfte beginnen muss (`SkipSegmentPolicy`).
enum UITestEpisodeSegments {
    static let argument = "-UITestEpisodeSegments"
    static let enablingValue = "YES"

    /// Liest nur die Startargumente, nie `UserDefaults`: Dort läge auch ein gespeicherter Wert gleichen Namens.
    static func isRequested(in arguments: [String]) -> Bool {
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
            return false
        }
        return arguments[index + 1] == enablingValue
    }

    /// Die festen Marken für eine Folge der gegebenen Dauer (`nil`: unbekannt, dann nur das Intro).
    static func marks(duration: TimeInterval?) -> EpisodeSegments {
        var outro: SkipSegment?
        if let duration, duration.isFinite, duration > 360 {
            outro = SkipSegment(kind: .outro, start: duration - 180, end: duration)
        }
        return EpisodeSegments(
            intro: SkipSegment(kind: .intro, start: 10, end: 70),
            outro: outro
        )
    }

    /// Der Zugang für die Sitzung, oder `nil` ohne Startargument. Ohne Serien-IMDb-Nummer (`nil`): kein Netz.
    @MainActor
    static func access(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        durationSource: @escaping @MainActor @Sendable () -> TimeInterval?
    ) -> EpisodeSegmentsAccess? {
        guard isRequested(in: arguments) else { return nil }
        return EpisodeSegmentsAccess(provider: Provider(durationSource: durationSource), seriesIMDbID: { nil })
    }

    /// Fake-Anbieter nach dem Ticket-Protokoll: liefert nur über die versiegelte `EpisodeSegmentDelivery`, mit der
    /// Freigabe der Sitzung und der gemeinsamen Stillhalte-Sperre.
    struct Provider: EpisodeSegmentProviding {
        let durationSource: @MainActor @Sendable () -> TimeInterval?
        /// Wartezeit auf die Dauer (Takt und Versuche); bei den Tests auf null gesetzt.
        var pollInterval: Duration = .milliseconds(500)
        var maximumPolls = 20

        func segments(
            for request: EpisodeSegmentRequest, permit: EpisodeSegmentFetchPermit
        ) async -> EpisodeSegmentDelivery {
            var duration = await durationSource()
            var polls = 0
            while duration == nil, polls < maximumPolls, permit.isValid, !Task.isCancelled {
                polls += 1
                try? await Task.sleep(for: pollInterval)
                duration = await durationSource()
            }
            let quiesce = ActivityQuiesce.shared
            return EpisodeSegmentDelivery(
                segments: UITestEpisodeSegments.marks(duration: duration),
                permit: permit, quiesce: quiesce, epoch: quiesce.epoch
            )
        }
    }
}
#endif
