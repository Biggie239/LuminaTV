import Foundation
import IPTVModels
import Testing
@testable import IPTVDesignSystem

/// B-904 PR 2: Auswahl Anbieterlogo gegen EPG-Icon im Speicher — Sichtregeln aus Plan §3 und je
/// Rücklauf aus §4 ein Test.
@MainActor
@Suite struct ChannelLogoIconStoreTests {
    typealias Store = ChannelLogoStore

    private func resolve(_ fixture: IconFixture, _ request: Store.LogoRequest) async -> (ResolvedShape, Store.LogoFollowUp?) {
        let resolution = await fixture.store.resolve(request)
        if case let .show(_, _, followUp) = resolution { return (ResolvedShape(resolution), followUp) }
        return (ResolvedShape(resolution), nil)
    }

    // MARK: Ohne Icon-Weg bitgleich

    @Test func withoutKeyTheReaderAndTheIconPathAreNeverTouched() async {
        let fixture = IconFixture()
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        let request = Store.LogoRequest(url: fixture.providerURL, epgIcon: nil, slot: fixture.slot, displayScale: 3)
        let (shape, _) = await resolve(fixture, request)
        #expect(shape == .provider(width: 100, followUp: nil))
        #expect(fixture.reader.calls == 0)
        #expect(await fixture.iconNet.total == 0)
    }

    @Test func withoutReaderTheKeyChangesNothing() async {
        let fixture = IconFixture(withReader: false)
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        let (shape, _) = await resolve(fixture, fixture.request())
        #expect(shape == .provider(width: 100, followUp: nil))
        #expect(fixture.reader.calls == 0)
        #expect(await fixture.iconNet.total == 0)
    }

    // MARK: Regel

    @Test func aSufficientProviderNeverAsksTheReader() async {
        let fixture = IconFixture()
        await fixture.providerNet.set(fixture.providerURL, IconFixture.largeLogo)
        let (shape, _) = await resolve(fixture, fixture.request())
        #expect(shape.isProvider)
        #expect(fixture.reader.calls == 0)
        #expect(await fixture.iconNet.total == 0)
    }

