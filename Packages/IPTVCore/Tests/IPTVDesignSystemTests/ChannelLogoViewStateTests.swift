import CoreGraphics
import Foundation
import IPTVModels
import Testing
@testable import IPTVDesignSystem

/// B-904 PR 2: was die Logo-Ansicht zeigt und wer es ändern darf (Sichtregeln 3–5).
@MainActor
@Suite struct ChannelLogoViewStateTests {
    typealias State = ChannelLogoViewState

    private static func logo(_ width: Int) throws -> ChannelLogoStore.Logo {
        let image = try #require(ChannelLogoTestImages.image(width: width, height: 10, fill: TestRGB(0, 0, 0), coverage: 1))
        return ChannelLogoStore.Logo(image: image, tone: .neutral)
    }

    private let key = EPGIconKey(sourceID: UUID(), channelID: "a", channelNames: [])
    private var first: State.Identity { State.Identity(url: URL(string: "https://a.example/1.png"), epgIcon: key) }
    private var second: State.Identity { State.Identity(url: URL(string: "https://a.example/2.png"), epgIcon: key) }

    @Test func onlyTheCurrentIdentityIsShown() throws {
        var state = State()
        state.show(try Self.logo(10), origin: .provider, for: first)
        #expect(state.shown(for: first) != nil)
        #expect(state.shown(for: second) == nil)
    }

    /// Ein Größenwechsel startet einen neuen Lauf derselben Identität; er darf ein sichtbares Icon
    /// nicht auf das Anbieterlogo zurücksetzen.
    @Test func aVisibleIconStaysUntilTheNextAppearance() throws {
        var state = State()
        state.show(try Self.logo(10), origin: .icon, for: first)
        #expect(!state.show(try Self.logo(20), origin: .provider, for: first))
        #expect(state.shown(for: first)?.origin == .icon)
    }

    @Test func atMostOneUpgradePerIdentity() throws {
        var state = State()
        state.show(try Self.logo(10), origin: .provider, for: first)
        #expect(state.upgrade(to: try Self.logo(20), for: first))
        #expect(!state.upgrade(to: try Self.logo(30), for: first), "nie über einem Icon")
        // Neuer Lauf (Größenwechsel) liefert wieder den Anbieter: abgelehnt, das Icon bleibt.
        #expect(!state.show(try Self.logo(10), origin: .provider, for: first))
        #expect(state.shown(for: first)?.logo.image.width == 20)
    }

    @Test func showingAnIconOverTheProviderCountsAsTheOneUpgrade() throws {
        var state = State()
        state.show(try Self.logo(10), origin: .provider, for: first)
        #expect(state.show(try Self.logo(20), origin: .icon, for: first))
        #expect(!state.upgrade(to: try Self.logo(30), for: first))
    }

    @Test func anUpgradeForAnotherIdentityIsRejected() throws {
        var state = State()
        state.show(try Self.logo(10), origin: .provider, for: first)
        #expect(!state.upgrade(to: try Self.logo(20), for: second))
        #expect(state.shown(for: first)?.origin == .provider)
    }

    @Test func aNewIdentityStartsFresh() throws {
        var state = State()
        state.show(try Self.logo(10), origin: .icon, for: first)
        #expect(state.show(try Self.logo(20), origin: .provider, for: second))
        #expect(state.upgrade(to: try Self.logo(30), for: second))
    }

    @Test func aFailureOnlyCountsForItsIdentity() throws {
        var state = State()
        state.fail(for: first)
        #expect(state.hasFailed(first))
        #expect(!state.hasFailed(second))
        state.show(try Self.logo(10), origin: .provider, for: first)
        #expect(!state.hasFailed(first))
    }

    @Test func onlyTheLatestRunMayWrite() {
        let runs = ChannelLogoRuns()
        let old = runs.begin()
        let current = runs.begin()
        #expect(!runs.isCurrent(old))
        #expect(runs.isCurrent(current))
    }

    /// Nachtrag A3: Der Schlüssel gehört zur Gleichheit der Ansicht.
    @Test func theViewEqualityKnowsTheKey() {
        let slot = ChannelLogoSlot(width: 72, height: 48, plateInset: 4, plateRadius: 8, clipRadius: 4)
        let other = EPGIconKey(sourceID: UUID(), channelID: "a", channelNames: [])
        let one = ChannelLogoView(urlString: "https://a.example/1.png", name: "Eins", slot: slot, epgIcon: key)
        let two = ChannelLogoView(urlString: "https://a.example/1.png", name: "Eins", slot: slot, epgIcon: other)
        let plain = ChannelLogoView(urlString: "https://a.example/1.png", name: "Eins", slot: slot)
        #expect(one != two)
        #expect(one != plain)
        #expect(one == ChannelLogoView(urlString: "https://a.example/1.png", name: "Eins", slot: slot, epgIcon: key))
    }
}
