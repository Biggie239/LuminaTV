import Foundation
import IPTVModels
import Testing
@testable import IPTVDesignSystem

/// B-904 PR 3, Nutzerentscheid 2026-11-30: Ein vorliegendes, aber „zu kleines“ Anbieterlogo steht
/// sofort, solange die Icon-Entscheidung offen ist — kein leeres Feld mehr. Ist das Icon deutlich
/// besser, folgt genau ein Wechsel.
@MainActor
@Suite struct ChannelLogoProvisionalTests {
    /// Lädt das Anbieterlogo in den Speicher (samt Kachelton), ohne einen Leser zu fragen.
    private func warmProvider(_ fixture: IconFixture) async {
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        _ = await fixture.store.load(url: fixture.providerURL, requiredPixelSize: fixture.request().requiredPixelSize)
    }

    @Test func aSmallProviderWithAnUnreadIconAddressStandsProvisionally() async {
        let fixture = IconFixture()
        await warmProvider(fixture)
        guard case let .provisional(logo) = fixture.store.snapshot(for: fixture.request()) else {
            Issue.record("kein vorläufiges Anbieterlogo")
            return
        }
        #expect(logo.image.width == 100)
        #expect(fixture.reader.calls == 0, "der synchrone Stand fragt nie")
    }

    @Test func aKnownIconThatIsNotLocalKeepsTheProviderProvisional() async {
        let fixture = IconFixture()
        await warmProvider(fixture)
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: fixture.store.iconEpoch)
        guard case .provisional = fixture.store.snapshot(for: fixture.request()) else {
            Issue.record("kein vorläufiges Anbieterlogo")
            return
        }
    }

    /// Das vorläufige Bild ist keine Entscheidung: Die Auflösung fragt weiter und liefert den
    /// Aufwärtswechsel.
    @Test func theProvisionalLogoStillLeadsToTheOneUpgrade() async throws {
        let fixture = IconFixture()
        await warmProvider(fixture)
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)

        let resolution = await fixture.store.resolve(fixture.request())
        #expect(ResolvedShape(resolution) == .provider(width: 100, followUp: .loadIcon))
        guard case let .show(_, _, followUp?) = resolution else { return }
        #expect(await fixture.store.follow(followUp, for: fixture.request()) != nil)
        #expect(fixture.reader.calls == 1)
    }

    /// Ohne Icon in der Programmdatei wird das vorläufige Anbieterlogo endgültig.
    @Test func withoutAnIconTheProviderBecomesFinal() async {
        let fixture = IconFixture()
        await warmProvider(fixture)
        fixture.reader.answers[fixture.key] = fixture.answer(nil)
        #expect(ResolvedShape(await fixture.store.resolve(fixture.request())) == .provider(width: 100, followUp: nil))
        guard case .logo(_, .provider) = fixture.store.snapshot(for: fixture.request()) else {
            Issue.record("Anbieterlogo nicht endgültig")
            return
        }
    }

    /// Eine gemerkte Icon-Wahl zeigt beim Wiedererscheinen nicht vorläufig den Anbieter (Sichtregel 5).
    @Test func aRememberedIconChoiceIsNeverProvisional() async throws {
        let fixture = IconFixture()
        await warmProvider(fixture)
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: epoch)
        let version = try #require(fixture.store.iconEntries[fixture.key]?.version)
        let choiceKey = try #require(fixture.request().choiceKey())
        fixture.store.remember(.icon(fixture.iconURL, cause: .tooSmall), for: choiceKey, epoch: epoch, entryVersion: version)
        guard case .pending = fixture.store.snapshot(for: fixture.request()) else {
            Issue.record("gemerkte Icon-Wahl zeigt den Anbieter")
            return
        }
    }
}
