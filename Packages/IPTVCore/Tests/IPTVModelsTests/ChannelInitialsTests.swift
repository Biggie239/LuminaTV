import Testing
@testable import IPTVModels

/// B-900: Namensmuster stammen aus der Senderliste von Testanbieter A (Messung 2026-11-18), ergänzt um
/// Randfälle.
@Suite struct ChannelInitialsTests {
    @Test(arguments: [
        ("Das Erste", "DE"),
        ("RTL", "RT"),
        ("DE| SKY SPORT AUSTRIA 1 FHD*", "SS"),
        ("DE| PRIME ᴿᴬᵂ ⁶⁰ᶠᵖˢ", "PR"),
        ("ES| DAZN 1 FHD ᴿᴬᵂ", "D1"),
        ("NL| ZIGGO SPORT 5 LQ", "ZS"),
        ("- NO EVENT STREAMING - | 8K EXCLUSIVE | DE: LEAGUES FOOTBALL PPV 5", "LF"),
        ("##### MYSPORTS PPV #####", "MP"),
        ("RU| ИСТОРИЯ 2 HD", "И2"),
        ("AR| كونتاك", "كو"),
        ("Cymru Football 3", "CF"),
        ("24/7 FOR BETTER OR WORSE", "2F"),
        ("UK: BBC One HD", "BO"),
        ("ZDF HD", "ZD"),
        ("arte", "AR"),
    ])
    func initials(name: String, expected: String) {
        #expect(ChannelInitials.make(from: name) == expected)
    }

    @Test(arguments: ["", "   ", "DE|", "#####", "HD", "DE| ᴿᴬᵂ"])
    func nothingUsableGivesNil(name: String) {
        #expect(ChannelInitials.make(from: name) == nil)
    }
}
