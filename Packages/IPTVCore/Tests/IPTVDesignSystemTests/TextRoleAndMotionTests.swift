import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// B-898 R1: Schriftrollen (Plan 5.3) und Bewegung (5.4) sind reine Tabellen — hier festgenagelt.
@Suite("Leinwand — Schrift und Bewegung")
struct TextRoleAndMotionTests {
    @Test("Nennwerte iPhone/iPad und feste Werte Apple TV aus 5.3")
    func sizes() {
        // Je Rolle: iPhone/iPad-Nennwert, Apple-TV-Wert.
        let table: [TextRole: [CGFloat]] = [
            .display: [34, 76], .pageTitle: [34, 57], .rowTitle: [20, 38], .lineTitle: [17, 29],
            .body: [17, 29], .description: [15, 29], .meta: [13, 25], .small: [12, 25], .mini: [11, 25]
        ]
        #expect(table.count == TextRole.allCases.count)
        for (role, sizes) in table {
            #expect(role.spec.touchPoints == sizes[0], "\(role)")
            #expect(role.spec.tvPoints == sizes[1], "\(role)")
        }
    }

    @Test("Auf dem Apple TV steht nichts unter 25 pt")
    func tvFloor() {
        for role in TextRole.allCases { #expect(role.spec.tvPoints >= 25, "\(role)") }
    }

    @Test("Display ist sehr fett und Expanded, die Überzeile halbfett in Versalien; sonst keine Versalien")
    func styles() {
        #expect(TextRole.display.spec.weight == .heavy && TextRole.display.spec.isExpanded)
        #expect(TextRole.small.spec.weight == .semibold && TextRole.small.spec.isUppercased)
        for role in TextRole.allCases where role != .small { #expect(!role.spec.isUppercased, "\(role)") }
        for role in TextRole.allCases where role != .display { #expect(!role.spec.isExpanded, "\(role)") }
    }

    @Test("Display: höchstens 2 Zeilen, schrumpft bis 80 %")
    func displayLimits() {
        #expect(TextRole.displayLineLimit == 2)
        #expect(TextRole.displayMinimumScaleFactor == 0.8)
    }

    @Test("Jede Rolle hängt auf iPhone/iPad an einem Textstil (wächst mit Dynamic Type)")
    func dynamicTypeStyles() {
        #expect(TextRole.display.textStyle == .largeTitle)
        #expect(TextRole.rowTitle.textStyle == .title3)
        #expect(TextRole.lineTitle.textStyle == .headline)
        #expect(TextRole.description.textStyle == .subheadline)
        #expect(TextRole.meta.textStyle == .footnote)
        #expect(TextRole.small.textStyle == .caption)
        #expect(TextRole.mini.textStyle == .caption2)
    }

    @Test("Bewegung: Dauern aus 5.4, Überblendung bleibt bei reduzierter Bewegung, Druck nicht")
    func motion() {
        #expect(Motion.focusPress == 0.15)
        #expect(Motion.fade == 0.25)
        #expect(Motion.stageCrossfade == 0.4)
        #expect(Motion.stageRotationInterval == 7)
        #expect(Motion.catalogStageInterval == 4)
        #expect(Motion.catalogStageCrossfade == 0.8)
        #expect(Motion.focusPressAnimation(reduceMotion: true) == nil)
        #expect(Motion.focusPressAnimation(reduceMotion: false) != nil)
    }

    @Test("Fortschrittsring B-970: Drehung und Atmen im eigenen Takt, Schließen kürzer als die Bereit-Anzeige")
    func ringMotion() {
        #expect(Motion.ringRotation == 2.8)
        #expect(Motion.ringBreath == 2.1)
        // Verschiedene Takte, damit der Bogen sich nicht immer an derselben Stelle dehnt.
        #expect(Motion.ringRotation != Motion.ringBreath)
        #expect(Motion.ringClose == 0.4)
        // „Quelle ist bereit“ steht rund 0,6 s; der Haken kommt nach dem Ausblenden des Glyphs
        // (Verzögerung und Einblenden je `fade`) und muss davor fertig sein.
        #expect(max(Motion.ringCloseShort, Motion.fade * 2) < 0.6)
        #expect(Motion.stagePulse == 1.6)
    }
}
