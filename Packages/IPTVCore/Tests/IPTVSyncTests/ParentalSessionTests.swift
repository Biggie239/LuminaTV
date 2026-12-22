import Testing
@testable import IPTVSync

@Suite struct ParentalSessionTests {
    struct Row: Sendable {
        let from: ParentalSession
        let event: ParentalSession.Event
        let to: ParentalSession

        init(_ from: ParentalSession, _ event: ParentalSession.Event, _ to: ParentalSession) {
            self.from = from
            self.event = event
            self.to = to
        }
    }

    /// Jeder Zustand mal jedes Ereignis (4 × 4).
    static let transitions: [Row] = [
        Row(.noPIN, .pinVerified, .unlocked),
        Row(.noPIN, .appEnteredBackground, .noPIN),
        Row(.noPIN, .pinRemoved, .noPIN),
        Row(.noPIN, .storeUnreadable, .unavailable),

        Row(.locked, .pinVerified, .unlocked),
        Row(.locked, .appEnteredBackground, .locked),
        Row(.locked, .pinRemoved, .noPIN),
        Row(.locked, .storeUnreadable, .unavailable),

        Row(.unlocked, .pinVerified, .unlocked),
        Row(.unlocked, .appEnteredBackground, .locked),
        Row(.unlocked, .pinRemoved, .noPIN),
        Row(.unlocked, .storeUnreadable, .unavailable),

        Row(.unavailable, .pinVerified, .unavailable),
        Row(.unavailable, .appEnteredBackground, .unavailable),
        Row(.unavailable, .pinRemoved, .noPIN),
        Row(.unavailable, .storeUnreadable, .unavailable)
    ]

    @Test(arguments: transitions)
    func transition(row: Row) {
        #expect(row.from.applying(row.event) == row.to)
    }

    @Test func tableCoversEveryStateAndEvent() {
        let states: [ParentalSession] = [.noPIN, .locked, .unlocked, .unavailable]
        for state in states {
            for event in ParentalSession.Event.allCases {
                #expect(Self.transitions.contains { $0.from == state && $0.event == event })
            }
        }
        #expect(Self.transitions.count == states.count * ParentalSession.Event.allCases.count)
    }

    @Test func processStartIsLockedWhenAPINExists() {
        #expect(ParentalSession.atProcessStart(hasPIN: true) == .locked)
        #expect(ParentalSession.atProcessStart(hasPIN: false) == .noPIN)
    }

    @Test func onlyBackgroundRelocksAnOpenSession() {
        for event in ParentalSession.Event.allCases where event != .appEnteredBackground {
            #expect(ParentalSession.unlocked.applying(event) != .locked)
        }
        #expect(ParentalSession.unlocked.applying(.appEnteredBackground) == .locked)
    }
}