    @Test func theSameAddressIsNotLoadedASecondTime() async {
        let fixture = IconFixture()
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.providerURL.absoluteString)
        let (shape, _) = await resolve(fixture, fixture.request())
        #expect(shape == .provider(width: 100, followUp: nil))
        #expect(await fixture.iconNet.total == 0)
        #expect(await fixture.providerNet.count(fixture.providerURL) == 1)
    }

    /// Sichtregeln 2, 3 und 5: Anbieter sofort, Icon danach genau einmal, beim Wiedererscheinen
    /// direkt der Gewinner.
    @Test func aTooSmallProviderShowsFirstAndTheBetterIconFollowsOnce() async throws {
        let fixture = IconFixture()
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)

        let (first, followUp) = await resolve(fixture, fixture.request())
        #expect(first == .provider(width: 100, followUp: .loadIcon))
        let upgrade = try #require(followUp)
        #expect(await fixture.store.follow(upgrade, for: fixture.request()) != nil)

        let (again, _) = await resolve(fixture, fixture.request())
        #expect(again.isIcon)
        #expect(again.followUpKind == nil)
        if case .logo(_, .icon) = fixture.store.snapshot(for: fixture.request()) {} else {
            Issue.record("Wiedererscheinen zeigt nicht synchron das Icon")
        }
        #expect(fixture.reader.calls == 1)
        #expect(await fixture.iconNet.count(fixture.iconURL) == 1)
    }

    @Test func bothSmallKeepsTheProviderAndLoadsNothingAgain() async throws {
        let fixture = IconFixture()
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        await fixture.iconNet.set(fixture.iconURL, IconFixture.slightlyBiggerLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)

        let (_, followUp) = await resolve(fixture, fixture.request())
        #expect(await fixture.store.follow(try #require(followUp), for: fixture.request()) == nil)
        let choice = fixture.store.validChoice(for: try #require(fixture.request().choiceKey()))
        #expect(choice?.kind == .providerStays)
        let (again, _) = await resolve(fixture, fixture.request())
        #expect(again == .provider(width: 100, followUp: nil))
        #expect(await fixture.iconNet.count(fixture.iconURL) == 1)
    }

    @Test func aDeadIconRemembersNoChoice() async throws {
        let fixture = IconFixture()
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        let (_, followUp) = await resolve(fixture, fixture.request())
        #expect(await fixture.store.follow(try #require(followUp), for: fixture.request()) == nil)
        #expect(fixture.store.validChoice(for: try #require(fixture.request().choiceKey())) == nil)
        let (again, _) = await resolve(fixture, fixture.request())
        #expect(again.isProvider)
    }

    @Test func withoutProviderTheIconStandsInOrTheInitials() async {
        let fixture = IconFixture()
        await fixture.iconNet.set(fixture.iconURL, IconFixture.smallLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        let (shape, _) = await resolve(fixture, fixture.request(useProvider: false))
        #expect(shape == .icon(width: 100, followUp: nil))

        let other = IconFixture()
        other.reader.answers[other.key] = other.answer(nil)
        let (none, _) = await resolve(other, other.request(useProvider: false))
        #expect(none == .fallback)
    }

    /// Sichtregel 6: Nach Ablauf des Anbieter-Merkers bleibt die Kachel beim Icon; erst das
    /// nächste Erscheinen zeigt den zurückgekehrten Anbieter.
    @Test func aReturningProviderOnlyCountsFromTheNextAppearance() async throws {
        let fixture = IconFixture()
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)

        let (dead, _) = await resolve(fixture, fixture.request())
        #expect(dead.isIcon)
        let choiceKey = try #require(fixture.request().choiceKey())
        #expect(fixture.store.validChoice(for: choiceKey)?.kind == .icon(fixture.iconURL, cause: .providerUnavailable))

        fixture.store.preheater.failedUntil[fixture.providerURL] = nil
        await fixture.providerNet.set(fixture.providerURL, IconFixture.largeLogo)
        let (stillIcon, retry) = await resolve(fixture, fixture.request())
        #expect(stillIcon.isIcon)
        #expect(stillIcon.followUpKind == .retryProvider)
        #expect(await fixture.store.follow(try #require(retry), for: fixture.request()) == nil)
        #expect(fixture.store.validChoice(for: choiceKey) == nil)

        let (back, _) = await resolve(fixture, fixture.request())
        #expect(back.isProvider)
    }

    @Test func aFailedProviderRetryKeepsTheChoice() async throws {
        let fixture = IconFixture()
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        _ = await resolve(fixture, fixture.request())
        fixture.store.preheater.failedUntil[fixture.providerURL] = nil
        let (_, retry) = await resolve(fixture, fixture.request())
        #expect(await fixture.store.follow(try #require(retry), for: fixture.request()) == nil)
        #expect(fixture.store.validChoice(for: try #require(fixture.request().choiceKey())) != nil)
    }

    /// E11: Das Urteil fällt je Fläche.
    @Test func theJudgementIsPerField() async throws {
        let fixture = IconFixture()
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        let tiny = ChannelLogoSlot(width: 36, height: 24, plateInset: 4, plateRadius: 8, clipRadius: 4)
        let (small, _) = await resolve(fixture, fixture.request(slot: tiny))
        #expect(small.isProvider, "100 × 41 reicht für 36 × 24 bei @3 (Faktor 1,08)")
        let (wide, followUp) = await resolve(fixture, fixture.request())
        #expect(wide.followUpKind == .loadIcon)
        #expect(await fixture.store.follow(try #require(followUp), for: fixture.request()) != nil)
    }

}

/// Rückläufe (§4) und Grenze (§5 Nr. 11).
extension ChannelLogoIconStoreTests {
    // MARK: Rückläufe (§4)

