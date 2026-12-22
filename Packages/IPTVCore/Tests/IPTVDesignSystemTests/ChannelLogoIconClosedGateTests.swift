import Foundation
import IPTVModels
import Testing
@testable import IPTVDesignSystem

/// **Rückweg Freigabeschalter** (B-905 PR 5d, Plan §22, §23.11): Ohne Epochenquelle (Schalter zu) verhält sich der
/// Icon-Merker wie auf `release/2.0`. **Diese Suite nutzt nur API, die es auch auf der Basis gibt** (`IconFixture`,
/// `resolve`, `ingest`, `invalidate`, `iconEntries`); ihre Erwartungen wurden einmal auf `origin/release/2.0`
/// @ `e8e89519e` gemessen und gelten unverändert auf dem Zweig (Messprotokoll im PR).
@MainActor
@Suite struct ChannelLogoIconClosedGateTests {
    @Test func aPositiveAnswerIsRememberedAndShownAsIcon() async throws {
        let fixture = IconFixture()
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        let shape = ResolvedShape(await fixture.store.resolve(fixture.request(useProvider: false)))
        #expect(shape == .icon(width: 216, followUp: nil))
        #expect(fixture.store.iconEntries[fixture.key]?.address == fixture.iconURL)
        #expect(fixture.reader.calls == 1)
    }

    @Test func aConfirmedNegativeAnswerIsRememberedAndShowsTheFallback() async throws {
        let fixture = IconFixture()
        fixture.reader.answers[fixture.key] = fixture.answer(nil)
        let shape = ResolvedShape(await fixture.store.resolve(fixture.request(useProvider: false)))
        #expect(shape == .fallback)
        let entry = try #require(fixture.store.iconEntries[fixture.key])
        #expect(entry.address == nil)
    }

    @Test func noAnswerIsNeverRemembered() async {
        let fixture = IconFixture()
        _ = await fixture.store.resolve(fixture.request(useProvider: false))
        #expect(fixture.store.iconEntries.isEmpty)
    }

    @Test func anEventClearsOnlyTheNamedSourceAndNilClearsAll() {
        let fixture = IconFixture()
        let other = EPGIconKey(sourceID: UUID(), channelID: "anderer-\(UUID())", channelNames: [])
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer("https://epg.example/1.png"), for: fixture.key, askedEpoch: epoch)
        fixture.store.ingest(fixture.answer("https://epg.example/2.png", generation: UUID()), for: other, askedEpoch: epoch)
        #expect(fixture.store.iconEntries.count == 2)
        fixture.store.invalidate(sourceID: fixture.source)
        #expect(fixture.store.iconEntries[fixture.key] == nil)
        #expect(fixture.store.iconEntries[other] != nil)
        fixture.store.invalidate(sourceID: nil)
        #expect(fixture.store.iconEntries.isEmpty)
    }

    @Test func anOlderReadNumberAndAnOldEpochNeverOverwrite() {
        let fixture = IconFixture()
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer("https://epg.example/neu.png", readNumber: 2), for: fixture.key, askedEpoch: epoch)
        fixture.store.ingest(fixture.answer("https://epg.example/alt.png", readNumber: 1), for: fixture.key, askedEpoch: epoch)
        #expect(fixture.store.iconEntries[fixture.key]?.address?.absoluteString == "https://epg.example/neu.png")
        fixture.store.invalidate(sourceID: fixture.source)
        fixture.store.ingest(fixture.answer("https://epg.example/spaet.png", readNumber: 3), for: fixture.key, askedEpoch: epoch)
        #expect(fixture.store.iconEntries[fixture.key] == nil)
    }

    @Test func aNewGenerationForgetsTheSourceBeforeWriting() {
        let fixture = IconFixture()
        let other = EPGIconKey(sourceID: fixture.source, channelID: "zweiter-\(UUID())", channelNames: [])
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer("https://epg.example/1.png"), for: fixture.key, askedEpoch: epoch)
        fixture.store.ingest(fixture.answer("https://epg.example/2.png", readNumber: 2, generation: UUID()), for: other, askedEpoch: epoch)
        #expect(fixture.store.iconEntries[fixture.key] == nil)
        #expect(fixture.store.iconEntries[other] != nil)
    }

    @Test func theSameGenerationKeepsTheOtherEntries() {
        let fixture = IconFixture()
        let other = EPGIconKey(sourceID: fixture.source, channelID: "zweiter-\(UUID())", channelNames: [])
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer("https://epg.example/1.png"), for: fixture.key, askedEpoch: epoch)
        fixture.store.ingest(fixture.answer(nil, readNumber: 2), for: other, askedEpoch: epoch)
        #expect(fixture.store.iconEntries.count == 2)
    }
}
