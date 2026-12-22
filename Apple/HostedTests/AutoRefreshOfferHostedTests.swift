import Foundation
import SwiftData
import SwiftUI
import UIKit
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

/// B-773/B-774: Die Rückfrage „Jetzt aktualisieren?" räumt sich an denselben Stellen, gleich ob
/// sie für eine leere oder eine zu alte Quelle ansteht — ein erscheinendes Import-Vollbild und ein
/// laufender Reset dürfen kein Angebot hinterlassen, das niemand mehr beantworten kann. Die
/// Entscheidung selbst (`AutoRefreshPolicy.plan`) ist Paketlogik und dort getestet (PR 1); hier
/// geht es nur um das Zusammenspiel der App-seitigen Zustände, deshalb gehostet statt im Paket.
@Suite(.serialized) @MainActor struct AutoRefreshOfferHostedTests {
    /// Die Tests rufen die Mutationsgrenze direkt — ohne Ansicht meldet niemand den Baum als
    /// bedienbar. Der geteilte Koordinator steht deshalb vor jedem Test auf „bedienbar".
    init() {
        SourceSwitchCoordinator.shared.setRefreshOfferPresentable(true)
    }

    private func makeSnapshot(id: UUID = UUID()) -> SourceSnapshot {
        SourceSnapshot(id: id, kind: .m3uURL, displayName: "Testquelle", credentialRef: nil, createdAt: .now)
    }

    /// Die Entscheidung „zu alt" von Hand gebaut — in einem leeren Testspeicher lieferte der
    /// Planer immer die Leer-Rückfrage, nie `.refresh` (Begründung am Player-Test unten).
    private func staleEvaluation(for sourceID: UUID) -> (plan: AutoRefreshPlan, ticket: AutoRefreshTicket) {
        (.refresh(.thresholdExceeded), AutoRefreshArbiter.shared.beginEvaluation(sourceID: sourceID))
    }

    @Test func setImportPresentedTrueClearsThePendingOffer() {
        let coordinator = SourceSwitchCoordinator.shared
        let source = makeSnapshot()
        let sceneID = UUID()
        coordinator.presentRefreshOffer(source)

        coordinator.setImportPresented(true, sceneID: sceneID)

        #expect(coordinator.pendingRefreshOffer == nil)
        // Aufräumen: `importRegistry` ist Teil des geteilten Singletons — ohne diesen Gegenzug
        // sähe jeder spätere Test in dieser Suite (und `ResetStartGateHostedTests`) fälschlich
        // eine aktive Import-Szene und würde selbst keinen Wechsel mehr starten können.
        coordinator.setImportPresented(false, sceneID: sceneID)
    }

    /// `cancelInFlightWork` räumt das Angebot nur ab, solange ein Wechsel-Overlay tatsächlich
    /// steht (`isPresented`). `request(...)` setzt `state` synchron auf `.preparing`, bevor die
    /// eigentliche (hier absichtlich nicht abgewartete) Vorbereitung asynchron weiterläuft.
    @Test func cancelInFlightWorkClearsThePendingOfferWhileASwitchIsPresented() async throws {
        let coordinator = SourceSwitchCoordinator.shared
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let target = SourceSnapshot(
            id: UUID(), kind: .xtream, displayName: "Wechselziel", credentialRef: UUID(), createdAt: .now
        )
        coordinator.request(authorization: .system(.activeSourceReconciliation), target: target, committedSourceID: UUID(), container: container)
        #expect(coordinator.isPresented)
        coordinator.presentRefreshOffer(makeSnapshot())

        await coordinator.cancelInFlightWork()

        #expect(coordinator.pendingRefreshOffer == nil)
    }

    // MARK: - Nutzerentscheid 2026-10-13: eine zu alte Quelle wird gefragt, nicht still gestartet

    /// Eine zu alte Quelle landet in derselben Rückfrage wie eine leere.
    @Test func aStaleSourceIsOfferedInTheSameDialogAsAnEmptyOne() {
        let coordinator = SourceSwitchCoordinator.shared
        let source = makeSnapshot()
        coordinator.dismissRefreshOffer()

        coordinator.applyAutomaticRefreshEvaluation(staleEvaluation(for: source.id), source: source)

        #expect(coordinator.pendingRefreshOffer?.id == source.id)
        coordinator.dismissRefreshOffer()
    }

