import Foundation
import Testing
@testable import IPTVPlayback

@Suite("Archiv-Zeitrechnung (B-891)")
struct ArchiveTimelineTests {
    typealias Timeline = ArchiveTimeline
    /// Ein fester Nullpunkt an einer vollen Minute (1,8 Mrd. s sind durch 60 teilbar).
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    // MARK: Konstanten

    @Test("Konstanten laut Plan (R4: Abstand + 3 Minuten = 300 s)")
    func constants() {
        #expect(Timeline.safetyMargin == 120)
        #expect(Timeline.liveEdge == 300)
        #expect(Timeline.minimumRunTime == 300)
        #expect(Timeline.maximumSegmentMinutes == 240)
        #expect(Timeline.naturalEndTolerance == 15)
        #expect(Timeline.endClearance == 5)
    }

    // MARK: Abschnitt bilden

    @Test("Abschnitt: Start abgerundet, Ende = letzte volle Minute vor jetzt minus 120 s")
    func segmentBasics() {
        // Start 10 s nach der Minute, jetzt 30 min 45 s später: 30:45 - 120 s = 28:45 -> 28:00.
        let outcome = Timeline.segment(from: at(10), reference: at(1845), programmeEnd: at(7200))
        #expect(outcome == .segment(.init(start: at(0), minutes: 28)))
    }

    @Test("Abschnitt: Länge = Minutenzahl, Ende ergibt sich daraus")
    func segmentLengthIsMinutes() {
        let outcome = Timeline.segment(from: at(0), reference: at(600), programmeEnd: at(7200))
        guard case .segment(let segment) = outcome else { Issue.record("kein Abschnitt"); return }
        #expect(segment.minutes == 8)
        #expect(segment.duration == 480)
        #expect(segment.end == at(480))
    }

    @Test("Abschnitt: genau 60 s Aufzeichnung ergeben eine Minute, 59 s keinen")
    func segmentEmptyBoundary() {
        let end = at(7200)
        #expect(Timeline.segment(from: at(0), reference: at(180), programmeEnd: end) == .segment(.init(start: at(0), minutes: 1)))
        #expect(Timeline.segment(from: at(0), reference: at(179), programmeEnd: end) == .empty)
        #expect(Timeline.segment(from: at(0), reference: at(100), programmeEnd: at(7200)) == .empty)
    }

    @Test("Abschnitt: höchstens bis zum Sendungsende")
    func segmentCappedAtProgrammeEnd() {
        let outcome = Timeline.segment(from: at(0), reference: at(5000), programmeEnd: at(1800))
        #expect(outcome == .segment(.init(start: at(0), minutes: 30)))
    }

    @Test("Abschnitt: Beginn am oder nach dem Sendungsende -> Sendung zu Ende")
    func segmentProgrammeEnded() {
        #expect(Timeline.segment(from: at(1800), reference: at(5000), programmeEnd: at(1800)) == .programmeEnded)
        #expect(Timeline.segment(from: at(2400), reference: at(5000), programmeEnd: at(1800)) == .programmeEnded)
    }

    @Test("Abschnitt: 240-Minuten-Deckel bei Sendung länger als das Archiv-Fenster erlaubt")
    func segmentCappedAt240() {
        let far = 20 * 3600.0
        let outcome = Timeline.segment(from: at(0), reference: at(far), programmeEnd: at(far * 2))
        #expect(outcome == .segment(.init(start: at(0), minutes: 240)))
        // Knapp darunter und genau am Deckel
        #expect(Timeline.segment(from: at(0), reference: at(240 * 60 + 120), programmeEnd: at(far * 2)) == .segment(.init(start: at(0), minutes: 240)))
        #expect(Timeline.segment(from: at(0), reference: at(240 * 60 + 119), programmeEnd: at(far * 2)) == .segment(.init(start: at(0), minutes: 239)))
    }

    @Test("Abschnitt: Beginn nach dem Bezugszeitpunkt ist leer, nicht negativ")
    func segmentStartInFuture() {
        #expect(Timeline.segment(from: at(1000), reference: at(500), programmeEnd: at(7200)) == .empty)
    }

