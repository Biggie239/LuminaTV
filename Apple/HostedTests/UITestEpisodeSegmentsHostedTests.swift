import Foundation
import Testing
import IPTVModels
@testable import IPTVPlayer_iOS

/// B-907 PR 4 (Plan A8): Der lokale Testanbieter reagiert nur auf das Startargument, liefert feste Marken und hält
/// das Ticket-Protokoll ein. In Release gibt es ihn nicht (`#if DEBUG`).
@Suite("Testanbieter für Abschnittsmarken (B-907)")
struct UITestEpisodeSegmentsHostedTests {

    @Test(arguments: [
        [String](),
        ["-UITestEpisodeSegments"],
        ["-UITestEpisodeSegments", "yes"],
        ["-UITestEpisodeSegments", "NO"],
        ["UITestEpisodeSegments", "YES"],
        ["YES", "-UITestEpisodeSegments"]
    ])
    func invalidOrMissingArgumentSelectsNothing(arguments: [String]) {
        #expect(!UITestEpisodeSegments.isRequested(in: ["/app"] + arguments))
    }

    @Test("Nur das genaue Startargument schaltet ihn ein")
    func exactArgumentSelectsIt() {
        #expect(UITestEpisodeSegments.isRequested(in: ["/app", "-UITestEpisodeSegments", "YES"]))
    }

    /// In einem normalen Testlauf steht das Argument nicht in der Prozessliste; ein gespeicherter Wert gleichen
    /// Namens in `UserDefaults` darf nichts bewirken.
    @MainActor
    @Test("Ohne Startargument entsteht kein Zugang")
    func noArgumentNoAccess() {
        #expect(UITestEpisodeSegments.access(arguments: ["/app"], durationSource: { 1800 }) == nil)
        #expect(UITestEpisodeSegments.access(arguments: ["/app", "-UITestEpisodeSegments", "YES"], durationSource: { 1800 }) != nil)
        #expect(!UITestEpisodeSegments.isRequested(in: ProcessInfo.processInfo.arguments))
    }

    @Test("Marken: Intro 10–70 s, Abspann ab Dauer minus 180 s")
    func fixedMarks() {
        let marks = UITestEpisodeSegments.marks(duration: 2400)
        #expect(marks.intro == SkipSegment(kind: .intro, start: 10, end: 70))
        #expect(marks.outro == SkipSegment(kind: .outro, start: 2220, end: 2400))
        #expect(marks.recap == nil)
    }

    @Test("Ohne Dauer oder bei kurzer Folge gibt es keinen Abspann")
    func noOutroWithoutUsableDuration() {
        #expect(UITestEpisodeSegments.marks(duration: nil).outro == nil)
        #expect(UITestEpisodeSegments.marks(duration: 360).outro == nil)
        #expect(UITestEpisodeSegments.marks(duration: .infinity).outro == nil)
        #expect(UITestEpisodeSegments.marks(duration: nil).intro != nil)
    }

    @Test("Lieferung nur unter gültiger Freigabe (Ticket-Protokoll)")
    func deliveryHonoursThePermit() async {
        let provider = UITestEpisodeSegments.Provider(durationSource: { 1800 }, pollInterval: .zero)
        let request = EpisodeSegmentRequest(sourceID: UUID(), streamID: "1", reference: nil)

        let permits = EpisodeSegmentPermitSource()
        let delivery = await provider.segments(for: request, permit: permits.permit())
        var received: EpisodeSegments?
        #expect(delivery.apply { received = $0 })
        #expect(received?.outro == SkipSegment(kind: .outro, start: 1620, end: 1800))

        // Widerrufen zwischen Rückkehr und Verwendung: nichts wird übernommen.
        permits.revoke()
        var ran = false
        #expect(!delivery.apply { _ in ran = true })
        #expect(!ran)
    }

    @Test("Ist die Dauer nie bekannt, kommt nur das Intro")
    func unknownDurationDeliversIntroOnly() async {
        let provider = UITestEpisodeSegments.Provider(
            durationSource: { nil }, pollInterval: .zero, maximumPolls: 2
        )
        let request = EpisodeSegmentRequest(sourceID: UUID(), streamID: "1", reference: nil)
        let delivery = await provider.segments(for: request, permit: EpisodeSegmentPermitSource().permit())
        var received: EpisodeSegments?
        delivery.apply { received = $0 }
        #expect(received?.intro != nil)
        #expect(received?.outro == nil)
    }
}