    /// Die Wiederbewaffnungsfrist zählt ab der gestellten Frage: Nach „Später" (oder „Jetzt")
    /// fragt eine erneute Auswertung derselben Quelle innerhalb der Stunde nicht noch einmal —
    /// sonst stünde der Dialog bei jeder Rückkehr in den Vordergrund wieder da.
    @Test func aStaleSourceIsNotAskedAgainWithinTheRearmWindow() {
        let coordinator = SourceSwitchCoordinator.shared
        let source = makeSnapshot()
        coordinator.dismissRefreshOffer()
        coordinator.applyAutomaticRefreshEvaluation(staleEvaluation(for: source.id), source: source)
        #expect(coordinator.pendingRefreshOffer?.id == source.id)
        coordinator.dismissRefreshOffer()

        coordinator.applyAutomaticRefreshEvaluation(staleEvaluation(for: source.id), source: source)

        #expect(coordinator.pendingRefreshOffer == nil)
    }

    /// Die B-720-Rückfrage bei leerer Quelle kennt keine Frist — sie kommt jedes Mal.
    @Test func anEmptySourceIsAskedEveryTime() {
        let coordinator = SourceSwitchCoordinator.shared
        let source = makeSnapshot()
        for _ in 0..<2 {
            coordinator.dismissRefreshOffer()
            let ticket = AutoRefreshArbiter.shared.beginEvaluation(sourceID: source.id)
            coordinator.applyAutomaticRefreshEvaluation((.offerEmptyRefresh, ticket), source: source)
            #expect(coordinator.pendingRefreshOffer?.id == source.id)
        }
        coordinator.dismissRefreshOffer()
    }

    // MARK: - Gerätebefund 2026-10-13: erst fragen, wenn die App auf Start geladen ist