    // MARK: Nächster Abschnitt zum Öffnungszeitpunkt

    @Test("Folgeabschnitt: beginnt am Ende des aktuellen")
    func nextStartsAtCurrentEnd() {
        let current = Timeline.Segment(start: at(0), minutes: 10)
        let outcome = Timeline.nextSegment(after: current, openedAt: at(1500), programmeEnd: at(7200))
        // 1500 - 120 = 1380 s = 23 min -> 13 Minuten ab Minute 10.
        #expect(outcome == .segment(.init(start: at(600), minutes: 13)))
    }

    @Test("Folgeabschnitt: gleichmäßig wächst die Länge nicht; Dauerbetrieb bleibt gleich lang")
    func nextSteadyState() {
        // A: 0..5 min, geöffnet bei 7:00 -> B bis (420-120)=300 s -> Länge 0 = leer.
        let a = Timeline.Segment(start: at(0), minutes: 5)
        #expect(Timeline.nextSegment(after: a, openedAt: at(420), programmeEnd: at(7200)) == .empty)
        // Geöffnet bei 8:00 -> bis 360 s = 6 min -> eine Minute.
        #expect(Timeline.nextSegment(after: a, openedAt: at(480), programmeEnd: at(7200)) == .segment(.init(start: at(300), minutes: 1)))
    }

    @Test("Folgeabschnitt: Dauerbetrieb über mehrere Abschnitte gleich lang und lückenlos")
    func steadyStateChain() {
        // A: 0..5 min, geöffnet bei 7:00 (A.end = 7:00 - 120 s). Jede weitere Öffnung kommt genau
        // eine Abschnittslänge später – gleichmäßige Wiedergabe ohne Pause.
        let a = Timeline.Segment(start: at(0), minutes: 5)
        guard case .segment(let b) = Timeline.nextSegment(after: a, openedAt: at(420 + 300), programmeEnd: at(7200)),
              case .segment(let c) = Timeline.nextSegment(after: b, openedAt: at(420 + 600), programmeEnd: at(7200))
        else { Issue.record("Folgeabschnitt fehlt"); return }
        #expect(b.minutes == 5)
        #expect(c.minutes == 5)
        #expect(b.start == a.end)
        #expect(c.start == b.end)
    }

    @Test("Folgeabschnitt: wechselnde Öffnungszeitpunkte über die Minutengrenze")
    func nextAcrossMinuteBoundary() {
        let a = Timeline.Segment(start: at(0), minutes: 10)
        // Bis 59,9 s nach der Minute gleiche Länge, ab voller Minute eine mehr.
        let lengths = [839.0, 840.0, 899.0, 900.0].map { opened -> Int? in
            if case .segment(let next) = Timeline.nextSegment(after: a, openedAt: at(opened), programmeEnd: at(7200)) {
                return next.minutes
            }
            return nil
        }
        // (opened - 120) / 60 - 10: 839 -> 11,98 -> 1; 840 -> 12 -> 2; 899 -> 12,98 -> 2; 900 -> 13 -> 3
        #expect(lengths == [1, 2, 2, 3])
    }

    @Test("Folgeabschnitt: Minutenverlust, wenn früher geöffnet wird als das Ende von A")
    func nextMinuteLossWhenOpenedEarlier() {
        let a = Timeline.Segment(start: at(0), minutes: 10)
        let lateOpen = Timeline.nextSegment(after: a, openedAt: at(900), programmeEnd: at(7200))
        let earlyOpen = Timeline.nextSegment(after: a, openedAt: at(900 - 20), programmeEnd: at(7200))
        #expect(lateOpen == .segment(.init(start: at(600), minutes: 3)))
        #expect(earlyOpen == .segment(.init(start: at(600), minutes: 2)))
    }

    @Test("Folgeabschnitt: Sendungsende ohne B, auch wenn der Rest unter einer Minute liegt")
    func nextProgrammeEnded() {
        let a = Timeline.Segment(start: at(0), minutes: 30)
        #expect(Timeline.nextSegment(after: a, openedAt: at(9000), programmeEnd: at(1800)) == .programmeEnded)
        #expect(Timeline.nextSegment(after: a, openedAt: at(9000), programmeEnd: at(1830)) == .programmeEnded)
    }

