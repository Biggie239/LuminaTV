import Testing
import Foundation
import IPTVEPG
@testable import IPTVPresentation

/// Welche Teile eine Rasterzelle zeigt und wie sie angesagt wird (B-878).
@Suite struct EPGGridCellPresentationTests {
    private let midnight = Date(timeIntervalSince1970: 1_700_006_400)
    private func at(_ minutes: Double) -> Date { midnight.addingTimeInterval(minutes * 60) }
    private func range(_ from: Double, _ to: Double) -> Range<Date> { at(from)..<at(to) }
    private func cell(
        _ programme: GridProgramme, clipped: Range<Date>? = nil, now: Date
    ) -> EPGGridCellPresentation {
        EPGGridCellPresentation.make(
            segment: .programme(programme, range: clipped ?? programme.start..<programme.stop),
            laneHasProgrammes: true, at: now
        )
    }
    private let film = GridProgramme(
        title: "Film",
        start: Date(timeIntervalSince1970: 1_700_006_400 + 3600),
        stop: Date(timeIntervalSince1970: 1_700_006_400 + 7200)
    )

    @Test func aRunningProgrammeShowsRemainingTimeAndProgress() {
        let presentation = cell(film, now: at(75)) // 15 von 60 Minuten
        #expect(presentation.kind == .programme)
        #expect(presentation.isRunning)
        #expect(presentation.state == .running)
        #expect(presentation.remainingMinutes == 45)
        #expect(presentation.progress == 0.25)
        #expect(presentation.timeRange == film.start..<film.stop)
        #expect(presentation.activation == .startChannel)
        #expect(presentation.isFocusable && presentation.isAccessibilityElement)
        #expect(presentation.speechOrder == [.title, .timeRange, .state(.running)])
    }

    @Test func remainingMinutesRoundUpAndNeverShowZero() {
        #expect(cell(film, now: at(119.5)).remainingMinutes == 1)
        #expect(cell(film, now: at(60)).remainingMinutes == 60)
        #expect(cell(film, now: at(60)).progress == 0)
    }

    @Test func aProgrammeStartingExactlyNowIsRunningAndOneEndingNowIsPast() {
        #expect(cell(film, now: film.start).isRunning)
        let ended = cell(film, now: film.stop)
        #expect(!ended.isRunning)
        #expect(ended.state == .past)
    }

    @Test func aPastProgrammeShowsTimesButNoBarOrRemainingTime() {
        let presentation = cell(film, now: at(200))
        #expect(!presentation.isRunning)
        #expect(presentation.remainingMinutes == nil && presentation.progress == nil)
        #expect(presentation.timeRange != nil)
        #expect(presentation.activation == .showInfo)
        #expect(presentation.speechOrder == [.title, .timeRange, .state(.past)])
    }

    @Test func anUpcomingProgrammeOpensTheInfo() {
        let presentation = cell(film, now: at(10))
        #expect(presentation.state == .upcoming)
        #expect(presentation.activation == .showInfo)
        #expect(presentation.speechOrder.last == .state(.upcoming))
    }

    @Test func clippedProgrammesKeepTheirRealTimesAndFlagBothEdges() {
        let presentation = cell(film, clipped: range(70, 100), now: at(80))
        #expect(presentation.timeRange == film.start..<film.stop)
        #expect(presentation.isClippedAtStart)
        #expect(presentation.isClippedAtEnd)
        #expect(!cell(film, now: at(80)).isClippedAtStart)
    }

    @Test func aGapContainingNowSaysNoProgrammeInfoAndStartsTheChannel() {
        let presentation = EPGGridCellPresentation.make(
            segment: .gap(range(0, 100)), laneHasProgrammes: true, at: at(50)
        )
        #expect(presentation.kind == .gapContainingNow)
        #expect(presentation.showsNoProgrammeInfoLabel)
        #expect(!presentation.showsNoProgrammeDataLabel)
        #expect(presentation.activation == .startChannel)
        #expect(presentation.isFocusable && presentation.isAccessibilityElement)
        #expect(presentation.speechOrder == [.noProgrammeInfo, .state(.running)])
        #expect(!presentation.isRunning)
    }

    @Test func otherGapsAreSilentFillers() {
        for gap in [range(0, 40), range(60, 100)] {
            let presentation = EPGGridCellPresentation.make(
                segment: .gap(gap), laneHasProgrammes: true, at: at(50)
            )
            #expect(presentation.kind == .filler)
            #expect(presentation.activation == .none)
            #expect(!presentation.isFocusable && !presentation.isAccessibilityElement)
            #expect(presentation.speechOrder.isEmpty)
        }
    }

    @Test func aChannelWithoutEPGIsOneStartableEmptyLane() {
        let presentation = EPGGridCellPresentation.make(
            segment: .gap(range(0, 720)), laneHasProgrammes: false, at: at(50)
        )
        #expect(presentation.kind == .channelWithoutEPG)
        #expect(presentation.showsNoProgrammeDataLabel)
        #expect(!presentation.showsNoProgrammeInfoLabel)
        #expect(presentation.activation == .startChannel)
        #expect(presentation.speechOrder == [.noProgrammeData])
    }

    @Test func aChannelWithoutEPGStaysStartableWhenNowIsOutsideTheWindow() {
        let presentation = EPGGridCellPresentation.make(
            segment: .gap(range(0, 720)), laneHasProgrammes: false, at: at(5000)
        )
        #expect(presentation.kind == .channelWithoutEPG)
        #expect(presentation.isFocusable)
        #expect(presentation.state == nil)
    }

    // MARK: - Zweitaktion (B-890)

    @Test func onlyARunningProgrammeOffersTheInfoAsSecondaryAction() {
        #expect(cell(film, now: at(75)).secondaryActivation == .showInfo)
        #expect(cell(film, now: at(10)).secondaryActivation == .none)
        #expect(cell(film, now: at(200)).secondaryActivation == .none)
    }

    @Test func gapsFillersAndEmptyLanesHaveNoSecondaryAction() {
        let gapNow = EPGGridCellPresentation.make(segment: .gap(range(0, 100)), laneHasProgrammes: true, at: at(50))
        let filler = EPGGridCellPresentation.make(segment: .gap(range(0, 40)), laneHasProgrammes: true, at: at(50))
        let empty = EPGGridCellPresentation.make(segment: .gap(range(0, 720)), laneHasProgrammes: false, at: at(50))
        #expect(gapNow.secondaryActivation == .none)
        #expect(filler.secondaryActivation == .none)
        #expect(empty.secondaryActivation == .none)
    }
}