    /// Die Startseite meldet für eine Quelle fertig — erst dann gilt sie als geladen, und nur
    /// für genau diese Quelle.
    @Test func homeCountsAsPreparedOnlyForTheSourceItReported() {
        let coordinator = SourceSwitchCoordinator.shared
        let sourceID = UUID()
        #expect(!RefreshOfferGate.isHomePrepared(
            preparedHomeSourceID: coordinator.preparedHomeSourceID, committedSourceID: sourceID
        ))

        coordinator.homeDidPrepare(
            sceneID: UUID(), generation: coordinator.preparationGeneration, sourceID: sourceID, artwork: []
        )

        #expect(RefreshOfferGate.isHomePrepared(
            preparedHomeSourceID: coordinator.preparedHomeSourceID, committedSourceID: sourceID
        ))
        #expect(!RefreshOfferGate.isHomePrepared(
            preparedHomeSourceID: coordinator.preparedHomeSourceID, committedSourceID: UUID()
        ))
        #expect(!RefreshOfferGate.isHomePrepared(
            preparedHomeSourceID: coordinator.preparedHomeSourceID, committedSourceID: nil
        ))
    }

    /// B-877: Ohne sichtbare Startseite meldet sie nie — dann genügt eine aktive Quelle, sonst
    /// käme die Rückfrage beim Kaltstart nie.
    @Test func withoutAVisibleHomeAnActiveSourceSuffices() {
        #expect(RefreshOfferGate.isHomePrepared(
            preparedHomeSourceID: nil, committedSourceID: UUID(), isHomeVisible: false
        ))
        #expect(!RefreshOfferGate.isHomePrepared(
            preparedHomeSourceID: nil, committedSourceID: nil, isHomeVisible: false
        ))
        #expect(!RefreshOfferGate.isHomePrepared(
            preparedHomeSourceID: nil, committedSourceID: UUID(), isHomeVisible: true
        ))
    }

    /// Unter Startbild, Onboarding und Reset-Vollbild ist der Baum gesperrt: Der Dialog steht
    /// dann nicht, und ein dort entstandenes Angebot wird zurückgenommen.
    @Test func theDialogNeverStandsOverALockedTree() {
        #expect(RefreshOfferGate.mayPresent(hasOffer: true, isTreeEnabled: true))
        #expect(!RefreshOfferGate.mayPresent(hasOffer: true, isTreeEnabled: false))
        #expect(!RefreshOfferGate.mayPresent(hasOffer: false, isTreeEnabled: true))
    }

    /// Endet eine Auswertung unter einer Sperre (etwa ein Wechsel, der
    /// noch unter dem Startbild abschließt), entsteht kein Angebot — und die Stundenfrist bleibt
    /// unverbraucht: Nach der Freigabe wird für dieselbe Quelle wirklich gefragt.
    @Test func aLockedTreeNeitherOffersNorBurnsTheRearmWindow() {
        let coordinator = SourceSwitchCoordinator.shared
        let source = makeSnapshot()
        coordinator.setRefreshOfferPresentable(false)

        coordinator.applyAutomaticRefreshEvaluation(staleEvaluation(for: source.id), source: source)
        #expect(coordinator.pendingRefreshOffer == nil, "unter einer Sperre entsteht kein Angebot")

        coordinator.setRefreshOfferPresentable(true)
        coordinator.applyAutomaticRefreshEvaluation(staleEvaluation(for: source.id), source: source)
        #expect(
            coordinator.pendingRefreshOffer?.id == source.id,
            "nach der Freigabe wird gefragt — die Frist war nicht verbraucht"
        )
        coordinator.dismissRefreshOffer()
    }

    /// Eine Sperre über einem offenen Angebot nimmt es zurück — auch die Leer-Rückfrage.
    @Test func aLockWithdrawsAnOpenOffer() {
        let coordinator = SourceSwitchCoordinator.shared
        coordinator.setRefreshOfferPresentable(true)
        coordinator.presentRefreshOffer(makeSnapshot())

        coordinator.setRefreshOfferPresentable(false)

        #expect(coordinator.pendingRefreshOffer == nil)
        coordinator.setRefreshOfferPresentable(true)
    }

    // MARK: - Regression (PR #458): veraltete Auswertung nach einem Quellenwechsel

    /// `evaluateAutomaticRefreshIfNeeded` selbst hängt an `@Query`/`@AppStorage`-Zugriffen über
    /// eine echte `AppRootView`-Instanz und lässt sich in einem gehosteten Test nicht
    /// deterministisch mitten in den `await`s anhalten, um einen Wechsel „währenddessen"
    /// nachzustellen. Deshalb testet dieser Block direkt die reine Prüfung
    /// `AutoRefreshFreshnessCheck.isStillValid`, die die Funktion dafür verwendet — sie kapselt
    /// die gesamte Entscheidung, ob eine schon berechnete Auswertung noch angewendet werden darf.

    /// Regression: Während der Auswertung für Quelle A wurde die committed aktive
    /// Quelle auf B umgestellt — kein Angebot, kein Start für A.
    @Test func isStillValidRejectsWhenTheCommittedSourceChangedDuringEvaluation() {
        let evaluatedSourceID = UUID()
        let nowActiveSourceID = UUID()

        let isValid = AutoRefreshFreshnessCheck.isStillValid(
            capturedSourceID: evaluatedSourceID,
            currentCommittedSourceID: nowActiveSourceID,
            currentSourceIDs: [evaluatedSourceID, nowActiveSourceID],
            isCancelled: false
        )

        #expect(!isValid)
    }

    /// Regression: Die Quelle wurde während der Auswertung gelöscht — sie steht
    /// zwar noch als committed aktive Quelle, ist aber nicht mehr in `allSources`.
    @Test func isStillValidRejectsWhenTheSourceWasDeletedDuringEvaluation() {
        let deletedSourceID = UUID()

        let isValid = AutoRefreshFreshnessCheck.isStillValid(
            capturedSourceID: deletedSourceID,
            currentCommittedSourceID: deletedSourceID,
            currentSourceIDs: [],
            isCancelled: false
        )

        #expect(!isValid)
    }

    /// `.task(id:)` hat wegen der geänderten `AutoRefreshTriggerID` bereits neu gestartet und die
    /// laufende Auswertung storniert — auch das darf kein Anwenden mehr erlauben, selbst wenn die
    /// beiden anderen Prüfungen (noch) unauffällig wären.
    @Test func isStillValidRejectsWhenTheTaskWasCancelled() {
        let sourceID = UUID()

        let isValid = AutoRefreshFreshnessCheck.isStillValid(
            capturedSourceID: sourceID,
            currentCommittedSourceID: sourceID,
            currentSourceIDs: [sourceID],
            isCancelled: true
        )

        #expect(!isValid)
    }

    /// Der unauffällige Fall: nichts hat sich während der Auswertung geändert.
    @Test func isStillValidAcceptsWhenNothingChangedDuringEvaluation() {
        let sourceID = UUID()

        let isValid = AutoRefreshFreshnessCheck.isStillValid(
            capturedSourceID: sourceID,
            currentCommittedSourceID: sourceID,
            currentSourceIDs: [sourceID],
            isCancelled: false
        )

        #expect(isValid)
    }

    // MARK: - B-777: Player-Präsenz blockiert den Entscheider VOR `beginEvaluation`

    /// Läuft irgendwo ein Player, darf `automaticRefreshPlan` weder auswerten noch die
    /// Wiederbewaffnungsfrist verbrauchen (Nutzerentscheid 2026-09-03) — sonst wäre die Quelle
    /// nach dem Film für eine Stunde gesperrt, obwohl nie wirklich geprüft wurde. Der einzig von
    /// außen beobachtbare Beweis dafür, dass der übersprungene Aufruf wirklich NICHTS verbraucht
    /// hat: Nach dem Freigeben liefert derselbe Aufruf einen Plan, dessen Ticket sich noch claimen
    /// lässt — hätte der Skip bereits eine Frist gesetzt, liefe `claim` jetzt leer.
    @Test func automaticRefreshPlanSkipsWhilePlayerPresentAndBurnsNoRearmWindow() async throws {
        let tracker = PlayerPresenceTracker.shared
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let source = makeSnapshot(id: sourceID)

        tracker.register()
        let skipped = await SourceSwitchCoordinator.shared.automaticRefreshPlan(
            source: source, sourceID: sourceID, container: container, trigger: .appForeground
        )
        #expect(skipped == nil)

        tracker.unregister()
        let evaluated = await SourceSwitchCoordinator.shared.automaticRefreshPlan(
            source: source, sourceID: sourceID, container: container, trigger: .appForeground
        )
        let evaluation = try #require(evaluated)
        #expect(AutoRefreshArbiter.shared.claim(evaluation.ticket, now: .now))
    }

    /// **Zähler statt Bool** (`PlayerPresenceTracker`-Doku): Bei einer Übergabe kann kurz eine
    /// zweite Anmeldung stehen, bevor die erste abgemeldet ist — erst die ZWEITE Abmeldung darf
    /// den Merker wieder freigeben.
    @Test func counterRequiresBothUnregistersBeforePresenceClears() {
        let tracker = PlayerPresenceTracker.shared
        tracker.register()
        tracker.register()
        #expect(tracker.isPlayerPresent)

        tracker.unregister()
        #expect(tracker.isPlayerPresent)

        tracker.unregister()
        #expect(!tracker.isPlayerPresent)
    }

    /// **Der Player erscheint WÄHREND der Auswertung.** Die Vorprüfung
    /// im Planer liegt vor dessen `await`s und kann diesen Fall nicht sehen. Ohne das Tor an der
    /// Mutationsgrenze landete das Angebot trotzdem im Zustand, `.onChange` startete den Import,
    /// und das Vollbild läge wieder unter dem Player.
    ///
    /// **Warum die Entscheidung hier von Hand gebaut wird, statt den Planer zu rufen:** In einem
    /// leeren Testspeicher hat die Quelle null Kanäle — der Planer liefert dann die
    /// B-720-Rückfrage, nie `.refresh`, und der Test wäre trivial grün, ohne die geprüfte Stelle je
    /// zu erreichen. Genau so ist ein erster Anlauf dieses Tests durchgefallen: grün mit **und**
    /// ohne Fix. Die Entscheidung wird deshalb direkt gesetzt; geprüft wird die Grenze, nicht der
    /// Weg dorthin.
    @Test func aRefreshOfferIsDiscardedWhenAPlayerAppearsDuringTheEvaluation() {
        let tracker = PlayerPresenceTracker.shared
        let coordinator = SourceSwitchCoordinator.shared
        coordinator.dismissRefreshOffer()

        // Gegenprobe: ohne Player entsteht das Angebot wirklich — sonst prüfte der Test unten
        // nichts. Eigene Quelle, weil das Angebot die Wiederbewaffnungsfrist verbraucht.
        let gegenprobe = makeSnapshot()
        coordinator.applyAutomaticRefreshEvaluation(staleEvaluation(for: gegenprobe.id), source: gegenprobe)
        #expect(coordinator.pendingRefreshOffer?.id == gegenprobe.id)
        coordinator.dismissRefreshOffer()

        // Und jetzt derselbe Aufruf für eine zweite Quelle, während ein Film läuft.
        let source = makeSnapshot()
        let entscheidung = staleEvaluation(for: source.id)
        tracker.register()
        coordinator.applyAutomaticRefreshEvaluation(entscheidung, source: source)
        #expect(
            coordinator.pendingRefreshOffer == nil,
            "kein Angebot, solange ein Player präsent ist"
        )

        // Eine Ablehnung darf nichts verbrauchen: Nach dem Schließen ist der Anlauf noch möglich.
        tracker.unregister()
        #expect(AutoRefreshArbiter.shared.claim(entscheidung.ticket, now: .now))
    }
}

