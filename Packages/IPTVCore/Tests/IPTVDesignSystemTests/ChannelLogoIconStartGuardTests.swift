import Foundation
import IPTVModels
import Testing
@testable import IPTVDesignSystem

/// Ein veralteter Auftrag startet nach einem Wartepunkt keine neue Arbeit — keine
/// Leserfrage, keinen Icon-Abruf, keinen Anbieter-Neuversuch — und ein abgebrochener Icon-Abruf
/// legt nichts auf die Platte.
@MainActor
@Suite struct ChannelLogoIconStartGuardTests {
    private func waitUntilParked(_ net: IconTestNet) async {
        while await net.parkedCount == 0 { await Task.yield() }
    }

    /// Leserwechsel während des Anbieterabrufs: Der abgelöste Leser wird nicht mehr gefragt.
    @Test func aReplacedReaderIsNotAskedAfterTheProviderLoad() async throws {
        let fixture = IconFixture()
        let newReader = IconReaderStub()
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        newReader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString, readNumber: 2)

        await fixture.providerNet.hold(fixture.providerURL)
        let task = Task { @MainActor in ResolvedShape(await fixture.store.resolve(fixture.request())) }
        await waitUntilParked(fixture.providerNet)
        fixture.store.setIconReader(newReader.reader)
        await fixture.providerNet.release()
        _ = await task.value
        #expect(fixture.reader.calls == 0)
        #expect(newReader.calls == 1)
    }

    /// Aufwärtswechsel, dessen Adresse vor dem Start ersetzt wurde: kein Abruf, kein Wechsel.
    @Test func anOvertakenUpgradeStartsNoFetch() async throws {
        let fixture = IconFixture()
        await fixture.providerNet.set(fixture.providerURL, IconFixture.smallLogo)
        await fixture.iconNet.set(fixture.iconURL, IconFixture.largeLogo)
        fixture.reader.answers[fixture.key] = fixture.answer(fixture.iconURL.absoluteString)
        let resolution = await fixture.store.resolve(fixture.request())
        guard case let .show(_, _, followUp?) = resolution else {
            Issue.record("kein Folgeauftrag")
            return
        }
        fixture.store.invalidate(sourceID: fixture.source)
        #expect(await fixture.store.follow(followUp, for: fixture.request()) == nil)
        #expect(await fixture.iconNet.count(fixture.iconURL) == 0)
        #expect(fixture.store.iconChoices.isEmpty)
    }

    /// Anbieter-Neuversuch einer inzwischen ersetzten Wahl: kein Abruf des Anbieters.
    @Test func anOvertakenProviderRetryStartsNoFetch() async throws {
        let fixture = IconFixture()
        await fixture.providerNet.set(fixture.providerURL, IconFixture.largeLogo)
        let epoch = fixture.store.iconEpoch
        fixture.store.ingest(fixture.answer(fixture.iconURL.absoluteString), for: fixture.key, askedEpoch: epoch)
        let version = try #require(fixture.store.iconEntries[fixture.key]?.version)
        let choiceKey = try #require(fixture.request().choiceKey())
        fixture.store.remember(.icon(fixture.iconURL, cause: .providerUnavailable), for: choiceKey, epoch: epoch, entryVersion: version)
        let choice = try #require(fixture.store.iconChoices[choiceKey])
        fixture.store.invalidate(sourceID: fixture.source)

        let followUp = ChannelLogoStore.LogoFollowUp.retryProvider(choiceKey, expected: choice, epoch: epoch)
        #expect(await fixture.store.follow(followUp, for: fixture.request()) == nil)
        #expect(await fixture.providerNet.count(fixture.providerURL) == 0)
    }

    // MARK: Platte

    /// Der letzte Wartende bricht nach dem Empfang ab: Die Datei entsteht nicht.
    @Test func aCancelledIconLoadWritesNothingToDisk() async throws {
        let disk = PosterDiskStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("icon-cancel-\(UUID())"))
        let net = IconTestNet()
        let url = try #require(URL(string: "https://epg.example/\(UUID()).png"))
        await net.set(url, IconFixture.largeLogo)
        let loader = EPGIconByteLoader(transport: { try await net.load($0) }, diskStore: disk)

        await net.hold(url)
        let task = Task { try await loader.load(url) }
        await waitUntilParked(net)
        task.cancel()
        await net.release()
        _ = try? await task.value
        #expect(await disk.data(for: url) == nil)
    }

    /// Die Schreibstelle selbst: Ein schon abgebrochener Auftrag schreibt nichts, auch wenn er die
    /// Bytes bereits hat (trennt die Prüfung auf dem Aktor von der vor der Probe).
    @Test func theDiskActorRefusesACancelledWriter() async throws {
        let disk = PosterDiskStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("icon-actor-\(UUID())"))
        let url = try #require(URL(string: "https://epg.example/\(UUID()).png"))
        let task = Task { () -> PosterDiskStore.StoreOutcome in
            withUnsafeCurrentTask { $0?.cancel() }
            return await disk.storeUnlessCancelled(IconFixture.largeLogo, for: url)
        }
        #expect(await task.value == .notWritten)
        #expect(await disk.data(for: url) == nil)
    }

    /// Geht nur einer von zwei Wartenden derselben Adresse, schließt der Abruf ab und legt ab.
    @Test func aSecondWaiterKeepsTheIconLoadAndItsDiskWrite() async throws {
        let disk = PosterDiskStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("icon-two-\(UUID())"))
        let net = IconTestNet()
        let url = try #require(URL(string: "https://epg.example/\(UUID()).png"))
        await net.set(url, IconFixture.largeLogo)
        let preheater = PosterImagePreheater(
            failureLifetime: ChannelLogoStore.failureLifetime,
            byteLoadLimit: ChannelLogoStore.iconByteLoadLimit,
            byteLoader: EPGIconByteLoader(transport: { try await net.load($0) }, diskStore: disk).load
        )

        await net.hold(url)
        let leaving = Task { @MainActor in await preheater.prefetch(url: url, requiredPixelSize: 64) }
        let staying = Task { @MainActor in await preheater.prefetch(url: url, requiredPixelSize: 64) }
        await waitUntilParked(net)
        // Erst wenn beide nachweislich am selben Abruf hängen, geht einer.
        while preheater.waiterCount(for: url) < 2 { await Task.yield() }
        leaving.cancel()
        await net.release()
        _ = await leaving.value
        guard case .loaded = await staying.value else {
            Issue.record("der verbleibende Wartende bekam kein Bild")
            return
        }
        #expect(await disk.data(for: url) == IconFixture.largeLogo)
        #expect(await net.count(url) == 1)
    }
}
