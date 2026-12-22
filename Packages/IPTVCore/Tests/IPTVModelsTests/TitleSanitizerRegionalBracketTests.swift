import Testing
@testable import IPTVModels

/// B-725: Die Endklammer fällt ohne Länderliste. Die Sprachliste bleibt für führende Tags,
/// nackte Endkürzel und die Filter-Pillen unverändert.
struct TitleSanitizerRegionalBracketTests {
    @Test func nachgestellteRegionalklammerOhneListeFaellt() {
        #expect(TitleSanitizer.cleaned("Elle (2026) (CA)") == "Elle")
        #expect(TitleSanitizer.yearHint("Elle (2026) (CA)") == 2026)
        #expect(TitleSanitizer.cleaned("Outrageous (2025) (GB)") == "Outrageous")
        #expect(TitleSanitizer.yearHint("Outrageous (2025) (GB)") == 2025)
        #expect(TitleSanitizer.cleaned("Bis morgen bei der Arbeit! (2026) (KR)") == "Bis morgen bei der Arbeit!")
        #expect(TitleSanitizer.yearHint("Bis morgen bei der Arbeit! (2026) (KR)") == 2026)
        #expect(TitleSanitizer.cleaned("Elle (CA)") == "Elle")
        #expect(TitleSanitizer.cleaned("Elle [KR]") == "Elle")
    }

    @Test func sichtbarerTitelBehaeltDasJahr() {
        #expect(TitleSanitizer.displayTitle("Elle (2026) (CA)") == "Elle (2026)")
        #expect(TitleSanitizer.displayTitle("Outrageous (2025) (GB)") == "Outrageous (2025)")
        #expect(TitleSanitizer.displayTitle("Bis morgen bei der Arbeit! (2026) (KR)") == "Bis morgen bei der Arbeit! (2026)")
    }

    @Test func giltNurFuerDieEndklammer() {
        #expect(TitleSanitizer.cleaned("(CA) Elle") == "(CA) Elle")
        #expect(TitleSanitizer.cleaned("Elle CA") == "Elle CA")
        #expect(TitleSanitizer.cleaned("Elle (CA) (2026)") == "Elle (CA)")
        #expect(TitleSanitizer.yearHint("Elle (CA) (2026)") == 2026)
        #expect(TitleSanitizer.displayTitle("The Office (US) (2005)") == "The Office (US) (2005)")
        #expect(TitleSanitizer.cleaned("Film (The)") == "Film (The)")
        #expect(TitleSanitizer.cleaned("Film (A)") == "Film (A)")
        #expect(TitleSanitizer.cleaned("Film (ABCD)") == "Film (ABCD)")
    }
}