// MARK: - Echter Vordergrund-Auslöser, gleichzeitige Starts

@MainActor @Observable private final class ForegroundModel {
    var isActive = true
}

/// Hängt den echten Auslöser (`EPGReconcileWatcher`) in einen Baum mit `@Query`, wie die Wurzelansicht es tut.
private struct WatcherHarness: View {
    @Query private var sources: [Source]
    let model: ForegroundModel
    let cache: ChannelCacheRepository
    let store: EPGAddressStore

    var body: some View {
        EPGReconcileWatcher(
            sources: sources, isActive: model.isActive, isTreeEnabled: true, cache: cache, addressStore: store, gateIsOpen: true
        )
    }
}

/// Ein Adressspeicher, dessen Aufzählung der Vermerke anhält oder einmal scheitert.
private final class GatedPendingStore: EPGAddressStoring, @unchecked Sendable {
    private let base: EPGAddressStore
    private let lock = NSLock()
    private var calls = 0
    private var failures = 0
    private let release = DispatchSemaphore(value: 0)
    private var blocks = false

    init(_ base: EPGAddressStore, blocks: Bool = false, failures: Int = 0) {
        self.base = base
        self.blocks = blocks
        self.failures = failures
    }

    var pendingCalls: Int { lock.withLock { calls } }
    func letGo() { release.signal() }