    @Test func anAnswerAfterInvalidationIsDropped() {
        let fixture = IconFixture()
        let epoch = fixture.store.iconEpoch
        fixture.store.invalidate(sourceID: fixture.source)
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: epoch)
        #expect(fixture.store.iconEntries[fixture.key] == nil)
    }

    /// Die überholte Antwort A wird verworfen; die Entscheidung beginnt einmal neu und liest B.
    @Test func aWaitingAnswerAfterInvalidationIsDroppedEndToEnd() async throws {
        let fixture = IconFixture()
        let iconB = try #require(URL(string: "https://epg.example/b-\(UUID()).png"))
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        fixture.reader.holds = true
        let task = Task { @MainActor in ResolvedShape(await fixture.store.resolve(fixture.request())) }
        while fixture.reader.waiting == 0 { await Task.yield() }
        fixture.store.invalidate(sourceID: nil)
        fixture.reader.answers[fixture.key] = fixture.answer(iconB.absoluteString, readNumber: 2)
        fixture.reader.release()
        #expect(await task.value == .provider(width: 100, followUp: .loadIcon))
        #expect(fixture.reader.calls == 2)
        #expect(fixture.store.iconEntries[fixture.key]?.address == iconB)
    }

    @Test func aCancelledAskerWritesNothing() async {
        let fixture = IconFixture()
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        fixture.reader.holds = true
        let task = Task { @MainActor in ResolvedShape(await fixture.store.resolve(fixture.request())) }
        while fixture.reader.waiting == 0 { await Task.yield() }
        task.cancel()
        fixture.reader.release()
        #expect(await task.value == .cancelled)
        #expect(fixture.store.iconEntries[fixture.key] == nil)
    }

    @Test func noAnswerIsNeverRememberedButNoneIs() {
        let fixture = IconFixture()
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(EPGIconAnswer(outcome: .noAnswer, generation: nil, readNumber: 0), for: fixture.key, askedEpoch: epoch)
        #expect(fixture.store.iconEntries[fixture.key] == nil)
        fixture.store.ingest(fixture.answer(nil), for: fixture.key, askedEpoch: epoch)
        #expect(fixture.store.iconEntries[fixture.key]?.address == nil)
        #expect(fixture.store.iconEntries[fixture.key] != nil)
    }

    /// Antworten erreichen den Speicher nicht zwingend in Lesereihenfolge.
    @Test func anOlderReadArrivingLateIsDroppedAndDoesNotRestoreItsGeneration() {
        let fixture = IconFixture()
        let epoch = fixture.store.iconEpoch
        let other = EPGIconKey(sourceID: fixture.source, channelID: "b-\(UUID())", channelNames: [])
        let newGeneration = UUID()
        fixture.store.ingest(fixture.answer("https://epg.example/neu.png", readNumber: 2, generation: newGeneration),
                             for: fixture.key, askedEpoch: epoch)
        fixture.store.ingest(fixture.answer("https://epg.example/alt.png", readNumber: 1), for: other, askedEpoch: epoch)
        #expect(fixture.store.iconEntries[other] == nil)
        #expect(fixture.store.iconEntries[fixture.key]?.address?.absoluteString == "https://epg.example/neu.png")
        #expect(fixture.store.iconSourceReads[fixture.source]?.generation == newGeneration)
    }

    @Test func aNewGenerationClearsTheSourceButNotOthers() throws {
        let fixture = IconFixture()
        let epoch = fixture.store.iconEpoch
        let sibling = EPGIconKey(sourceID: fixture.source, channelID: "b-\(UUID())", channelNames: [])
        let foreign = EPGIconKey(sourceID: UUID(), channelID: "c", channelNames: [])
        fixture.store.ingest(fixture.answer("https://epg.example/a.png"), for: fixture.key, askedEpoch: epoch)
        fixture.store.ingest(fixture.answer("https://epg.example/b.png"), for: sibling, askedEpoch: epoch)
        fixture.store.ingest(fixture.answer("https://epg.example/c.png"), for: foreign, askedEpoch: epoch)
        let choiceKey = try #require(fixture.request().choiceKey())
        let version = try #require(fixture.store.iconEntries[fixture.key]?.version)
        fixture.store.remember(.providerStays, for: choiceKey, epoch: epoch, entryVersion: version)

        fixture.store.ingest(fixture.answer("https://epg.example/a.png", readNumber: 2, generation: UUID()),
                             for: fixture.key, askedEpoch: epoch)
        #expect(fixture.store.iconEntries[sibling] == nil)
        #expect(fixture.store.iconEntries[foreign] != nil)
        #expect(fixture.store.validChoice(for: choiceKey) == nil, "gleiche Adresse, neue Generation: alte Wahl ungültig")
    }

    @Test func invalidatingOneSourceKeepsTheOthers() {
        let fixture = IconFixture()
        let epoch = fixture.store.iconEpoch
        let foreign = EPGIconKey(sourceID: UUID(), channelID: "c", channelNames: [])
        fixture.store.ingest(fixture.answer("https://epg.example/a.png"), for: fixture.key, askedEpoch: epoch)
        fixture.store.ingest(fixture.answer("https://epg.example/c.png"), for: foreign, askedEpoch: epoch)
        fixture.store.invalidate(sourceID: fixture.source)
        #expect(fixture.store.iconEntries[fixture.key] == nil)
        #expect(fixture.store.iconEntries[foreign] != nil)
        fixture.store.invalidate(sourceID: nil)
        #expect(fixture.store.iconEntries.isEmpty)
    }

    /// Beide Wahlarten hängen an der Fassung; der Deckel macht sie ungültig.
    @Test func bothChoiceKindsDieWithTheirEntryAtTheCap() throws {
        let fixture = IconFixture()
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: epoch)
        let version = try #require(fixture.store.iconEntries[fixture.key]?.version)
        let stays = try #require(fixture.request().choiceKey())
        let other = try #require(fixture.request(url: URL(string: "https://anbieter.example/zwei.png")).choiceKey())
        fixture.store.remember(.providerStays, for: stays, epoch: epoch, entryVersion: version)
        fixture.store.remember(.icon(fixture.iconURL, cause: .tooSmall), for: other, epoch: epoch, entryVersion: version)
        #expect(fixture.store.validChoice(for: stays) != nil)
        #expect(fixture.store.validChoice(for: other) != nil)

        for index in 0..<Store.iconMemoCapacity {
            let filler = EPGIconKey(sourceID: fixture.source, channelID: "f\(index)", channelNames: [])
            fixture.store.ingest(fixture.answer(nil), for: filler, askedEpoch: epoch)
        }
        #expect(fixture.store.iconEntries.count <= Store.iconMemoCapacity)
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: epoch)
        #expect(fixture.store.validChoice(for: stays) == nil)
        #expect(fixture.store.validChoice(for: other) == nil)
    }

    @Test func aStaleJudgementIsNotRemembered() throws {
        let fixture = IconFixture()
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: epoch)
        let oldVersion = try #require(fixture.store.iconEntries[fixture.key]?.version)
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString, readNumber: 2, generation: UUID()),
                             for: fixture.key, askedEpoch: epoch)
        let choiceKey = try #require(fixture.request().choiceKey())
        fixture.store.remember(.providerStays, for: choiceKey, epoch: epoch, entryVersion: oldVersion)
        #expect(fixture.store.iconChoices[choiceKey] == nil)
        let newVersion = try #require(fixture.store.iconEntries[fixture.key]?.version)
        fixture.store.invalidate(sourceID: UUID())
        fixture.store.remember(.providerStays, for: choiceKey, epoch: epoch, entryVersion: newVersion)
        #expect(fixture.store.iconChoices[choiceKey] == nil, "Epoche gewechselt")
    }

    /// Ein alter Anbieter-Neuversuch löscht nur genau die Wahl, die er gelesen hat.
    @Test func forgetOnlyRemovesTheExactChoiceItRead() throws {
        let fixture = IconFixture()
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: epoch)
        let version = try #require(fixture.store.iconEntries[fixture.key]?.version)
        let choiceKey = try #require(fixture.request().choiceKey())
        fixture.store.remember(.icon(fixture.iconURL, cause: .providerUnavailable), for: choiceKey, epoch: epoch, entryVersion: version)
        let read = try #require(fixture.store.iconChoices[choiceKey])
        fixture.store.remember(.providerStays, for: choiceKey, epoch: epoch, entryVersion: version)
        fixture.store.forget(choiceKey, expected: read, epoch: epoch)
        #expect(fixture.store.iconChoices[choiceKey]?.kind == .providerStays)
        let current = try #require(fixture.store.iconChoices[choiceKey])
        fixture.store.forget(choiceKey, expected: current, epoch: .init(local: epoch.local &+ 1, published: epoch.published))
        #expect(fixture.store.iconChoices[choiceKey] != nil)
    }

    // MARK: Grenze (§5 Nr. 11)

    @Test(arguments: ["file:///etc/passwd", "https://epg.example/a.png?token=1", "https://nutzer:pw@epg.example/a.png",
                      "https://epg.example/a.png#x", "data:image/png;base64,AAAA"])
    func anUncleanAnswerIsNeverLoaded(_ raw: String) async {
        let fixture = IconFixture()
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(raw)
        let (shape, _) = await resolve(fixture, fixture.request())
        #expect(shape == .provider(width: 100, followUp: nil))
        #expect(fixture.store.iconEntries[fixture.key] != nil)
        #expect(fixture.store.iconEntries[fixture.key]?.address == nil)
        #expect(await fixture.iconNet.total == 0)
    }

    @Test func clearingFailuresAlsoClearsTheIconPath() throws {
        let fixture = IconFixture()
        let iconPreheater = try #require(fixture.store.iconPreheater)
        iconPreheater.failedUntil[fixture.iconURL] = (iconPreheater.clock.now.advanced(by: .seconds(60)), .definitive)
        fixture.store.clearRememberedFailures()
        #expect(iconPreheater.failedUntil.isEmpty)
    }

    @Test func theSharedStoreHasAHardenedIconPathWithItsOwnSmallerGate() {
        #expect(ChannelLogoStore.iconByteLoadLimit == 2)
        #expect(ChannelLogoStore.shared.iconPreheater != nil)
        #expect(ChannelLogoStore.shared.iconPreheater !== ChannelLogoStore.shared.preheater)
    }
}
