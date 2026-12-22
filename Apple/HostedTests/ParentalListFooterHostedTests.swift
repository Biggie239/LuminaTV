import Foundation
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-876 PR 7: Die neutrale Zeile am Listenende und die Bindung der Quellenwechsel-Vorbereitung an
/// den Sperrstand. Beides ist App-Logik (Plan Abschnitt 7: „gehostet, wo die Logik in der App sitzt").
@Suite @MainActor struct ParentalListFooterHostedTests {
    private struct PasscodeAuthenticator: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    private enum Session { case noPIN, locked, open }

    private func makeModel(
        offered: Bool = true, session: Session = .locked, load: Bool = true, pinUnreadable: Bool = false
    ) async -> ParentalControlModel {
        let store = InMemoryParentalControlStore()
        if pinUnreadable { store.setPINRead(.unreadable) }
        let model = ParentalControlModel(store: store, authenticator: PasscodeAuthenticator(), isOffered: offered)
        guard load, offered else { return model }
        await model.load()
        guard session != .noPIN, !pinUnreadable else { return model }
        if let pin = ParentalPIN("1234"),
           await model.beginNewPIN(pin, purpose: .setUp) == .ready {
            _ = await model.confirmNewPIN(pin)
        }
        if session == .locked { model.appEnteredBackground() }
        return model
    }

    // MARK: - Zeile am Listenende

    @Test func footerFollowsTheStateTable() async {
        typealias Footer = ParentalListFooter
        // Ohne Build-Schalter, ohne PIN, ungeladen: nie eine Zeile — auch wenn der Lesepfad etwas meldet.
        let off = await makeModel(offered: false)
        #expect(Footer.resolve(hasLockedContent: true, hasMarkedLocked: true, model: off) == nil)
        let noPIN = await makeModel(session: .noPIN)
        #expect(Footer.resolve(hasLockedContent: true, hasMarkedLocked: true, model: noPIN) == nil)
        let unloaded = await makeModel(load: false)
        #expect(Footer.resolve(hasLockedContent: true, hasMarkedLocked: false, model: unloaded) == nil)
        // Gesperrt: nur bei verborgenem Inhalt, und dann „anzeigen".
        let locked = await makeModel(session: .locked)
        #expect(Footer.resolve(hasLockedContent: true, hasMarkedLocked: false, model: locked) == .showLocked)
        #expect(Footer.resolve(hasLockedContent: false, hasMarkedLocked: false, model: locked) == nil)
        #expect(Footer.resolve(hasLockedContent: false, hasMarkedLocked: true, model: locked) == nil)
        // Offen: nur wenn die Liste Gesperrtes mit Schloss zeigt, und dann „Wieder sperren".
        let open = await makeModel(session: .open)
        #expect(Footer.resolve(hasLockedContent: false, hasMarkedLocked: true, model: open) == .relock)
        #expect(Footer.resolve(hasLockedContent: true, hasMarkedLocked: true, model: open) == .relock)
        #expect(Footer.resolve(hasLockedContent: false, hasMarkedLocked: false, model: open) == nil)
        // Nicht lesbar („alles gesperrt"): Der Weg zur PIN-Abfrage bleibt.
        let unreadable = await makeModel(pinUnreadable: true)
        #expect(Footer.resolve(hasLockedContent: true, hasMarkedLocked: false, model: unreadable) == .showLocked)
    }

    @Test func relockActionLocksTheOpenSessionAndShowLockedAsksForThePIN() async {
        let model = await makeModel(session: .open)
        #expect(model.isSessionOpen)
        var presented: ParentalPINMode?
        ParentalListFooter.relock.perform(model: model) { presented = $0 }
        #expect(presented == nil)
        #expect(!model.isSessionOpen)
        ParentalListFooter.showLocked.perform(model: model) { presented = $0 }
        #expect(presented == .unlock)
    }

    @Test func footerKeepsOneStableIdentityInBothStates() {
        #expect(ParentalListFooter.stableID == "parental-list-footer")
    }

    // MARK: - Sperrstand für Kategorielisten

    @Test func lockScopeFollowsTheSessionAndMarksOnlyWhenOpen() async {
        let off = await makeModel(offered: false)
        #expect(off.lockScope == .off)
        let noPIN = await makeModel(session: .noPIN)
        #expect(noPIN.lockScope == .off)
        let locked = await makeModel(session: .locked)
        guard case .enforced = locked.lockScope.snapshot else {
            Issue.record("gesperrt muss durchsetzen")
            return
        }
        #expect(locked.lockScope.marking == nil)
        let unloaded = await makeModel(load: false)
        #expect(unloaded.lockScope.snapshot == .lockEverything)
        let open = await makeModel(session: .open)
        #expect(open.lockScope.snapshot == .unlocked)
        #expect(open.lockScope.marking == open.lockList)
    }

