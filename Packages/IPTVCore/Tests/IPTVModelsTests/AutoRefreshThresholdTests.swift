import Foundation
import Testing
@testable import IPTVModels

/// Die Schwellenstufen der automatischen Aktualisierung (B-773/B-774).
@Suite struct AutoRefreshThresholdTests {

    @Test func rawValueRoundTripsForEveryCase() {
        for threshold in AutoRefreshThreshold.allCases {
            #expect(AutoRefreshThreshold(rawValue: threshold.rawValue) == threshold)
        }
    }

    @Test func unknownRawValueFallsBackToTheFactorySetting() {
        // Dasselbe Muster wie bei jedem `@AppStorage`-Zugriff der App-Schicht
        // (`PlaybackBufferLevel(rawValue:) ?? .default`): Ein unbekannter oder gelöschter Rohwert
        // darf niemals crashen oder eine zufällige Stufe treffen.
        #expect((AutoRefreshThreshold(rawValue: "irgendwas") ?? .default) == .off)
    }

    @Test func theFactorySettingIsOff() {
        #expect(AutoRefreshThreshold.default == .off)
    }

    @Test func offHasNoInterval() {
        // `off` wird gar nicht geprüft — ein Intervall dafür wäre eine Zahl ohne Bedeutung.
        #expect(AutoRefreshThreshold.off.interval == nil)
    }

    @Test func theFourDurationsAreExactMultiplesOfADay() {
        let day: TimeInterval = 86_400
        #expect(AutoRefreshThreshold.hours24.interval == 1 * day)
        #expect(AutoRefreshThreshold.days2.interval == 2 * day)
        #expect(AutoRefreshThreshold.days4.interval == 4 * day)
        #expect(AutoRefreshThreshold.days7.interval == 7 * day)
    }
}