    @Test("Folgeabschnitt: leerer Folgeabschnitt, kurzer Folgeabschnitt, 240-Minuten-Deckel")
    func nextEmptyShortCapped() {
        let a = Timeline.Segment(start: at(0), minutes: 10)
        #expect(Timeline.nextSegment(after: a, openedAt: at(720), programmeEnd: at(7200)) == .empty)
        #expect(Timeline.nextSegment(after: a, openedAt: at(780), programmeEnd: at(7200)) == .segment(.init(start: at(600), minutes: 1)))
        let big = Timeline.nextSegment(after: a, openedAt: at(40 * 3600), programmeEnd: at(80 * 3600))
        #expect(big == .segment(.init(start: at(600), minutes: 240)))
    }

    // MARK: Sprung einordnen

    private var sixty: Timeline.Segment { .init(start: t0, minutes: 60) }

    @Test("Sprung in der Datei: Messbeispiel Position 0,5 einer 60-Minuten-Datei = 30 Minuten")
    func seekInFileMeasuredExample() {
        let now = at(4 * 3600)
        let outcome = Timeline.classify(target: at(1800), in: sixty, now: now)
        #expect(outcome == .inFile(position: 0.5, offset: 1800))
    }

    @Test("Sprung in der Datei: Anfang eingeschlossen, Ende ausgeschlossen")
    func seekInFileEdges() {
        let now = at(4 * 3600)
        #expect(Timeline.classify(target: at(0), in: sixty, now: now) == .inFile(position: 0, offset: 0))
        // Ziel 2 s vor dem Dateiende wird auf 5 s Abstand geklemmt.
        let clamped = Timeline.classify(target: at(3598), in: sixty, now: now)
        #expect(clamped == .inFile(position: 3595.0 / 3600.0, offset: 3595))
        // Genau am Dateiende liegt außerhalb.
        #expect(Timeline.classify(target: at(3600), in: sixty, now: now) == .refetch(segmentStart: at(3600), rest: 0))
    }

    @Test("Sprung außerhalb: Neuabruf ab voller Minute vor dem Ziel plus Rest unter 60 s")
    func seekOutsideRefetches() {
        let now = at(4 * 3600)
        let late = Timeline.classify(target: at(3600 + 125.5), in: sixty, now: now)
        #expect(late == .refetch(segmentStart: at(3720), rest: 5.5))
        // vor dem Dateianfang
        let seg = Timeline.Segment(start: at(600), minutes: 10)
        let early = Timeline.classify(target: at(299.25), in: seg, now: now)
        #expect(early == .refetch(segmentStart: at(240), rest: 59.25))
        // ohne geladene Datei
        let none = Timeline.classify(target: at(1000), in: nil, now: now)
        #expect(none == .refetch(segmentStart: at(960), rest: 40))
    }

    @Test("Sprung nahe Live: näher als 300 s -> Live, genau 300 s noch nicht")
    func seekNearLive() {
        let now = at(10_000)
        #expect(Timeline.classify(target: at(10_000 - 299), in: nil, now: now) == .live)
        #expect(Timeline.classify(target: at(10_000), in: nil, now: now) == .live)
        #expect(Timeline.classify(target: at(10_000 + 30), in: nil, now: now) == .live)
        if case .refetch = Timeline.classify(target: at(10_000 - 300), in: nil, now: now) {} else {
            Issue.record("genau 300 s dürfen noch nicht Live sein")
        }
        // Die Live-Kante schlägt auch eine passende Datei.
        let seg = Timeline.Segment(start: at(9000), minutes: 16)
        #expect(Timeline.classify(target: at(9800), in: seg, now: at(10_000)) == .live)
    }

    // MARK: Fortsetzung

