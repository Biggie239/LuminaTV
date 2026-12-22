import CoreGraphics
import SwiftUI
import Testing
import IPTVDesignSystem
import IPTVPlayerSession
@testable import IPTVPlayer_iOS

@Suite struct ArrangementVisibilityHostedTests {
    @Test func autoHideAppliesWhenTheScreenIsFlat() {
        #expect(ArrangementControlsVisibility.showsControls(controlsVisible: true, foldActive: false))
        #expect(ArrangementControlsVisibility.showsControls(controlsVisible: false, foldActive: false) == false)
    }

    @Test func aFoldKeepsControlsVisible() {
        #expect(ArrangementControlsVisibility.showsControls(controlsVisible: false, foldActive: true))
        #expect(ArrangementControlsVisibility.showsControls(controlsVisible: true, foldActive: true))
    }

    @Test func aHingeSplitCountsAsFold() {
        #expect(DuoFoldSignal.isHingeSplit(
            slot: CGSize(width: 400, height: 600),
            outer: CGSize(width: 800, height: 600)
        ))
        #expect(DuoFoldSignal.isHingeSplit(
            slot: CGSize(width: 800, height: 300),
            outer: CGSize(width: 800, height: 600)
        ))
    }

    @Test func aSmallerSlotOnBothAxesIsNotAFold() {
        #expect(DuoFoldSignal.isHingeSplit(
            slot: CGSize(width: 400, height: 300),
            outer: CGSize(width: 800, height: 600)
        ) == false)
    }

    @Test func aModestlyNarrowerFullHeightSlotIsNotAFold() {
        #expect(DuoFoldSignal.isHingeSplit(
            slot: CGSize(width: 560, height: 600),
            outer: CGSize(width: 800, height: 600)
        ) == false)
    }

    @Test func aReportedDivisionCountsEvenWhenTheSlotIsFull() {
        #expect(DuoFoldSignal.isActive(
            divisionReported: true,
            slot: CGSize(width: 800, height: 600),
            outer: CGSize(width: 800, height: 600)
        ))
        #expect(DuoFoldSignal.isActive(
            divisionReported: false,
            slot: CGSize(width: 800, height: 600),
            outer: CGSize(width: 800, height: 600)
        ) == false)
    }

    @Test func aClosedOrFullyOpenHingeIsNotAFold() {
        let half = CGSize(width: 400, height: 600)
        let full = CGSize(width: 800, height: 600)
        for pose in [DuoHingePose.closed, .fullyOpen] {
            #expect(DuoFoldSignal.isActive(
                divisionReported: true,
                slot: half,
                outer: full,
                pose: pose
            ) == false)
        }
    }

    @Test func aPartialHingeIsAFoldEvenWhenTheSlotIsFull() {
        #expect(DuoFoldSignal.isActive(
            divisionReported: false,
            slot: CGSize(width: 800, height: 600),
            outer: CGSize(width: 800, height: 600),
            pose: .partial
        ))
    }
}

