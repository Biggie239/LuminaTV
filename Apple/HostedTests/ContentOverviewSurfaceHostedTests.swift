import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-906 PR E: Die gemeinsamen Bausteine der Seite „Inhalt“, die iPhone/iPad und Apple TV gleich lesen
/// (`ContentOverviewSurface`): Hinweise, Gültigkeit der Sammelrückfrage, Zustand der Liste und Fokuskennungen.
/// Die tvOS-Ansicht selbst läuft nicht im iOS-Host; ihren Fokusweg prüft der protokollierte Gang im tvOS-Simulator.
@Suite @MainActor struct ContentOverviewSurfaceHostedTests {
    private struct PasscodeAuthenticator: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    private func model(locked: Bool = true) async throws -> ParentalControlModel {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: PasscodeAuthenticator(), isOffered: true
        )
        await model.load()
        let pin = try #require(ParentalPIN("1234"))
        #expect(await model.beginNewPIN(pin, purpose: .setUp) == .ready)
        _ = await model.confirmNewPIN(pin)
        if locked { model.appEnteredBackground() }
        return model
    }

    private struct World {
        let container: ModelContainer
        let sourceID: UUID
    }

    private func world(groups: [String?] = [nil, "Kino", "Sport"]) throws -> World {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = Source(kind: .m3uURL, displayName: "Test")
        container.mainContext.insert(source)
        for title in groups {
            container.mainContext.insert(CachedChannelGroup(
                sourceID: source.id, kind: .vod, groupTitle: title, channelCount: 10, adultChannelCount: 0
            ))
        }
        try container.mainContext.save()
        return World(container: container, sourceID: source.id)
    }

    private func job(_ world: World, _ model: ParentalControlModel, kind: ChannelKind = .vod) -> ContentOverviewStore.Job {
        ContentOverviewJobFactory.job(
            sourceID: world.sourceID, kind: kind, epoch: model.lockEpoch, importVisible: false, hiddenIDs: []
        )
    }

    // MARK: - Hinweise

    @Test func theNotesFollowTheAccessAndNeverCarryACount() {
        typealias Note = ContentOverviewNote
        #expect(Note.notes(access: .content(.pinRequired), isProvisional: false) == [.visibility])
        #expect(Note.notes(access: .content(.noPIN), isProvisional: false) == [.visibility, .needsPIN])
        #expect(Note.notes(access: .content(.openListUnreadable), isProvisional: false) == [.visibility, .listUnreadable])
        #expect(Note.notes(access: .content(.open), isProvisional: true) == [.visibility, .provisional])
        // Vor der PIN, bei unlesbarer Liste und im Katalogwechsel steht dieselbe Reihenfolge wie auf dem iPhone.
        #expect(Note.notes(access: .content(.noPIN), isProvisional: true) == [.visibility, .needsPIN, .provisional])
    }

    // MARK: - Sammelrückfrage

    @Test func aBulkRequestIsValidOnlyForItsTargetItsWriteStateAndItsEpoch() async throws {
        let world = try world()
        let model = try await model(locked: false)
        let store = ContentOverviewStore.production(container: world.container, locking: model)
        await store.load(job(world, model))
        let confirmation = try #require(await store.bulkConfirmation(hides: true))
        let request = ContentOverviewBulkRequest(intent: .hideAll, confirmation: confirmation)
        let epoch = model.lockEpoch

        #expect(request.isValid(sourceID: world.sourceID, kind: .vod, allowsWriting: true, lockEpoch: epoch))
        // Andere Quelle, anderer Bereich, kein Schreiben erlaubt: keine gültige Rückfrage.
        #expect(!request.isValid(sourceID: UUID(), kind: .vod, allowsWriting: true, lockEpoch: epoch))
        #expect(!request.isValid(sourceID: nil, kind: .vod, allowsWriting: true, lockEpoch: epoch))
        #expect(!request.isValid(sourceID: world.sourceID, kind: .live, allowsWriting: true, lockEpoch: epoch))
        #expect(!request.isValid(sourceID: world.sourceID, kind: .vod, allowsWriting: false, lockEpoch: epoch))
        // Wieder gesperrt: Die Schlüssel stammen aus einem anderen Sperrstand, der Dialog darf nicht stehen.
        model.relock()
        #expect(!request.isValid(
            sourceID: world.sourceID, kind: .vod, allowsWriting: true, lockEpoch: model.lockEpoch
        ))
        #expect(request.matchesTarget(sourceID: world.sourceID, kind: .vod))
    }

    // MARK: - Zustand der Liste

    @Test func theListStateFollowsTheStore() async throws {
        let model = try await model(locked: false)
        let filled = try world()
        let store = ContentOverviewStore.production(container: filled.container, locking: model)
        let vod = ContentOverviewStore.Target(sourceID: filled.sourceID, kind: .vod)
        let series = ContentOverviewStore.Target(sourceID: filled.sourceID, kind: .series)
        #expect(store.listState(for: vod) == .loading)
        await store.load(job(filled, model))
        #expect(store.listState(for: vod) == .rows(readFailed: false))
        // Ein anderer Bereich ohne Kategorien: eigener, leerer Zustand.
        await store.load(job(filled, model, kind: .series))
        #expect(store.listState(for: series) == .empty)
        // Wieder sperren verwirft den Stand im selben Durchlauf: nichts bleibt stehen.
        await store.load(job(filled, model))
        model.relock()
        #expect(store.listState(for: vod) == .loading)
        #expect(store.rows(for: vod).isEmpty)
        store.reset()
        #expect(store.listState(for: vod) == .loading)
    }

    @Test func theListStateFollowsTheViewTargetNotTheStoreJob() async throws {
        let model = try await model(locked: false)
        let filled = try world()
        let store = ContentOverviewStore.production(container: filled.container, locking: model)
        await store.load(job(filled, model))
        typealias Target = ContentOverviewStore.Target
        let vod = Target(sourceID: filled.sourceID, kind: .vod)
        #expect(store.listState(for: vod) == .rows(readFailed: false))
        // Die Ansicht schaut schon auf „Serien“ oder eine andere Quelle, der Auftrag ist noch nicht gemeldet:
        // sofort die Ladeanzeige, nie die Zeilen des vorherigen Bereichs; Zahlen und Freigabe fehlen ebenso.
        for other in [Target(sourceID: filled.sourceID, kind: .series), Target(sourceID: UUID(), kind: .vod),
                      Target(sourceID: nil, kind: .vod)] {
            #expect(store.listState(for: other) == .loading)
            #expect(store.rows(for: other).isEmpty)
            #expect(store.totalCount(for: other) == 0)
            #expect(!store.allowsWriting(for: other))
        }
        // Die Rückfrage für das alte Ziel entsteht nicht mehr, sobald die Ansicht umgeschaltet hat.
        let other = Target(sourceID: filled.sourceID, kind: .series)
        #expect(await store.bulkConfirmation(hides: true, expecting: other) == nil)
        #expect(await store.bulkConfirmation(hides: true, expecting: vod) != nil)
    }

    // MARK: - Unterseite „Gesperrte Sender“ und Quellkontext

    @Test func theLockedChannelsSubpageBelongsToTheSourceItWasOpenedWith() throws {
        let sourceA = UUID(), sourceB = UUID()
        let keyA = LockedChannelKey(sourceID: sourceA, kind: .live, streamID: "1")
        let keyB = LockedChannelKey(sourceID: sourceB, kind: .live, streamID: "2")
        let list = try #require(ContentLockList(lockedChannels: [keyA, keyB]))
        typealias Rule = ContentOverviewLockedChannels
        #expect(Rule.isCurrent(screenSource: sourceA, effectiveSource: sourceA))
        #expect(!Rule.isCurrent(screenSource: sourceA, effectiveSource: sourceB))
        #expect(!Rule.isCurrent(screenSource: sourceA, effectiveSource: nil))
        #expect(Rule.keys(list, screenSource: sourceA, effectiveSource: sourceA) == [keyA])
        // Quellenwechsel (auch während eines Wechsels ohne wirksame Quelle): keine Schlüssel, keine Namen, keine Aktion.
        #expect(Rule.keys(list, screenSource: sourceA, effectiveSource: sourceB).isEmpty)
        #expect(Rule.keys(list, screenSource: sourceA, effectiveSource: nil).isEmpty)
    }

    @Test func theUnlockOfAChannelChecksSourceAndSessionAtTheStartOfTheWrite() async throws {
        let sourceA = UUID(), sourceB = UUID()
        let key = LockedChannelKey(sourceID: sourceA, kind: .live, streamID: "1")
        let foreign = LockedChannelKey(sourceID: sourceB, kind: .live, streamID: "2")
        let store = InMemoryParentalControlStore()
        store.setLockListRead(.found(try #require(ContentLockList(lockedChannels: [key, foreign]))))
        let model = ParentalControlModel(store: store, authenticator: PasscodeAuthenticator(), isOffered: true)
        await model.load()
        let pin = try #require(ParentalPIN("1234"))
        #expect(await model.beginNewPIN(pin, purpose: .setUp) == .ready)
        _ = await model.confirmNewPIN(pin)
        let session = model.sessionEpoch
        typealias Rule = ContentOverviewLockedChannels
        // Der Tipp geschah in A; bis der Task läuft, wechselt die wirksame Quelle auf B. Die Quelle wird erst im Aufruf
        // gelesen: null Schreibaufrufe für A, keine Meldung.
        var effective: UUID? = sourceB
        let provider: () -> UUID? = { effective }
        #expect(await Rule.unlock(key, screenSource: sourceA, effectiveSource: provider, model: model, startedInSession: session) == .skipped)
        #expect(model.lockList.lockedChannels.contains(key))
        // Fremde Quelle im Schlüssel (auch bei passender wirksamer Quelle): nichts.
        effective = sourceA
        #expect(await Rule.unlock(foreign, screenSource: sourceA, effectiveSource: provider, model: model, startedInSession: session) == .skipped)
        #expect(model.lockList.lockedChannels.contains(foreign))
        // Anderer Sitzungszähler: nichts.
        #expect(await Rule.unlock(key, screenSource: sourceA, effectiveSource: provider, model: model, startedInSession: session &- 1) == .skipped)
        #expect(model.lockList.lockedChannels.contains(key))
        // Gegenprobe: passende Quelle, Sitzung und Eintrag schreiben.
        #expect(await Rule.unlock(key, screenSource: sourceA, effectiveSource: provider, model: model, startedInSession: session) == .saved)
        #expect(!model.lockList.lockedChannels.contains(key))
        // Wieder gesperrt: nichts, auch mit dem jetzigen Zähler.
        model.relock()
        #expect(await Rule.unlock(foreign, screenSource: sourceB, effectiveSource: provider, model: model, startedInSession: model.sessionEpoch) == .skipped)
    }

    // MARK: - Fokus nach der PIN

    @Test func theFocusRestoreHoldsForOneReturnAndNeverOverridesANewChoice() {
        typealias Restore = ContentOverviewFocusRestore
        func apply(
            focus: ContentOverviewFocusTarget?, started: Int = 1, now: Int = 1, open: Bool = true, cancelled: Bool = false
        ) -> Bool {
            Restore.shouldApply(
                currentFocus: focus, session: .init(startedIn: started, current: now, isOpen: open), isCancelled: cancelled
            )
        }
        // Gilt für **beide** Versuche: nur bei verlorenem Fokus. Ein fokussierter Chip, ein Auge
        // oder die Sitzungszeile selbst wird nie überstimmt.
        #expect(apply(focus: nil))
        #expect(!apply(focus: .chip(.vod)))
        #expect(!apply(focus: .eye(HiddenGroupKey(sourceID: UUID(), kind: .vod, groupTitle: "Kino"))))
        #expect(!apply(focus: .sessionRow))
        // Abbruch, Sitzungswechsel (Wieder-Sperren, anderer Zähler) und geschlossene Sitzung beenden jeden Versuch.
        #expect(!apply(focus: nil, cancelled: true))
        #expect(!apply(focus: nil, started: 1, now: 2))
        #expect(!apply(focus: nil, open: false))
    }

    // MARK: - Fokuskennungen

    @Test func theFocusIdentifiersAreStableAndDistinct() {
        let key = HiddenGroupKey(sourceID: UUID(), kind: .vod, groupTitle: "Kino")
        let targets: [ContentOverviewFocusTarget] = [
            .chip(.live), .chip(.vod), .chip(.series), .bulk(.showAll), .bulk(.hideAll), .sessionRow,
            .lockedChannels, .eye(key), .lock(key), .stale(key)
        ]
        #expect(Set(targets.map(\.identifier)).count == targets.count)
        // Die Sitzungszeile trägt in beiden Zuständen („anzeigen“ und „wieder sperren“) dieselbe Kennung.
        #expect(ContentOverviewFocusTarget.sessionRow.identifier == "content-overview-session-row")
        #expect(ContentOverviewFocusTarget.eye(key).identifier != ContentOverviewFocusTarget.lock(key).identifier)
        // Dieselbe Kategorie, dieselbe Kennung: Der Fokus überlebt das Auffrischen der Zeilen.
        let same = HiddenGroupKey(sourceID: key.sourceID, kind: .vod, groupTitle: "Kino")
        #expect(ContentOverviewFocusTarget.eye(same) == ContentOverviewFocusTarget.eye(key))
    }
}
