import Testing
import Foundation
@testable import IPTVPresentation

/// Bewertungsfrage ab dem dritten Nutzungstag, höchstens einmal je Version.
@Suite struct ReviewPromptPolicyTests {
    private let kalender: Calendar = {
        var kalender = Calendar(identifier: .gregorian)
        kalender.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return kalender
    }()

    private func tag(_ jahr: Int, _ monat: Int, _ tag: Int, stunde: Int = 12) -> Date {
        kalender.date(from: DateComponents(year: jahr, month: monat, day: tag, hour: stunde))!
    }

    @Test func fragtErstAmDrittenNutzungstag() {
        var regel = ReviewPromptPolicy()

        regel.recordUsage(on: tag(2026, 10, 1), calendar: kalender)
        #expect(!regel.shouldPrompt(appVersion: "1.2"))
        regel.recordUsage(on: tag(2026, 10, 5), calendar: kalender)
        #expect(!regel.shouldPrompt(appVersion: "1.2"))
        regel.recordUsage(on: tag(2026, 10, 6), calendar: kalender)
        #expect(regel.shouldPrompt(appVersion: "1.2"))
    }

    @Test func mehrfacheNutzungAmSelbenTagZaehltEinmal() {
        var regel = ReviewPromptPolicy()

        regel.recordUsage(on: tag(2026, 10, 1, stunde: 8), calendar: kalender)
        regel.recordUsage(on: tag(2026, 10, 1, stunde: 20), calendar: kalender)
        regel.recordUsage(on: tag(2026, 10, 1, stunde: 23), calendar: kalender)

        #expect(regel.usageDayCount == 1)
        #expect(!regel.shouldPrompt(appVersion: "1.2"))
    }

    /// Start am 2. Tag um 23:30, Player-Schließen am 3. Tag um 00:30
    /// ohne Wechsel in den Hintergrund — das sind drei Nutzungstage.
    @Test func sitzungUeberMitternachtZaehltDenNeuenTag() {
        var regel = ReviewPromptPolicy()
        regel.recordUsage(on: tag(2026, 10, 1), calendar: kalender)
        regel.recordUsage(on: tag(2026, 10, 2, stunde: 23), calendar: kalender)

        let spaeter = kalender.date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 0, minute: 30))!

        let faellig = regel.isDue(on: spaeter, calendar: kalender, appVersion: "1.2")

        #expect(faellig)
        #expect(regel.usageDayCount == 3)
    }

    @Test func fragtJeVersionNurEinmal() {
        var regel = ReviewPromptPolicy(usageDayCount: 3, lastUsageDay: "2026-10-6")

        regel.markPrompted(appVersion: "1.2")
        #expect(!regel.shouldPrompt(appVersion: "1.2"))
        #expect(regel.shouldPrompt(appVersion: "1.2.1"))
    }

    @Test func zustandUeberlebtDieAblage() throws {
        var regel = ReviewPromptPolicy()
        regel.recordUsage(on: tag(2026, 10, 1), calendar: kalender)
        regel.markPrompted(appVersion: "1.1")

        let gelesen = try JSONDecoder().decode(
            ReviewPromptPolicy.self,
            from: JSONEncoder().encode(regel)
        )

        #expect(gelesen == regel)
    }
}