    private func continuation(
        _ segment: Timeline.Segment, seek: TimeInterval? = nil, place: TimeInterval,
        now: TimeInterval = 4 * 3600, programmeEnd: TimeInterval = 8 * 3600,
        history: inout Timeline.RefetchHistory
    ) -> Timeline.ContinuationOutcome {
        Timeline.continuation(
            after: segment, place: .init(seekTarget: seek.map(at), lastPlace: at(place)),
            now: at(now), programmeEnd: at(programmeEnd), history: &history
        )
    }

    @Test("Fortsetzung: genau 15 s vor Abschnittsende ist natürlich, 16 s ist vorzeitig")
    func naturalEndTolerance() {
        let seg = Timeline.Segment(start: at(0), minutes: 10)
        var history = Timeline.RefetchHistory()
        let natural = continuation(seg, place: 585, history: &history)
        #expect(natural == .next(.init(start: at(600), minutes: 228)))
        let early = continuation(seg, place: 584, history: &history)
        #expect(early == .refetch(segmentStart: at(540), rest: 44))
    }

    @Test("Fortsetzung: maßgeblich ist das Sprungziel, sonst die zuletzt belegte Stelle")
    func seekTargetWins() {
        let seg = Timeline.Segment(start: at(0), minutes: 10)
        var history = Timeline.RefetchHistory()
        // Zuletzt belegte Stelle nahe am Ende, aber ein Sprung in die Mitte war anhängig.
        let result = continuation(seg, seek: 300, place: 598, history: &history)
        #expect(result == .refetch(segmentStart: at(300), rest: 0))
        // Umgekehrt: Sprungziel nahe am Ende, belegte Stelle mittendrin.
        var other = Timeline.RefetchHistory()
        let natural = continuation(seg, seek: 599, place: 100, history: &other)
        if case .next = natural {} else { Issue.record("erwartet nächster Abschnitt") }
    }

    @Test("Fortsetzung: Sendung zu Ende -> zurück zu Live")
    func continuationProgrammeEnd() {
        let seg = Timeline.Segment(start: at(0), minutes: 30)
        var history = Timeline.RefetchHistory()
        #expect(continuation(seg, place: 1799, programmeEnd: 1800, history: &history) == .backToLive)
    }

    @Test("Fortsetzung: leerer Folgeabschnitt -> zurück zu Live")
    func continuationEmptyNext() {
        let seg = Timeline.Segment(start: at(0), minutes: 10)
        var history = Timeline.RefetchHistory()
        // Jetzt = 11 min: bis 9 min aufgezeichnet, nichts nach Minute 10.
        #expect(continuation(seg, place: 599, now: 660, history: &history) == .backToLive)
    }

    @Test("Fortsetzung: Sendung länger als das Archiv, nächster Abschnitt wird gedeckelt")
    func continuationCapped() {
        let seg = Timeline.Segment(start: at(0), minutes: 240)
        var history = Timeline.RefetchHistory()
        let result = continuation(seg, place: 240 * 60 - 1, now: 20 * 3600, programmeEnd: 30 * 3600, history: &history)
        #expect(result == .next(.init(start: at(240 * 60), minutes: 240)))
    }

    @Test("Fortsetzung: zwei Neuabrufe in Folge mit unter 5 s Fortschritt -> Fehler")
    func noProgressFails() {
        let seg = Timeline.Segment(start: at(0), minutes: 10)
        var history = Timeline.RefetchHistory()
        // Erster Neuabruf: kein Vorgänger.
        if case .refetch = continuation(seg, place: 100, history: &history) {} else { Issue.record("1") }
        // Zweiter: 4 s weiter, erste „Schwäche".
        if case .refetch = continuation(seg, place: 104, history: &history) {} else { Issue.record("2") }
        // Dritter: wieder unter 5 s -> zweiter in Folge -> Fehler.
        #expect(continuation(seg, place: 108, history: &history) == .failed)
    }

