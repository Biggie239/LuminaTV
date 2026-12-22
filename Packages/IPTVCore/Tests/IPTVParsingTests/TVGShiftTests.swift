import Testing
@testable import IPTVParsing

@Suite struct TVGShiftTests {
    @Test(arguments: [
        ("+1", 3600), ("1", 3600), ("-2", -7200), ("1.5", 5400), ("1,5", 5400),
        ("-0.5", -1800), ("0", 0), ("+0", 0), ("-0.0", 0), ("  +2  ", 7200), ("14", 50_400), ("-14", -50_400), ("+1.", 3600)
    ])
    func rechnetStundenInSekunden(text: String, erwartet: Int) {
        #expect(TVGShift.seconds(fromAttribute: text) == erwartet)
    }

    @Test(arguments: [
        nil, "", "   ", "abc", "1h", "1e1", "0x10", "inf", "nan", ".", "+", "1.2.3",
        "1;5", "14.01", "-15", "100", "+-1"
    ] as [String?])
    func ignoriertUnsinn(text: String?) {
        #expect(TVGShift.seconds(fromAttribute: text) == nil)
    }
}
