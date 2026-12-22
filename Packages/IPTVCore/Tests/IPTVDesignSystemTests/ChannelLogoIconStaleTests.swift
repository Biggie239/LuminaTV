import Foundation
import IPTVModels
import Testing
@testable import IPTVDesignSystem

/// Fehlerklasse „ein Ergebnis gehört nicht mehr zum aktuellen Stand“ — je Weg aus
/// `ChannelLogoStore+IconResolve.swift` ein Test — und die gemerkte Wahl unabhängig vom
/// Speicherzustand.
@MainActor
@Suite struct ChannelLogoIconStaleTests {
    typealias Store = ChannelLogoStore

    private func waitUntilParked(_ net: IconTestNet) async {
        while await net.parkedCount == 0 { await Task.yield() }
    }

    /// Weg 1: Eine gemerkte Ausfallwahl lädt ihr Icon A; währenddessen wird die Quelle erneuert und
    /// das Icon heißt jetzt B. Gezeigt wird B, nie A.
    @Test func aChoiceReplacedWhileItsIconLoadsIsNotShown() async throws {
        let fixture = IconFixture()
        let iconB = try #require(URL(string: "https://epg.example/b-\(UUID()).png"))
        await fixture.iconNet.set(fixture.iconURL, IconFixture.smallLogo)
        await fixture.iconNet.set(iconB, IconFixture.largeLogo)
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: epoch)
        let version = try #require(fixture.store.iconEntries[fixture.key]?.version)
        let choiceKey = try #require(fixture.request().choiceKey())
        fixture.store.remember(.icon(fixture.iconURL, cause: .providerUnavailable), for: choiceKey, epoch: epoch, entryVersion: version)
        fixture.store.preheater.failedUntil[fixture.providerURL] = (fixture.store.preheater.clock.now.advanced(by: .seconds(60)), .definitive)
        fixture.reader.answers[fixture.key] = fixture.answer(iconB.absoluteString, readNumber: 2)