    // MARK: - Quellenwechsel

    @Test func preparedCategoriesAreOnlyHandedOutForTheLockEpochTheyWereBuiltWith() async {
        let coordinator = SourceSwitchCoordinator.shared
        let sourceID = UUID()
        let previousProvider = coordinator.lockEpochProvider
        defer {
            coordinator.lockEpochProvider = previousProvider
            coordinator.categorySnapshots[sourceID] = nil
            coordinator.categoryGenerations[sourceID] = nil
        }
        let identity = SourceSwitchPreparedIdentity(favoriteIDs: [], hiddenGroupIDs: [], favoriteGroupIDs: [])
        func prepared(_ epoch: ContentLockEpoch) -> PreparedSourceCategories {
            let catalog = PreparedCatalogCategory(
                groups: [], identity: identity, hasLockedContent: false, epoch: epoch
            )
            return PreparedSourceCategories(
                films: catalog, series: catalog, liveGroups: [], liveLanguageIndex: .empty,
                liveFavoriteCount: 0, liveIdentity: identity, liveHasLockedContent: false, epoch: epoch
            )
        }
        coordinator.categorySnapshots[sourceID] = prepared(.off)
        coordinator.categoryGenerations[sourceID] = DetailCatalogGeneration.shared.current(for: sourceID)

        coordinator.lockEpochProvider = { .off }
        #expect(coordinator.preparedCategories(for: sourceID) != nil, "Ohne PIN unverändert: Die Vorbereitung gilt")
        coordinator.lockEpochProvider = { ContentLockEpoch(scope: ContentLockScope(snapshot: .unlocked), catalog: 0) }
        #expect(coordinator.preparedCategories(for: sourceID) == nil, "Anderer Stand: neu lesen")
        coordinator.lockEpochProvider = { ContentLockEpoch(scope: ContentLockScope(snapshot: .lockEverything), catalog: 0) }
        #expect(coordinator.preparedCategories(for: sourceID) == nil)
    }

    /// B-876 PR 7a: Unter greifender Sperre gilt die Vorbereitung nach einem Katalog-Commit nicht mehr
    /// (der Zähler steigt); in offener Sitzung ändert ein Import nichts.
    @Test func aPreparationDoesNotSurviveACatalogChangeWhileLocked() async {
        let coordinator = SourceSwitchCoordinator.shared
        let sourceID = UUID()
        let previousProvider = coordinator.lockEpochProvider
        defer {
            coordinator.lockEpochProvider = previousProvider
            coordinator.categorySnapshots[sourceID] = nil
            coordinator.categoryGenerations[sourceID] = nil
        }
        let identity = SourceSwitchPreparedIdentity(favoriteIDs: [], hiddenGroupIDs: [], favoriteGroupIDs: [])
        let model = await makeModel(session: .locked)
        func prepared(_ epoch: ContentLockEpoch) -> PreparedSourceCategories {
            let catalog = PreparedCatalogCategory(
                groups: [], identity: identity, hasLockedContent: false, epoch: epoch
            )
            return PreparedSourceCategories(
                films: catalog, series: catalog, liveGroups: [], liveLanguageIndex: .empty,
                liveFavoriteCount: 0, liveIdentity: identity, liveHasLockedContent: false, epoch: epoch
            )
        }
        coordinator.lockEpochProvider = { [model] in model.lockEpoch }
        coordinator.categorySnapshots[sourceID] = prepared(model.lockEpoch)
        coordinator.categoryGenerations[sourceID] = DetailCatalogGeneration.shared.current(for: sourceID)
        #expect(coordinator.preparedCategories(for: sourceID) != nil)

        model.noteCatalogChanged()

        #expect(coordinator.preparedCategories(for: sourceID) == nil, "Nach einem Import neu lesen")
    }
}

/// B-876 PR 7a: Gehaltene Listen mit eigener Lese-Epoche (tvOS-★-Bestand,
/// Quellen-Favoriten) und die Ladeidentitäten der Quellen-Kanalliste.
///
/// **Was offen bleibt:** Die tvOS-Ansicht selbst ist in den gehosteten iOS-Tests nicht montierbar. Hier
/// ist die Regel getestet, die sie benutzt (`EpochBoundList.visible`/`read`); dass `tvVisibleChannels`
/// nur diese Regel verwendet, sichert der Typ (es gibt keinen anderen Zugriff auf den Bestand) und der
/// tvOS-Build.
@Suite @MainActor struct EpochBoundListHostedTests {
    private let locked = ContentLockEpoch(scope: ContentLockScope(snapshot: .enforced(ContentLockList()!)), catalog: 0)
    private let relocked = ContentLockEpoch(scope: ContentLockScope(snapshot: .enforced(ContentLockList()!)), catalog: 1)
    private let open = ContentLockEpoch.off