    func pendingWrites() throws -> [(entryID: UUID, version: UUID)] {
        let (shouldBlock, shouldFail) = lock.withLock { () -> (Bool, Bool) in
            calls += 1
            let fail = failures > 0
            if fail { failures -= 1 }
            return (blocks && calls == 1, fail)
        }
        if shouldFail { throw EPGAddressStoreError.unreadable }
        if shouldBlock { _ = release.wait(timeout: .now() + 20) }
        return try base.pendingWrites()
    }

    func save(entryID: UUID, address: String, version: UUID) throws -> UUID {
        try base.save(entryID: entryID, address: address, version: version)
    }
    func load(entryID: UUID, version: UUID) throws -> String { try base.load(entryID: entryID, version: version) }
    func versionState(entryID: UUID, version: UUID) -> EPGAddressVersionState {
        base.versionState(entryID: entryID, version: version)
    }
    func versions(entryID: UUID) throws -> [UUID] { try base.versions(entryID: entryID) }
    func delete(entryID: UUID, version: UUID) throws { try base.delete(entryID: entryID, version: version) }
    func deleteAll(entryID: UUID) throws { try base.deleteAll(entryID: entryID) }
    func purgeVersions(ofEntries entryIDs: Set<UUID>) throws -> Int { try base.purgeVersions(ofEntries: entryIDs) }
    func markPending(entryID: UUID, version: UUID) throws { try base.markPending(entryID: entryID, version: version) }
    func clearPending(entryID: UUID, version: UUID) throws { try base.clearPending(entryID: entryID, version: version) }
}