        await fixture.iconNet.hold(fixture.iconURL)
        let task = Task { @MainActor in ResolvedShape(await fixture.store.resolve(fixture.request())) }
        await waitUntilParked(fixture.iconNet)
        fixture.store.invalidate(sourceID: fixture.source)
        await fixture.iconNet.release()
        #expect(await task.value == .icon(width: 216, followUp: nil))
    }

    /// Weg 3: Ohne Anbieter lädt Icon A aus dem Netz; währenddessen wird es durch B ersetzt.
    @Test func anIconReplacedWhileLoadingWithoutProviderIsNotShown() async throws {
        let fixture = IconFixture()
        let iconB = try #require(URL(string: "https://epg.example/b-\(UUID()).png"))
        await fixture.iconNet.set(fixture.iconURL, IconFixture.smallLogo)
        await fixture.iconNet.set(iconB, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)

        await fixture.iconNet.hold(fixture.iconURL)
        let task = Task { @MainActor in ResolvedShape(await fixture.store.resolve(fixture.request(useProvider: false))) }
        await waitUntilParked(fixture.iconNet)
        fixture.reader.answers[fixture.key] = fixture.answer(iconB.absoluteString, readNumber: 2)
        fixture.store.invalidate(sourceID: fixture.source)
        await fixture.iconNet.release()
        #expect(await task.value == .icon(width: 216, followUp: nil))
    }

    /// Weg 4: Der Aufwärtswechsel lädt A; währenddessen wird die Quelle erneuert. Kein Wechsel, keine Wahl.
    @Test func anUpgradeOvertakenWhileLoadingIsDropped() async throws {
        let fixture = IconFixture()
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        let resolution = await fixture.store.resolve(fixture.request())
        guard case let .show(_, _, followUp?) = resolution else {
            Issue.record("kein Folgeauftrag")
            return
        }
        await fixture.iconNet.hold(fixture.iconURL)
        let task = Task { @MainActor in await fixture.store.follow(followUp, for: fixture.request()) != nil }
        await waitUntilParked(fixture.iconNet)
        fixture.store.invalidate(sourceID: fixture.source)
        await fixture.iconNet.release()
        #expect(await task.value == false)
        #expect(fixture.store.iconChoices.isEmpty)
    }

    /// Weg 5: Ein wartender Anbieter-Neuversuch löscht keine inhaltsgleiche, neu geschriebene Wahl.
    @Test func aRetryDoesNotDeleteAnIdenticalRewrittenChoice() throws {
        let fixture = IconFixture()
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: epoch)
        let version = try #require(fixture.store.iconEntries[fixture.key]?.version)
        let choiceKey = try #require(fixture.request().choiceKey())
        let kind = Store.IconChoiceKind.icon(fixture.iconURL, cause: .providerUnavailable)
        fixture.store.remember(kind, for: choiceKey, epoch: epoch, entryVersion: version)
        let read = try #require(fixture.store.iconChoices[choiceKey])
        fixture.store.remember(kind, for: choiceKey, epoch: epoch, entryVersion: version)
        fixture.store.forget(choiceKey, expected: read, epoch: epoch)
        #expect(fixture.store.iconChoices[choiceKey] != nil)
        #expect(fixture.store.iconChoices[choiceKey]?.kind == kind)
    }

    /// Ein schon im Speicher liegendes Icon bei totem Anbieter legt dieselbe Ausfallwahl an
    /// wie ein geladenes.
    @Test func aLocalFirstHitWithADeadProviderRemembersTheFailureChoice() async throws {
        let fixture = IconFixture()
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        let iconPreheater = try #require(fixture.store.iconPreheater)
        let pixels = fixture.request().requiredPixelSize
        _ = await iconPreheater.prefetch(url: fixture.iconURL, requiredPixelSize: pixels)
        let image = try #require(PosterImageCache.shared.image(for: fixture.iconURL))
        _ = await fixture.store.tone(for: fixture.iconURL, image: image)
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: epoch)
        fixture.store.preheater.failedUntil[fixture.providerURL] = (fixture.store.preheater.clock.now.advanced(by: .seconds(60)), .definitive)

        let shape = ResolvedShape(await fixture.store.resolve(fixture.request()))
        #expect(shape.isIcon)
        let choiceKey = try #require(fixture.request().choiceKey())
        #expect(fixture.store.validChoice(for: choiceKey)?.kind == .icon(fixture.iconURL, cause: .providerUnavailable))
    }

    /// Ist das Icon einer Ausfallwahl nicht mehr lokal und der Anbieter-Merker abgelaufen,
    /// erscheint trotzdem das Icon (aus dem Netz), und der Anbieter-Neuversuch folgt danach.
    @Test func anEvictedFailureChoiceStillShowsTheIconAndRetriesAfterwards() async throws {
        let fixture = IconFixture()
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        await fixture.providerNet.set(fixture.providerURL, IconFixture.largeLogo)
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: epoch)
        let version = try #require(fixture.store.iconEntries[fixture.key]?.version)
        let choiceKey = try #require(fixture.request().choiceKey())
        fixture.store.remember(.icon(fixture.iconURL, cause: .providerUnavailable), for: choiceKey, epoch: epoch, entryVersion: version)

        let resolution = await fixture.store.resolve(fixture.request())
        #expect(ResolvedShape(resolution) == .icon(width: 216, followUp: .retryProvider))
        #expect(await fixture.providerNet.count(fixture.providerURL) == 0, "der Anbieter wird erst nach dem Bild versucht")
        guard case let .show(_, _, followUp?) = resolution else { return }
        #expect(await fixture.store.follow(followUp, for: fixture.request()) == nil)
        #expect(await fixture.providerNet.count(fixture.providerURL) == 1)
        #expect(fixture.store.validChoice(for: choiceKey) == nil)
    }

    // MARK: Plattenweg der Icons

    private struct DiskFixture {
        let disk: PosterDiskStore
        let iconNet = IconTestNet()
        let reader = IconReaderStub()
        let store: ChannelLogoStore
        let key = EPGIconKey(sourceID: UUID(), channelID: "x", channelNames: [])
        let iconURL = URL(string: "https://epg.example/platte-\(UUID()).png")!
        let request: Store.LogoRequest

        @MainActor init() {
            disk = PosterDiskStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("icon-disk-\(UUID())"))
            let iconNet = iconNet
            store = ChannelLogoStore(
                preheater: PosterImagePreheater(byteLoader: { _ in throw URLError(.cannotConnectToHost) }),
                iconPreheater: PosterImagePreheater(
                    byteLoader: EPGIconByteLoader(transport: { try await iconNet.load($0) }, diskStore: disk).load
                ),
                iconDiskStore: disk
            )
            store.setIconReader(reader.reader)
            reader.answers[key] = EPGIconAnswer(outcome: .address(iconURL.absoluteString), generation: nil, readNumber: 1)
            let slot = ChannelLogoSlot(width: 72, height: 48, plateInset: 4, plateRadius: 8, clipRadius: 4)
            request = Store.LogoRequest(url: nil, epgIcon: key, slot: slot, displayScale: 3)
        }
    }

    /// Ein auf der Platte liegendes übergroßes Bild wird für ein Icon nie dekodiert und
    /// bleibt liegen (es ist kein Schaden, nur nichts für ein Icon).
    @Test func anOversizedImageOnDiskIsNeverDecodedForAnIcon() async throws {
        let fixture = DiskFixture()
        let huge = try #require(ChannelLogoTestImages.png(
            width: EPGIconByteLoader.maxSourcePixelSide + 1, height: 8, fill: TestRGB(0, 0, 0), coverage: 1
        ))
        _ = await fixture.disk.store(huge, for: fixture.iconURL)

        #expect(ResolvedShape(await fixture.store.resolve(fixture.request)) == .fallback)
        #expect(PosterImageCache.shared.image(for: fixture.iconURL) == nil)
        #expect(await fixture.disk.data(for: fixture.iconURL) == huge)
    }

    /// Geprüfte Plattenbytes werden selbst dekodiert — ohne zweites Lesen und
    /// ohne Netz.
    @Test func acceptableDiskBytesAreDecodedWithoutTheNetwork() async {
        let fixture = DiskFixture()
        _ = await fixture.disk.store(IconFixture.smallLogo, for: fixture.iconURL)
        #expect(ResolvedShape(await fixture.store.resolve(fixture.request)) == .icon(width: 100, followUp: nil))
        #expect(await fixture.iconNet.total == 0)
    }

    /// Eine unlesbare Datei wird entfernt, das Icon kommt neu aus dem Netz und landet
    /// geprüft wieder auf der Platte.
    @Test func anUnreadableDiskFileIsReplacedFromTheNetwork() async {
        let fixture = DiskFixture()
        _ = await fixture.disk.store(Data("kaputt".utf8), for: fixture.iconURL)
        await fixture.iconNet.set(fixture.iconURL, IconFixture.smallLogo)
        #expect(ResolvedShape(await fixture.store.resolve(fixture.request)) == .icon(width: 100, followUp: nil))
        #expect(await fixture.iconNet.count(fixture.iconURL) == 1)
        #expect(await fixture.disk.data(for: fixture.iconURL) == IconFixture.smallLogo)
    }

    // MARK: Leserwechsel, ersetzte und verdrängte Wahl

    /// Wechselt der Leser, während eine Frage hängt, fragt der Neubeginn den neuen Leser.
    @Test func aReaderSwapDuringAQuestionNeverUsesTheOldReader() async throws {
        let fixture = IconFixture()
        let iconB = try #require(URL(string: "https://epg.example/b-\(UUID()).png"))
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        fixture.reader.holds = true
        let task = Task { @MainActor in ResolvedShape(await fixture.store.resolve(fixture.request())) }
        while fixture.reader.waiting == 0 { await Task.yield() }
        let replacement = IconReaderStub()
        replacement.answers[fixture.key] = fixture.answer(iconB.absoluteString, readNumber: 1)
        fixture.store.setIconReader(replacement.reader)
        fixture.reader.release()
        #expect(await task.value == .provider(width: 100, followUp: .loadIcon))
        #expect(fixture.reader.calls == 1)
        #expect(replacement.calls == 1)
        #expect(fixture.store.iconEntries[fixture.key]?.address == iconB)
    }

    /// Scheitert der Abruf eines gemerkten Icons, während die Wahl ersetzt wurde, zeigt der
    /// Durchgang nicht den Anbieter, sondern beginnt neu und zeigt die neue Wahl.
    @Test func aFailedFetchOfAReplacedChoiceDoesNotFallBackToTheProvider() async throws {
        let fixture = IconFixture()
        let iconB = try #require(URL(string: "https://epg.example/b-\(UUID()).png"))
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        await fixture.iconNet.set(iconB, IconFixture.largeLogo)
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: epoch)
        let choiceKey = try #require(fixture.request().choiceKey())
        let versionA = try #require(fixture.store.iconEntries[fixture.key]?.version)
        fixture.store.remember(.icon(fixture.iconURL, cause: .tooSmall), for: choiceKey, epoch: epoch, entryVersion: versionA)

        await fixture.iconNet.hold(fixture.iconURL)
        let task = Task { @MainActor in ResolvedShape(await fixture.store.resolve(fixture.request())) }
        while await fixture.iconNet.parkedCount == 0 { await Task.yield() }
        fixture.store.ingest(fixture.answer(iconB.absoluteString, readNumber: 2, generation: UUID()), for: fixture.key, askedEpoch: epoch)
        let versionB = try #require(fixture.store.iconEntries[fixture.key]?.version)
        fixture.store.remember(.icon(iconB, cause: .tooSmall), for: choiceKey, epoch: epoch, entryVersion: versionB)
        await fixture.iconNet.release()

        #expect(await task.value == .icon(width: 216, followUp: nil))
        #expect(await fixture.providerNet.count(fixture.providerURL) == 0)
    }

    /// Eine verdrängte „zu klein“-Wahl zeigt beim Wiedererscheinen das Icon, nicht erst
    /// wieder das kleine Anbieterlogo, und plant keinen Anbieter-Neuversuch.
    @Test func anEvictedQualityChoiceShowsTheIconFirst() async throws {
        let fixture = IconFixture()
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: epoch)
        let version = try #require(fixture.store.iconEntries[fixture.key]?.version)
        let choiceKey = try #require(fixture.request().choiceKey())
        fixture.store.remember(.icon(fixture.iconURL, cause: .tooSmall), for: choiceKey, epoch: epoch, entryVersion: version)

        #expect(ResolvedShape(await fixture.store.resolve(fixture.request())) == .icon(width: 216, followUp: nil))
        #expect(await fixture.providerNet.count(fixture.providerURL) == 0)
    }
}