    /// Hauptakteur-isoliert (Muster `ScanGate`): `arrived` und das Hinterlegen der Fortsetzung
    /// geschehen im selben Schritt, und eine Freigabe vor dem Anhalten lässt `hold` sofort durch.
    /// Die frühere nicht isolierte Fassung konnte `release()` vor dem Hinterlegen der Fortsetzung
    /// sehen — der Test hing dann bis zum 480-Sekunden-Wächter (CI an PR #681).
    @MainActor
    private final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var isReleased = false
        private(set) var arrived = false
        func hold() async {
            guard !isReleased else { return }
            await withCheckedContinuation {
                continuation = $0
                arrived = true
            }
        }
        func release() {
            isReleased = true
            continuation?.resume()
            continuation = nil
        }
    }

    private final class Box { var epoch: ContentLockEpoch; init(_ e: ContentLockEpoch) { epoch = e } }

    private func snapshot(_ name: String) -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: name, name: name, logoURL: "https://x.test/\(name).png", groupTitle: "G", kind: .live, sourceID: nil
        )
    }

    /// ★-Lookup nach Wieder-Sperren zurückhalten: Vor der Freigabe ist nichts (auch nicht der alte,
    /// offen gelesene Bestand) sichtbar, danach wird das veraltete Ergebnis nicht übernommen.
    @Test func aHeldLookupAfterARelockNeverPublishesAndTheOldDataIsInvisible() async {
        let box = Box(open)
        var list = EpochBoundList<CachedChannelSnapshot>()
        let first = await EpochBoundList<CachedChannelSnapshot>.read(current: { box.epoch }, { _ in [snapshot("Gesperrt")] })
        list = first ?? list
        #expect(list.visible(for: open).map(\.name) == ["Gesperrt"], "offen gelesen, offen gezeigt")

        box.epoch = locked // Wieder-Sperren
        #expect(list.visible(for: box.epoch).isEmpty, "synchron leer, ohne irgendeinen await")

        let gate = Gate()
        let held = Task { @MainActor in
            await EpochBoundList<CachedChannelSnapshot>.read(current: { box.epoch }, { _ in
                await gate.hold()
                return [snapshot("Gesperrt")]
            })
        }
        while !gate.arrived { await Task.yield() }
        box.epoch = relocked // während der Haltezeit noch ein Katalogwechsel
        #expect(list.visible(for: box.epoch).isEmpty, "vor der Freigabe nichts sichtbar")
        gate.release()
        #expect(await held.value == nil, "Ergebnis anderer Epoche wird nicht übernommen")
    }

    @Test func aCancelledLookupIsNotTakenOver() async {
        let box = Box(locked)
        let task = Task { @MainActor in
            await EpochBoundList<CachedChannelSnapshot>.read(current: { box.epoch }, { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return [snapshot("A")]
            })
        }
        #expect(await task.value == nil)
    }

    /// Ein Import unter Sperre (Zähler steigt) entwertet den Bestand — auch bei gleichem Sperrstand.
    @Test func anImportInvalidatesTheHeldListUnderALockButNotInAnOpenSession() async {
        let box = Box(locked)
        let list = await EpochBoundList<CachedChannelSnapshot>.read(current: { box.epoch }, { _ in [snapshot("F")] })
        #expect(list?.visible(for: relocked).isEmpty == true)
        #expect(list?.visible(for: locked).count == 1)
        let openList = await EpochBoundList<CachedChannelSnapshot>.read(current: { .off }, { _ in [snapshot("F")] })
        #expect(openList?.visible(for: open).count == 1, "ohne greifende Sperre immer sichtbar")
    }

    // MARK: - Quellen-Kanalliste (A2)

    @Test func aFavoriteToggleChangesOnlyTheFavoritesLoadIdentity() {
        let a = SourceChannelLoadIDs(importPresented: false, lockEpoch: open, favoriteIDs: [])
        let b = SourceChannelLoadIDs(importPresented: false, lockEpoch: open, favoriteIDs: [UUID()])
        #expect(a.groups == b.groups, "kein Neuladen der Kategorien bei einem reinen Favoriten-Wechsel")
        #expect(a.favorites != b.favorites)
        let c = SourceChannelLoadIDs(importPresented: false, lockEpoch: locked, favoriteIDs: [])
        #expect(a.groups != c.groups && a.favorites != c.favorites, "eine neue Epoche liest beides neu")
    }

    @Test func anEmptyFavoriteSelectionCostsNoReadAtAll() {
        #expect(SourceChannelLoadIDs.kindsToRead(favoriteKinds: []).isEmpty)
        #expect(SourceChannelLoadIDs.kindsToRead(favoriteKinds: [.live, .live, .series]) == [.live, .series])
    }
}