/// B-891 PR 4: Das iPhone/iPad-Overlay für „laufende Sendung von vorn". Ohne `archive` bleibt alles
/// wie vor B-891; zeitversetzt ist der Senderblock eingefroren und nicht antippbar.
@MainActor
@Suite struct PhonePlayerArchiveOverlayHostedTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func overlay(_ mode: ArchiveControlsState.Mode?) -> PhonePlayerOverlay {
        PhonePlayerOverlay.archivePreview(mode: mode, scrub: .constant(754), now: now)
    }

    @Test func withoutArchiveNothingChanges() {
        let plain = overlay(nil)
        #expect(!plain.isTimeShifted)
        #expect(plain.archive == nil)
        #expect(plain.liveAccessibilityLabel == "Das Erste HD")
    }

    @Test func offerKeepsTheLiveState() {
        let offered = overlay(.offered)
        #expect(!offered.isTimeShifted)
        #expect(offered.archiveScrubberValue(position: 10, duration: 100) == nil)
    }

    @Test func timeShiftFreezesTheProgrammeAndBlocksProgrammeInfo() throws {
        let shifted = overlay(.timeShifted)
        let archive = try #require(shifted.archive)
        #expect(shifted.isTimeShifted)
        #expect(!shifted.liveCanOpenProgrammeInfo)
        #expect(shifted.timeShiftedProgrammeLine(archive).hasPrefix("Tagesschau extra · "))
        #expect(shifted.liveAccessibilityLabel.contains("Tagesschau extra"))
        #expect(shifted.archiveScrubberValue(position: 754, duration: 2_700) != nil)
    }

    @Test func liveOverlayWithoutLiveFlagIsNeverTimeShifted() {
        var shifted = overlay(.timeShifted)
        shifted = PhonePlayerOverlay(
            title: shifted.title, categoryLabel: "Film", isLive: false, time: nil, playbackState: .playing,
            gravity: .fit, isTrackSheetOpen: false, isChannelListOpen: false, isProgrammeInfoOpen: false,
            onOpenProgrammeInfo: nil, zapController: nil, liveEPGStore: nil, liveLookup: nil,
            liveLogoURLFallback: nil, liveEPGIconFallback: nil, posterURL: nil, onDismiss: {}, onTogglePlayback: {},
            onSkipBackward: {}, onSkipForward: {}, onGravityCycle: {}, scrubBinding: .constant(0),
            onScrubEditingChanged: { _ in }, onScrubBeganAt: { _ in }, onScrubMovedTo: { _ in },
            onScrubDragEnded: {}, onOpenTrackSheet: nil, onOpenChannelList: nil, archive: shifted.archive
        )
        #expect(!shifted.isTimeShifted)
    }

    @Test func archiveFailureOffersReturnToLive() {
        #expect(PlayerFailure.archiveUnavailable.isArchiveUnavailable)
        #expect(!PlayerFailure.liveStreamUnavailable.isArchiveUnavailable)
    }
}

/// B-901: Die Zeitzeile unter der Spulleiste bleibt bei jeder Schriftgröße einzeilig.
///
/// R9-2: **Ersetzt die Fassung mit Festbreitenschrift** (`timeLabelMaxFontSize` 32 pt, `monospacedSystemFont`) durch
/// Tabellenziffern (`monospacedDigitSystemFont`, Rolle „Klein“ am Textstil caption1, Deckel bei `accessibility3`).
/// Dieselbe Zusage: „9:59:59“ und „−9:59:59“ passen bei 375 pt nebeneinander. Zuordnung:
/// `longestTimesFitSideBySideAtTheCap` → gleichnamig; `capLeavesNonAccessibilitySizesUntouched` → gleichnamig.
/// Das Auslegen am gerenderten Overlay (alle Schriftstufen) prüft `PhonePlayerChromeMeasureHostedTests.timesFitAt375`.
@MainActor @Suite struct PhonePlayerTimeRowHostedTests {
    /// Schmalstes iPhone im Hochformat (375 pt) abzüglich der Ränder der Bedienung (`PlayerChromeMetrics`).
    private let narrowestRowWidth: CGFloat = 375 - 2 * PlayerChromeMetrics(windowWidth: 375).margin

    /// Rolle „Klein“ (12 pt, Textstil caption1) in der Stufe `accessibility3` — der Deckel der Zeitzeile.
    private var capSize: CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge)
        return UIFontMetrics(forTextStyle: .caption1).scaledValue(for: 12, compatibleWith: traits)
    }

    private func width(_ text: String, size: CGFloat, weight: UIFont.Weight) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)]).width
    }

    @Test func capIsAccessibilityThree() {
        #expect(PhonePlayerOverlay.timeLabelMaxTypeSize == .accessibility3)
    }

    /// Längste realistische Angaben („9:59:59" / „−9:59:59") plus Mindestabstand des Spacers.
    @Test func longestTimesFitSideBySideAtTheCap() {
        let needed = width("9:59:59", size: capSize, weight: .semibold) + width("−9:59:59", size: capSize, weight: .regular) + 8
        #expect(needed <= narrowestRowWidth)
    }

    /// Der Deckel greift erst bei Bedienungshilfe-Größen; bis XXXL wächst die Zeit wie bisher.
    @Test func capLeavesNonAccessibilitySizesUntouched() {
        let traits = UITraitCollection(preferredContentSizeCategory: .extraExtraExtraLarge)
        let scaled = UIFontMetrics(forTextStyle: .caption1).scaledValue(for: 12, compatibleWith: traits)
        #expect(scaled <= capSize)
    }
}
