import CoreGraphics
import Testing
@testable import IPTVPlayback

// Wert-Typ fürs Track-Menü: Identität über die Kennung (Text, B-930 D1).
@Test func mediaTrackChoiceIdentity() {
    let track = MediaTrackChoice(id: "2", name: "Deutsch")
    #expect(track.id == "2")
    #expect(track.name == "Deutsch")
}

// B-470: Doppeltipp verlässt feste Ratios und springt nur Einpassen ↔ Füllen.
@Test func fitFillToggleLeavesRatioAndStretch() {
    #expect(VideoGravity.fit.fitFillToggled == .fill)
    #expect(VideoGravity.fill.fitFillToggled == .fit)
    #expect(VideoGravity.ratio16to9.fitFillToggled == .fill)
    #expect(VideoGravity.ratio4to3.fitFillToggled == .fill)
    #expect(VideoGravity.ratio21to9.fitFillToggled == .fill)
    #expect(VideoGravity.stretch.fitFillToggled == .fill)
}

// B-470: VLC-Button-Zyklus — nur klar unterscheidbare Modi (kein Strecken).
@Test func fullButtonCycleOrder() {
    #expect(VideoGravity.fit.nextButtonMode(supportsFixedRatios: true) == .ratio4to3)
    #expect(VideoGravity.ratio4to3.nextButtonMode(supportsFixedRatios: true) == .ratio16to9)
    #expect(VideoGravity.ratio16to9.nextButtonMode(supportsFixedRatios: true) == .ratio21to9)
    #expect(VideoGravity.ratio21to9.nextButtonMode(supportsFixedRatios: true) == .fill)
    #expect(VideoGravity.fill.nextButtonMode(supportsFixedRatios: true) == .fit)
}

// B-470: AVKit-Spiegel nur Fit/Fill (kein Format-Button).
@Test func simpleButtonCycleIsFitFillOnly() {
    #expect(VideoGravity.fit.nextButtonMode(supportsFixedRatios: false) == .fill)
    #expect(VideoGravity.fill.nextButtonMode(supportsFixedRatios: false) == .fit)
    #expect(VideoGravity.stretch.nextButtonMode(supportsFixedRatios: false) == .fit)
}

@Test func fixedAspectRatioStrings() {
    #expect(VideoGravity.ratio16to9.fixedAspectRatioString == "16:9")
    #expect(VideoGravity.ratio4to3.fixedAspectRatioString == "4:3")
    #expect(VideoGravity.ratio21to9.fixedAspectRatioString == "21:9")
    #expect(VideoGravity.fit.fixedAspectRatioString == nil)
    #expect(VideoGravity.fill.fixedAspectRatioString == nil)
    #expect(VideoGravity.stretch.fixedAspectRatioString == nil)
}

// B-470 / B-422: Crop-String kürzt das Drawable-Seitenverhältnis für VLC.
@Test func cropRatioIsTheNumberPairOfTheCropString() {
    #expect(VideoCropGeometry.cropRatio(for: CGSize(width: 1_920, height: 1_080)) == CropRatio(numerator: 16, denominator: 9))
    #expect(VideoCropGeometry.cropRatio(for: CGSize(width: 393, height: 852)) == CropRatio(numerator: 131, denominator: 284))
}

@Test(arguments: [
    CGSize(width: 0, height: 100), CGSize(width: 100, height: 0.5), CGSize(width: -1, height: 100),
    CGSize(width: CGFloat.infinity, height: 100), CGSize(width: CGFloat.nan, height: 100),
    CGSize(width: 5_000_000_000, height: 100)
])
func cropRatioRejectsInvalidBounds(size: CGSize) {
    #expect(VideoCropGeometry.cropRatio(for: size) == nil)
}

@Test func cropStringReducesAspectRatio() {
    #expect(VideoCropGeometry.cropString(for: CGSize(width: 1_920, height: 1_080)) == "16:9")
    #expect(VideoCropGeometry.cropString(for: CGSize(width: 393, height: 852)) == "131:284")
}

@Test(arguments: [
    CGSize.zero,
    CGSize(width: 0, height: 180),
    CGSize(width: 320, height: 0),
    CGSize(width: CGFloat.infinity, height: 180),
    CGSize(width: 320, height: CGFloat.nan)
])
func cropStringRejectsInvalidBounds(size: CGSize) {
    #expect(VideoCropGeometry.cropString(for: size) == nil)
}