    @Test("Fortsetzung: genau 5 s Fortschritt zählt als Fortschritt und setzt zurück")
    func exactlyFiveSecondsIsProgress() {
        let seg = Timeline.Segment(start: at(0), minutes: 10)
        var history = Timeline.RefetchHistory()
        _ = continuation(seg, place: 100, history: &history)
        _ = continuation(seg, place: 103, history: &history)    // schwach
        _ = continuation(seg, place: 108, history: &history)    // 5 s: Fortschritt
        if case .refetch = continuation(seg, place: 110, history: &history) {} else { Issue.record("erwartet Neuabruf") }
        #expect(continuation(seg, place: 111, history: &history) == .failed)
    }

    @Test("Fortsetzung: natürliches Ende setzt die Fortschrittsprüfung zurück")
    func naturalEndResetsHistory() {
        let seg = Timeline.Segment(start: at(0), minutes: 10)
        var history = Timeline.RefetchHistory()
        _ = continuation(seg, place: 100, history: &history)
        _ = continuation(seg, place: 101, history: &history)
        _ = continuation(seg, place: 598, history: &history)    // natürlich
        if case .refetch = continuation(seg, place: 102, history: &history) {} else { Issue.record("erwartet Neuabruf") }
        if case .refetch = continuation(seg, place: 103, history: &history) {} else { Issue.record("erwartet Neuabruf") }
    }
}

@Suite("Archiv-Angebot (B-891)")
struct ArchiveAvailabilityTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func programme(start: TimeInterval, end: TimeInterval) -> ArchiveAvailability.Programme {
        .init(start: at(start), end: at(end))
    }

    @Test("Angebot: alles erfüllt, genau 300 s gelaufen")
    func offeredAtExactMinimum() {
        let result = ArchiveAvailability.evaluate(
            archiveDays: 3, programme: programme(start: 0, end: 3600), serverTimeZoneKnown: true, now: at(300)
        )
        #expect(result == .offered)
    }

    @Test("Angebot: 299 s ist zu frisch")
    func tooFresh() {
        let result = ArchiveAvailability.evaluate(
            archiveDays: 3, programme: programme(start: 0, end: 3600), serverTimeZoneKnown: true, now: at(299)
        )
        #expect(result == .tooFresh)
    }

    @Test("Angebot: jeder fehlende Punkt einzeln")
    func eachConditionAlone() {
        let running = programme(start: 0, end: 3600)
        let now = at(1800)
        #expect(ArchiveAvailability.evaluate(archiveDays: 0, programme: running, serverTimeZoneKnown: true, now: now) == .noArchive)
        #expect(ArchiveAvailability.evaluate(archiveDays: -1, programme: running, serverTimeZoneKnown: true, now: now) == .noArchive)
        #expect(ArchiveAvailability.evaluate(archiveDays: 3, programme: nil, serverTimeZoneKnown: true, now: now) == .noRunningProgramme)
        #expect(ArchiveAvailability.evaluate(archiveDays: 3, programme: running, serverTimeZoneKnown: false, now: now) == .timeZoneUnknown)
        // Sendung noch nicht gestartet / schon beendet
        let notStarted = programme(start: 2000, end: 4000)
        let ended = programme(start: 0, end: 1800)
        #expect(ArchiveAvailability.evaluate(archiveDays: 3, programme: notStarted, serverTimeZoneKnown: true, now: now) == .noRunningProgramme)
        #expect(ArchiveAvailability.evaluate(archiveDays: 3, programme: ended, serverTimeZoneKnown: true, now: now) == .noRunningProgramme)
    }

    @Test("Angebot: Beginn genau am Rand des Archivfensters gilt, eine Sekunde davor nicht")
    func archiveWindowBoundary() {
        let day: TimeInterval = 86_400
        let now = at(10 * day)
        let end = now.addingTimeInterval(3600)
        let onEdge = ArchiveAvailability.Programme(start: now.addingTimeInterval(-2 * day), end: end)
        let beyond = ArchiveAvailability.Programme(start: now.addingTimeInterval(-2 * day - 1), end: end)
        #expect(ArchiveAvailability.evaluate(archiveDays: 2, programme: onEdge, serverTimeZoneKnown: true, now: now) == .offered)
        #expect(ArchiveAvailability.evaluate(archiveDays: 2, programme: beyond, serverTimeZoneKnown: true, now: now) == .outsideArchiveWindow)
    }
}
