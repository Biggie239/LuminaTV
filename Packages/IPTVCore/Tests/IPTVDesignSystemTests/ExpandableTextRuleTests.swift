import CoreGraphics
import Testing
@testable import IPTVDesignSystem

/// Regeln des aufklappbaren Beschreibungstextes (B-898 R5b, Plan R5 3.1): „mehr“ nur bei echtem Überlauf,
/// höchstens vier Zeilen. Die Beschreibung steht immer unter dem Kopf (Nutzerentscheid 2026-11-23); der
/// frühere Sonderfall neben dem Plakat entfällt.
@Suite("ExpandableText — Regeln (B-898 R5b)")
struct ExpandableTextRuleTests {
    @Test func descriptionShowsAtMostFourLinesAndIsReadableWidth() {
        #expect(ExpandableTextRule.descriptionLineLimit == 4)
    }

    @Test func truncationNeedsMoreThanTheToleranceOverTheClampedHeight() {
        // Gleich hoch (oder nur Rundungsrauschen) heißt: kein Überlauf, also kein „mehr“.
        #expect(!ExpandableTextRule.isTruncated(fullHeight: 60, clampedHeight: 60))
        #expect(!ExpandableTextRule.isTruncated(fullHeight: 61, clampedHeight: 60))
        #expect(ExpandableTextRule.isTruncated(fullHeight: 61.5, clampedHeight: 60))
        #expect(ExpandableTextRule.isTruncated(fullHeight: 120, clampedHeight: 60))
        // Vor der ersten Messung (beide 0) verspricht „mehr“ nichts.
        #expect(!ExpandableTextRule.isTruncated(fullHeight: 0, clampedHeight: 0))
    }

    @Test func textIsClampedUntilItIsExpanded() {
        #expect(ExpandableTextRule.visibleLineLimit(lineLimit: 4, isExpanded: false) == 4)
        #expect(ExpandableTextRule.visibleLineLimit(lineLimit: 4, isExpanded: true) == nil)
    }

    @Test func atLeastOneLineStaysVisible() {
        #expect(ExpandableTextRule.visibleLineLimit(lineLimit: 0, isExpanded: false) == 1)
    }

    @Test func theToggleAppearsOnlyForARealOverflowOrAnOfferedCollapse() {
        // Beschreibung: „mehr“ nur bei Überlauf, nach dem Öffnen kein Knopf (es gibt kein „weniger“).
        #expect(ExpandableTextRule.showsToggle(isTruncated: true, isExpanded: false, allowsCollapse: false))
        #expect(!ExpandableTextRule.showsToggle(isTruncated: false, isExpanded: false, allowsCollapse: false))
        #expect(!ExpandableTextRule.showsToggle(isTruncated: true, isExpanded: true, allowsCollapse: false))
        // Folgenzeile: „weniger“ nach dem Öffnen, auch wenn der Text dann nicht mehr abgeschnitten ist.
        #expect(ExpandableTextRule.showsToggle(isTruncated: true, isExpanded: true, allowsCollapse: true))
        #expect(ExpandableTextRule.showsToggle(isTruncated: false, isExpanded: true, allowsCollapse: true))
    }
}
