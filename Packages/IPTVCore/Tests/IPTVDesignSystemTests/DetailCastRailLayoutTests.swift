import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// Besetzungsreihe der Detailseiten (B-898 R5b, Plan R5 3.1 und 5): stabile Identität auch bei gleichen
/// Namen, senkrechte Liste ab den Bedienungshilfe-Größen.
@Suite("DetailCastRailLayout (B-898 R5b)")
struct DetailCastRailLayoutTests {
    @Test func equalNamesGetDistinctStableIDs() {
        let ids = DetailCastRailLayout.ids(forNames: ["Alex Kim", "Sam Lee", "Alex Kim", "Alex Kim"])
        #expect(Set(ids).count == 4)
        // Die Kennung hängt am Namen und seinem Vorkommen, nicht an der Stelle: Fügt sich davor jemand
        // anderes ein, behalten die übrigen ihre Kennung (kein Neuaufbau der ganzen Reihe).
        let shifted = DetailCastRailLayout.ids(forNames: ["Neu", "Alex Kim", "Sam Lee", "Alex Kim", "Alex Kim"])
        #expect(Array(shifted.dropFirst()) == ids)
    }

    @Test func emptyCastHasNoIDs() {
        #expect(DetailCastRailLayout.ids(forNames: []).isEmpty)
    }

    @Test func theRailBecomesAVerticalListFromTheAccessibilitySizes() {
        let sizes: [DynamicTypeSize] = [.xSmall, .large, .xxxLarge]
        for size in sizes { #expect(!DetailCastRailLayout.usesVerticalList(dynamicTypeSize: size), "\(size)") }
        let big: [DynamicTypeSize] = [.accessibility1, .accessibility3, .accessibility5]
        for size in big { #expect(DetailCastRailLayout.usesVerticalList(dynamicTypeSize: size), "\(size)") }
    }

    @Test func circleDiameterFollowsTheWindowWidthClass() {
        #expect(DetailCastRailLayout.circleDiameter(widthClass: .s) == 56)
        for widthClass in [GridMetrics.WidthClass.m, .l, .xl] {
            #expect(DetailCastRailLayout.circleDiameter(widthClass: widthClass) == 64)
        }
    }

    @Test func accessibilityLabelNamesTheRoleWhenThereIsOne() {
        #expect(DetailCastRailLayout.accessibilityLabel(name: "Alex Kim", role: "Sarah") == "Alex Kim, Sarah")
        #expect(DetailCastRailLayout.accessibilityLabel(name: "Alex Kim", role: nil) == "Alex Kim")
        #expect(DetailCastRailLayout.accessibilityLabel(name: "Alex Kim", role: "") == "Alex Kim")
    }

    /// Abnahmebefund (R5b): Der Kreis bleibt fest, die Initialen skalierten mit und wurden zu „…“.
    /// Sie hören bei der größten Standardstufe auf zu wachsen; der Name daneben trägt die Information.
    @Test func initialsStopScalingAtTheLargestStandardSize() {
        #expect(CastInitials.largestTypeSize == .xxxLarge)
    }
}
