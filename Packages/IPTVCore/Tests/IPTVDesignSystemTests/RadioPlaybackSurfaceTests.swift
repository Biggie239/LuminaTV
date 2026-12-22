import Foundation
import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// B-893 Teil 3: Radio-Fläche des Players und Abzeichen — die Entscheidungen als reine Funktionen.
@Suite("Radio-Fläche und Abzeichen")
struct RadioPlaybackSurfaceTests {
    @Test func logoNurMitBrauchbarerAdresse() throws {
        let url = try #require(URL(string: "https://h.example/logo.png"))
        #expect(RadioSurfaceContent.make(logoURL: "https://h.example/logo.png") == .logo(url))
        #expect(RadioSurfaceContent.make(logoURL: "  https://h.example/logo.png \n") == .logo(url))
        #expect(RadioSurfaceContent.make(logoURL: "http://h.example/logo.png") != .symbol)
    }

    @Test(arguments: [nil, "", "   ", "kein link", "ftp://h/logo.png", "file:///logo.png", "/lokal/logo.png"] as [String?])
    func ohneLogoDasSymbol(raw: String?) {
        #expect(RadioSurfaceContent.make(logoURL: raw) == .symbol)
    }

    @Test func abzeichenZeigtDasWortNurBisZurBedienungshilfeGroesse() {
        #expect(RadioBadge.showsTextLabel(for: .large))
        #expect(RadioBadge.showsTextLabel(for: .xxxLarge))
        #expect(!RadioBadge.showsTextLabel(for: .accessibility1))
        #expect(!RadioBadge.showsTextLabel(for: .accessibility5))
    }

    // MARK: - Einkleidung (B-898 R9-5, N8)

    @Test func plaettchenNurFuerEinLogoDasAufSchwarzVerschwaende() {
        // Die Radio-Fläche gilt immer dunkel: nur dunkle Logos auf durchsichtigem Grund bekommen ein Plättchen.
        #expect(ChannelLogoTone.darkOnClear.plate(for: .dark) != nil)
        #expect(ChannelLogoTone.lightOnClear.plate(for: .dark) == nil)
        #expect(ChannelLogoTone.neutral.plate(for: .dark) == nil)
    }

    @Test func kleinesLogoBleibtWegenDesSchaerfeDeckelsKlein() {
        let slot = RadioLogoFigure.slot(field: CGSize(width: 200, height: 200), radius: Radius.touch)
        // 120 × 60 Pixel bei 3 Pixeln je Punkt: höchstens 2 Pixel je Quellpixel, also 80 × 40 pt statt 180 × 90.
        let small = ChannelLogoLayout.displaySize(
            pixelSize: CGSize(width: 120, height: 60), slot: slot, onPlate: false, displayScale: 3
        )
        #expect(small == CGSize(width: 80, height: 40))
        // Ein großes Logo füllt das Feld, auf dem Plättchen abzüglich des Einzugs.
        let large = ChannelLogoLayout.displaySize(
            pixelSize: CGSize(width: 800, height: 800), slot: slot, onPlate: true, displayScale: 3
        )
        #expect(large == CGSize(width: 168, height: 168))
    }

    @Test func logofeldFolgtDerPlattform() {
        let touch = RadioLogoFigure.slot(field: CGSize(width: 200, height: 200), radius: Radius.touch)
        let tv = RadioLogoFigure.slot(field: CGSize(width: 360, height: 360), radius: Radius.tv)
        #expect(touch.plateInset == 16 && tv.plateInset == 16)
        #expect(touch.plateRadius == Radius.touch.card && tv.plateRadius == Radius.tv.card)
        #expect(touch.clipRadius == Radius.touch.small && tv.clipRadius == Radius.tv.small)
    }
}
