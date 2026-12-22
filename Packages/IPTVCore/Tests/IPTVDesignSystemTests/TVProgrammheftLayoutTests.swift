import Testing
@testable import IPTVDesignSystem

@Suite("TVProgrammheftLayout — Platzhalter-Initial (B-882 PR 5, B-898 R6b)")
struct TVProgrammheftLayoutTests {
    /// Zog mit `ProgrammheftLayout.initial(of:)` (B-898 R5a) hierher; dieselben Fälle. Die übrigen Tests der
    /// Datei (Plakatgröße, Textbudgets) sind mit der zweigeteilten Darstellung entfallen (Zuordnung im PR).
    @Test(arguments: [("dune", "D"), ("  äpfel", "Ä"), ("1917", "1"), ("»Matrix«", "M"), ("", "·"), ("— —", "·")])
    func initialOfTitle(title: String, expected: String) {
        #expect(TVProgrammheftLayout.initial(of: title) == expected)
    }
}
