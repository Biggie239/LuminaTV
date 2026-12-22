import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-906 PR D: Anbindung der Seite „Inhalt“ an den Paketspeicher und ihre Sperrlogik (Plan 5.2/5.4) — mit den
/// Produktivformen von Leser und Schreiber auf einem Speicher im Arbeitsspeicher, ohne eine View zu hosten.
@Suite @MainActor struct ContentOverviewStoreHostedTests { // swiftlint:disable:this type_body_length
    private static let german = Locale(identifier: "de_DE")

    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    private struct PasscodeAuthenticator: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    // MARK: - Anbindung an den Paketspeicher und Sperrlogik

    private let pin = ParentalPIN("1234")

    private func model(offered: Bool = true, hasPIN: Bool = true, locked: Bool = true) async throws -> ParentalControlModel {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: PasscodeAuthenticator(), isOffered: offered
        )
        await model.load()
        if hasPIN, let pin = ParentalPIN("1234"), await model.beginNewPIN(pin, purpose: .setUp) == .ready {
            _ = await model.confirmNewPIN(pin)
        }
        if hasPIN, locked { model.appEnteredBackground() }
        return model
    }

    private struct World {
        let container: ModelContainer
        let sourceID: UUID
    }

    /// Eine Quelle mit vier Kategorien in „Filme“: ohne Titel, „Kino“ (frei), „Sport“ (ausdrücklich gesperrt) und
    /// „Abendprogramm“ (vom Anbieter als erwachsen gekennzeichnet, also erkannt).
    private func world() throws -> World {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = Source(kind: .m3uURL, displayName: "Test")
        container.mainContext.insert(source)
        for (title, adult) in [(String?.none, 0), ("Kino", 0), ("Sport", 0), ("Abendprogramm", 8)] {
            container.mainContext.insert(CachedChannelGroup(
                sourceID: source.id, kind: .vod, groupTitle: title, channelCount: 10, adultChannelCount: adult
            ))
        }
        try container.mainContext.save()
        return World(container: container, sourceID: source.id)
    }

    private func key(_ title: String?, in world: World) -> HiddenGroupKey {
        HiddenGroupKey(sourceID: world.sourceID, kind: .vod, groupTitle: title)
    }

    /// Der Speicher mit den Produktivformen; „Sport“ wird in offener Sitzung ausdrücklich gesperrt, danach ist
    /// die Sitzung wieder gesperrt (das Modell erlaubt Sperren nur in offener Sitzung).
    private func store(_ world: World, _ model: ParentalControlModel) async throws -> ContentOverviewStore {
        let secret = try #require(pin)
        #expect(await model.verify(secret) == .verified)
        #expect(await model.closeLock(group: key("Sport", in: world), isRecognized: false))
        model.relock()
        return ContentOverviewStore.production(container: world.container, locking: model)
    }

    private func job(_ world: World, _ model: ParentalControlModel) -> ContentOverviewStore.Job {
        ContentOverviewJobFactory.job(
            sourceID: world.sourceID, kind: .vod, epoch: model.lockEpoch, importVisible: false, hiddenIDs: []
        )
    }

    @Test func aLockedSessionListsAndCountsNothingLocked() async throws {
        let world = try world()
        let model = try await model()
        let store = try await store(world, model)
        await store.load(job(world, model))
        // Weder „Sport“ (gesperrt) noch „Abendprogramm“ (erkannt) steht da, und keine Zahl verrät sie.
        #expect(store.rows.map(\.key.groupTitle) == [nil, "Kino"])
        #expect(store.totalCount == 2)
        #expect(store.rows.allSatisfy { $0.lockState == .none && !$0.isRecognized })
        #expect(store.staleLockedGroups.isEmpty)
        #expect(ContentOverviewAccess.resolve(model: model) == .content(.pinRequired))
    }

    @Test func theLocksShowAfterThePINAndVanishInTheSameTurnWhenLockingAgain() async throws {
        let world = try world()
        let model = try await model()
        let store = try await store(world, model)
        await store.load(job(world, model))
        #expect(await model.verify(try #require(pin)) == .verified)
        await store.load(job(world, model))
        #expect(store.rows.count == 4)
        #expect(store.rows.first { $0.key.groupTitle == "Sport" }?.lockState == .locked)
        #expect(store.rows.first { $0.key.groupTitle == "Abendprogramm" }?.lockState == .recognized)
        // Wieder sperren: Vor jedem neuen Lesen sind Zeilen und Zahlen weg, auch die Zahl.
        model.relock()
        #expect(store.rows.isEmpty)
        #expect(store.totalCount == 0)
        #expect(store.hiddenCount == 0)
        #expect(!store.allowsWriting)
    }

    @Test func theLockTapAsksForThePINFirstAndTheSecondTapLocks() async throws {
        let world = try world()
        let model = try await model()
        let store = try await store(world, model)
        await store.load(job(world, model))
        let kino = try #require(store.rows.first { $0.key.groupTitle == "Kino" })

        // Erster Tipp vor der PIN: PIN-Eingabe, nichts wird gesperrt.
        guard case .content(let before) = ContentOverviewAccess.resolve(model: model) else {
            Issue.record("Zugang sollte Inhalt sein"); return
        }
        #expect(ContentOverviewLockTap.resolve(mode: before, isLockClosed: false) == .presentPIN(.unlock))
        #expect(!model.isLocked(group: kino.key))

        // Die PIN-Eingabe trägt keinen Auftrag mit: Danach lädt die Liste neu, die Sperre fehlt weiter.
        #expect(await model.verify(try #require(pin)) == .verified)
        await store.load(job(world, model))
        #expect(!model.isLocked(group: kino.key))

        // Zweiter Tipp: schließt das Schloss.
        guard case .content(let after) = ContentOverviewAccess.resolve(model: model) else {
            Issue.record("Zugang sollte Inhalt sein"); return
        }
        let openKino = try #require(store.rows.first { $0.key.groupTitle == "Kino" })
        #expect(ContentOverviewLockTap.resolve(mode: after, isLockClosed: ContentOverviewRowText.isLockClosed(openKino)) == .close)
        await store.closeLock(openKino)
        #expect(model.isLocked(group: kino.key))
        #expect(store.rows.first { $0.key.groupTitle == "Kino" }?.lockState == .locked)
        // Ein dritter Tipp öffnet es wieder.
        let closed = try #require(store.rows.first { $0.key.groupTitle == "Kino" })
        #expect(ContentOverviewLockTap.resolve(mode: after, isLockClosed: ContentOverviewRowText.isLockClosed(closed)) == .open)
    }

    @Test func aTapAfterRelockingChangesNothingAndTheStoreRefusesTheWrite() async throws {
        let world = try world()
        let model = try await model()
        let store = try await store(world, model)
        #expect(await model.verify(try #require(pin)) == .verified)
        await store.load(job(world, model))
        let kino = try #require(store.rows.first { $0.key.groupTitle == "Kino" })
        model.relock()
        // Der Tipp gilt dem alten Zustand; am Schreiben prüft der Speicher selbst und schreibt nichts.
        await store.closeLock(kino)
        #expect(!model.isLocked(group: kino.key))
        await store.setHidden(true, for: kino)
        #expect(try world.container.mainContext.fetch(FetchDescriptor<HiddenGroup>()).isEmpty)
    }

    @Test func bulkHidingBeforeThePINLeavesLockedAndRecognizedCategoriesUntouched() async throws {
        let world = try world()
        let model = try await model()
        let store = try await store(world, model)
        await store.load(job(world, model))
        // Vor der PIN kennt die Rückfrage nur die zwei erlaubten Kategorien.
        let before = try #require(await store.bulkConfirmation(hides: true))
        #expect(before.count == 2)
        await store.setAllHidden(confirmed: before)
        let hidden = try world.container.mainContext.fetch(FetchDescriptor<HiddenGroup>()).map(\.groupTitle)
        #expect(Set(hidden.map { $0 ?? "" }) == ["", "Kino"])
        // Nach der PIN gilt der Knopf für alle Zeilen.
        #expect(await model.verify(try #require(pin)) == .verified)
        await store.load(job(world, model))
        let afterPIN = try #require(await store.bulkConfirmation(hides: true))
        #expect(afterPIN.count == 2)
        await store.setAllHidden(confirmed: afterPIN)
        let all = try world.container.mainContext.fetch(FetchDescriptor<HiddenGroup>()).map(\.groupTitle)
        #expect(Set(all.map { $0 ?? "" }) == ["", "Kino", "Sport", "Abendprogramm"])
    }

    @Test func withoutAPINNothingIsLockedAndTheLockLeadsToSetUp() async throws {
        let world = try world()
        let model = try await model(hasPIN: false)
        let store = ContentOverviewStore.production(container: world.container, locking: model)
        await store.load(job(world, model))
        #expect(store.rows.count == 4)
        #expect(store.rows.allSatisfy { $0.lockState == .none })
        #expect(ContentOverviewAccess.resolve(model: model) == .content(.noPIN))
        #expect(ContentOverviewLockTap.resolve(mode: .noPIN, isLockClosed: false) == .setUpPIN)
        // Auch ein Schreibversuch ohne PIN sperrt nichts: `canOfferLocking` verlangt eine offene Sitzung.
        let kino = try #require(store.rows.first { $0.key.groupTitle == "Kino" })
        await store.closeLock(kino)
        #expect(!model.isLocked(group: kino.key))
    }

    @Test func aBuildWithoutParentalControlShowsNoLocks() async throws {
        let world = try world()
        let model = try await model(offered: false, hasPIN: false)
        #expect(ContentOverviewAccess.resolve(model: model) == .content(.notOffered))
        #expect(!ContentOverviewAccess.LockMode.notOffered.showsLocks)
        let store = ContentOverviewStore.production(container: world.container, locking: model)
        await store.load(job(world, model))
        #expect(store.rows.count == 4)
        #expect(store.rows.allSatisfy { $0.lockState == .none })
    }

    @Test func anImportInProgressReadsNothing() async throws {
        let world = try world()
        let model = try await model(hasPIN: false)
        let store = ContentOverviewStore.production(container: world.container, locking: model)
        let busy = ContentOverviewJobFactory.job(
            sourceID: world.sourceID, kind: .vod, epoch: model.lockEpoch, importVisible: true, hiddenIDs: []
        )
        await store.load(busy)
        #expect(store.rows.isEmpty)
        #expect(!store.isCurrent)
    }

    // MARK: - Live-Zeilen vor der PIN und Sammelbestätigung

    private func liveWorld() throws -> World {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = Source(kind: .m3uURL, displayName: "Test")
        container.mainContext.insert(source)
        for title in ["Sport", "Zwei"] {
            container.mainContext.insert(CachedChannelGroup(
                sourceID: source.id, kind: .live, groupTitle: title, channelCount: title == "Sport" ? 3 : 2
            ))
        }
        for (id, group) in [("1", "Sport"), ("2", "Sport"), ("3", "Sport"), ("4", "Zwei"), ("5", "Zwei")] {
            container.mainContext.insert(CachedChannel(
                streamID: id, name: "Sender \(id)", groupTitle: group, kind: .live, sourceID: source.id
            ))
        }
        try container.mainContext.save()
        return World(container: container, sourceID: source.id)
    }

    private func liveJob(_ world: World, _ model: ParentalControlModel) -> ContentOverviewStore.Job {
        ContentOverviewJobFactory.job(
            sourceID: world.sourceID, kind: .live, epoch: model.lockEpoch, importVisible: false, hiddenIDs: []
        )
    }

    @Test func beforeThePINTheRowsShowNoCountInTheSubtitleOrTheVoiceOverText() async throws {
        let world = try liveWorld()
        let model = try await model()
        let secret = try #require(pin)
        #expect(await model.verify(secret) == .verified)
        #expect(await model.lock(channel: LockedChannelKey(sourceID: world.sourceID, kind: .live, streamID: "2")))
        model.relock()
        let store = ContentOverviewStore.production(container: world.container, locking: model)
        await store.load(liveJob(world, model))
        func subtitle(_ title: String, _ store: ContentOverviewStore) throws -> String {
            let row = try #require(store.rows.first { $0.key.groupTitle == title })
            return ContentOverviewRowText.subtitle(for: row, kind: .live, bundle: try bundle("de"), locale: Self.german)
        }
        // Vor der PIN gibt es keine Zahl: Die Unterzeile (zugleich der Zählteil des kombinierten VoiceOver-
        // Elements) ist ohne Zustand leer, und beide Zeilen sind gleich.
        #expect(store.rows.allSatisfy { $0.channelCount == nil })
        #expect(try subtitle("Sport", store).isEmpty)
        #expect(try subtitle("Sport", store) == subtitle("Zwei", store))
        // Nach der PIN darf der volle Wert erscheinen.
        #expect(await model.verify(secret) == .verified)
        await store.load(liveJob(world, model))
        #expect(try subtitle("Sport", store) == "3 Kanäle")
    }

    @Test func aBulkConfirmationAfterAKindOrSourceSwitchWritesNothing() async throws {
        let world = try world()
        let model = try await model(hasPIN: false)
        let store = ContentOverviewStore.production(container: world.container, locking: model)
        await store.load(job(world, model))
        let confirmation = try #require(await store.bulkConfirmation(hides: true))
        // Der Dialog nennt vier Kategorien: genau die Zahl der Schlüssel.
        #expect(confirmation.count == 4)
        // Bereich gewechselt, bevor die Bestätigung eintrifft.
        await store.load(ContentOverviewJobFactory.job(
            sourceID: world.sourceID, kind: .live, epoch: model.lockEpoch, importVisible: false, hiddenIDs: []
        ))
        await store.setAllHidden(confirmed: confirmation)
        #expect(try world.container.mainContext.fetch(FetchDescriptor<HiddenGroup>()).isEmpty)
        // Quelle gewechselt: auch hier schreibt die alte Bestätigung nichts.
        await store.load(ContentOverviewJobFactory.job(
            sourceID: UUID(), kind: .vod, epoch: model.lockEpoch, importVisible: false, hiddenIDs: []
        ))
        await store.setAllHidden(confirmed: confirmation)
        #expect(try world.container.mainContext.fetch(FetchDescriptor<HiddenGroup>()).isEmpty)
        // Unveränderter Kontext: Es werden genau die genannten Kategorien geschrieben.
        await store.load(job(world, model))
        await store.setAllHidden(confirmed: confirmation)
        #expect(try world.container.mainContext.fetch(FetchDescriptor<HiddenGroup>()).count == confirmation.count)
    }

    // MARK: - Namen der gesperrten Sender

    private func channelKey(_ world: World, _ id: String) -> LockedChannelKey {
        LockedChannelKey(sourceID: world.sourceID, kind: .live, streamID: id)
    }

    @Test func namesAreHeldBackTheMomentTheCatalogChanges() async throws {
        let world = try liveWorld()
        let key = channelKey(world, "2")
        let loader = LockedChannelNameLoader()
        let before = LockedChannelNameLoader.Context(keys: [key], catalogEpoch: 1)
        await loader.load(container: world.container, context: before)
        #expect(loader.name(for: key, in: before) == "Sender 2")
        // Katalog aktualisiert (gleicher Schlüssel, neuer Zähler): der alte Name ist sofort weg.
        let after = LockedChannelNameLoader.Context(keys: [key], catalogEpoch: 2)
        #expect(loader.name(for: key, in: after) == nil)
        await loader.load(container: world.container, context: after)
        #expect(loader.name(for: key, in: after) == "Sender 2")
        #expect(loader.name(for: key, in: before) == nil)
    }

    @Test func aSupersededNameLookupNeverOverwritesTheNewerOne() async throws {
        let world = try liveWorld()
        let key = channelKey(world, "2")
        let loader = LockedChannelNameLoader()
        let older = LockedChannelNameLoader.Context(keys: [key], catalogEpoch: 1)
        let newer = LockedChannelNameLoader.Context(keys: [key], catalogEpoch: 2)
        // Die ältere Anfrage läuft zuerst bis zu ihrem Warten auf die Antwort, dann überholt die neuere sie.
        let first = Task { await loader.load(container: world.container, context: older) }
        await Task.yield()
        await loader.load(container: world.container, context: newer)
        await first.value
        #expect(loader.name(for: key, in: newer) == "Sender 2")
        #expect(loader.name(for: key, in: older) == nil)
    }

    @Test func aSourceSwitchWithAHeldNameLookupLeavesNoNameOfTheOldSource() async throws {
        let world = try liveWorld()
        let key = channelKey(world, "2")
        let list = try #require(ContentLockList(lockedChannels: [key]))
        let loader = LockedChannelNameLoader()
        let context = LockedChannelNameLoader.Context(
            keys: ContentOverviewLockedChannels.keys(list, screenSource: world.sourceID, effectiveSource: world.sourceID),
            catalogEpoch: 1
        )
        #expect(context.keys == [key])
        // Die Namenslesung der Quelle A läuft bis zum Warten …
        let first = Task { await loader.load(container: world.container, context: context) }
        await Task.yield()
        // … dann wechselt die wirksame Quelle: Die Unterseite leitet keine Schlüssel mehr ab und verwirft den Lader.
        #expect(ContentOverviewLockedChannels.keys(list, screenSource: world.sourceID, effectiveSource: UUID()).isEmpty)
        loader.reset()
        await first.value
        // Die zurückkehrende Antwort aus A erscheint nie wieder.
        #expect(loader.name(for: key, in: context) == nil)
        #expect(!loader.didLoad)
    }

    @Test func resettingTheNameLoaderForgetsEverythingAtOnce() async throws {
        let world = try liveWorld()
        let key = channelKey(world, "2")
        let loader = LockedChannelNameLoader()
        let context = LockedChannelNameLoader.Context(keys: [key], catalogEpoch: 1)
        await loader.load(container: world.container, context: context)
        loader.reset()
        #expect(loader.name(for: key, in: context) == nil)
        #expect(!loader.didLoad)
    }
}

/// Hilfswerte für Epochen in den Hosted-Tests.
private enum OverviewEpochs {
    static let enforced = ContentLockEpoch(
        scope: ContentLockScope(snapshot: .enforced(ContentLockList()!)), catalog: 0
    )
}
