import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-4 (A6 nach K7): **Nur das Sitzungsergebnis `.next` darf eine Übernahme versuchen.** Die Tabelle des Urteils über
/// das Ende einer Archivdatei, über die Stellen des Abschnitts, die Grenze von 15 s, ein offenes Sprungziel, das Sendungsende
/// und die erschöpfte Schleifenbremse.
@Suite("Archiv – Wann ein Ende zu einer Übernahme führen darf (A6)")
struct ArchiveTakeoverEligibilityTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var segment: ArchiveTimeline.Segment { .init(start: start, minutes: 28) }
    private var now: Date { start.addingTimeInterval(3 * 3_600) }
    private var programmeEnd: Date { start.addingTimeInterval(2 * 3_600) }

    private func outcome(
        place: TimeInterval, seekTarget: TimeInterval? = nil, history: ArchiveTimeline.RefetchHistory = .init(),
        programmeEnd: Date? = nil
    ) -> ArchiveTimeline.ContinuationOutcome {
        var history = history
        return ArchiveTimeline.continuation(
            after: segment,
            place: .init(seekTarget: seekTarget.map { start.addingTimeInterval($0) }, lastPlace: start.addingTimeInterval(place)),
            now: now, programmeEnd: programmeEnd ?? self.programmeEnd, history: &history
        )
    }

    private func isNext(_ outcome: ArchiveTimeline.ContinuationOutcome) -> Bool {
        if case .next = outcome { true } else { false }
    }

    @Test("`.next` genau dann, wenn die Stelle höchstens 15 s vor dem Abschnittsende liegt — für jede Stelle des Abschnitts")
    func nextOnlyWithinTolerance() {
        let length = segment.duration
        for seconds in stride(from: 0.0, through: length, by: 5) {
            let remaining = length - seconds
            #expect(isNext(outcome(place: seconds)) == (remaining <= ArchiveTimeline.naturalEndTolerance), "\(remaining) s vor dem Ende")
        }
        #expect(isNext(outcome(place: length - 14.9)))
        #expect(isNext(outcome(place: length - 15)))
        #expect(!isNext(outcome(place: length - 15.1)))
    }

    @Test("Ein offenes Sprungziel hat Vorrang vor der letzten Stelle")
    func seekTargetWins() {
        let length = segment.duration
        #expect(!isNext(outcome(place: length - 2, seekTarget: 600)), "Stelle spät, Ziel früh")
        #expect(isNext(outcome(place: 100, seekTarget: length - 3)), "Stelle früh, Ziel nahe am Ende")
    }

    @Test("Das Sendungsende ergibt Live, nie `.next`")
    func programmeEndIsNotNext() {
        let ended = outcome(place: segment.duration - 2, programmeEnd: segment.end)
        #expect(ended == .backToLive)
    }

    @Test("Erschöpfte Schleifenbremse: derselbe vorzeitige Abriss an derselben Stelle ergibt `.failed`, nie `.next`")
    func exhaustedLoopBrakeIsFailed() {
        var history = ArchiveTimeline.RefetchHistory()
        let place = start.addingTimeInterval(600)
        var results: [ArchiveTimeline.ContinuationOutcome] = []
        for _ in 0..<4 {
            results.append(ArchiveTimeline.continuation(
                after: segment, place: .init(seekTarget: nil, lastPlace: place), now: now, programmeEnd: programmeEnd, history: &history
            ))
        }
        #expect(!results.contains { isNext($0) })
        #expect(results.contains(.failed))
    }

    @Test("Rückkehr zu Live und Fehler haben ihren eigenen Abschluss: weder `.refetch` noch `.failed` ist `.next`")
    func otherOutcomesAreNotNext() {
        #expect(!isNext(.backToLive))
        #expect(!isNext(.failed))
        #expect(!isNext(.refetch(segmentStart: start, rest: 0)))
    }
}