extension EPGReconcileHostedTests {
    /// A-02/A-07: Über den **echten** Auslöser — eine Szene im Fenster, ihr Wechsel in Hintergrund und Vordergrund —,
    /// bei unveränderten Zeilen: Der zweite Lauf fordert sich selbst an und löscht die verspätete Fassung.
    @Test func a23ALateVersionOfADeletedSourceFallsOnTheNextForeground() async throws {
        let service = makeService()
        defer { cleanUp(service) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let addresses = store(service)
        let cache = ChannelCacheRepository.make(modelContainer: container)
        cache.setSourcesGateForTesting(true)
        cache.setEPGAddressStoreForTesting(addresses)
        EPGCoordinatorEntry.resetStartRecoveryForTesting()
        defer { EPGRefreshCoordinator.release(container: container) }
        let deleted = UUID()
        try insert([row(.create, deleted, version: UUID()), row(.delete, deleted, counter: 1, at: 1)], into: container)
        let coordinator = EPGCoordinatorEntry.coordinator(container: container, cache: cache)
        let model = ForegroundModel()
        let host = UIHostingController(
            rootView: WatcherHarness(model: model, cache: cache, store: addresses).modelContainer(container)
        )
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        // Start: Der Auslöser des Baums fordert den ersten Abgleich an.
        #expect(await waitFor { await coordinator.reconcileRunCount >= 1 })
        #expect(await settles(coordinator))
        let runsAtStart = await coordinator.reconcileRunCount
        let late = try addresses.save(entryID: deleted, address: "https://spaet.example.test/guide.xml")

        // Hintergrund und wieder Vordergrund, ohne dass sich eine Zeile ändert.
        model.isActive = false
        try await Task.sleep(for: .milliseconds(100))
        #expect(await coordinator.reconcileRunCount == runsAtStart, "im Hintergrund läuft nichts")
        model.isActive = true

        #expect(await waitFor { addresses.versionState(entryID: deleted, version: late) == .absent })
        #expect(await coordinator.reconcileRunCount > runsAtStart, "der Vordergrundwechsel forderte einen weiteren Lauf an")
    }

    func waitFor(_ condition: @escaping () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test func twoConcurrentStartsRunTheRecoveryOnce() async throws {
        let service = makeService()
        defer { cleanUp(service) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let base = store(service)
        let entry = UUID(), version = UUID()
        try base.markPending(entryID: entry, version: version)
        try base.save(entryID: entry, address: "https://verwaist.example.test/x.xml", version: version)
        let gated = GatedPendingStore(base, blocks: true)
        EPGCoordinatorEntry.resetStartRecoveryForTesting()
        defer { EPGCoordinatorEntry.resetStartRecoveryForTesting() }

        let first = Task { await EPGCoordinatorEntry.recoverPendingWritesOnceAtStart(container: container, addressStore: gated, gateIsOpen: true) }
        #expect(await waitFor { gated.pendingCalls == 1 }, "der erste Start arbeitet")
        let second = await EPGCoordinatorEntry.recoverPendingWritesOnceAtStart(container: container, addressStore: gated, gateIsOpen: true)
        #expect(second == nil, "ein zweiter Start überspringt, solange der erste arbeitet")
        #expect(gated.pendingCalls == 1)
        gated.letGo()

        #expect(await first.value == 1)
        #expect(gated.pendingCalls == 1, "genau eine Abarbeitung des Vermerks")
        #expect(base.versionState(entryID: entry, version: version) == .absent)
        #expect(await EPGCoordinatorEntry.recoverPendingWritesOnceAtStart(
            container: container, addressStore: gated, gateIsOpen: true
        ) == nil, "danach einmal je Prozess")
    }

    @Test func aFailedStartRecoveryAllowsALaterAttempt() async throws {
        let service = makeService()
        defer { cleanUp(service) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let base = store(service)
        let entry = UUID(), version = UUID()
        try base.markPending(entryID: entry, version: version)
        try base.save(entryID: entry, address: "https://verwaist.example.test/x.xml", version: version)
        let flaky = GatedPendingStore(base, failures: 1)
        EPGCoordinatorEntry.resetStartRecoveryForTesting()
        defer { EPGCoordinatorEntry.resetStartRecoveryForTesting() }

        #expect(await EPGCoordinatorEntry.recoverPendingWritesOnceAtStart(
            container: container, addressStore: flaky, gateIsOpen: true
        ) == nil, "Fehler: kein Ergebnis")
        #expect(base.versionState(entryID: entry, version: version) == .present, "der Vermerk bleibt")
        #expect(await EPGCoordinatorEntry.recoverPendingWritesOnceAtStart(
            container: container, addressStore: flaky, gateIsOpen: true
        ) == 1, "der spätere Versuch läuft")
    }
}
