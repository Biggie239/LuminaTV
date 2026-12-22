import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// Der Monitor und die neuen Phasen (B-743, PR 2).
///
/// **Was hier geprüft wird und was nicht:** Die Entscheidung selbst liegt in
/// `ResetSignalDecider` und ist dort über Werten geprüft — diese Suite prüft, was der Monitor
/// mit der Antwort macht: adoptieren ohne Meldung, melden mit Scope, schweigen bei belegtem
/// Marker. Sie startet keine SwiftUI-Ansicht; ob die Karte am Gerät erscheint, sagt erst die
/// Abnahme.
@MainActor
@Suite(.serialized) struct ResetSignalMonitorHostedTests {
    private func container() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private func signal(
        _ nummer: Int, voll: Bool = true, alter: TimeInterval = 0
    ) -> ResetSignal {
        ResetSignal(
            number: nummer,
            wipesDeviceState: voll,
            createdAt: Date().addingTimeInterval(alter)
        )
    }

    private func einfuegen(_ signale: [ResetSignal], in container: ModelContainer) throws {
        let context = ModelContext(container)
        signale.forEach { context.insert($0) }
        try context.save()
    }

    // --- Adoptieren statt ausführen ---

    /// **Ein Gerät ohne Cursor gilt als frisch** (Entscheid 9). Es zieht den Stand nach und
    /// meldet nichts — der Reset ist an ihm vorbeigegangen.
    @Test func aFreshDeviceAdoptsSilently() throws {
        let container = try container()
        try einfuegen([signal(3), signal(7)], in: container)
        let cursor = MemoryResetSignalCursorStore()
        let monitor = ResetSignalMonitor(cursorStore: cursor)

        monitor.check(container: container, ownMarkerIsBusy: false)

        #expect(monitor.pendingScope == nil, "Ein frisches Gerät darf nichts melden.")
        #expect(cursor.load()?.executedNumber == 7)
    }

    /// Die Basislinie entsteht beim Abschluss des Onboardings — vorher gibt es keine.
    @Test func theBaselineIsWrittenOnce() throws {
        let container = try container()
        try einfuegen([signal(4)], in: container)
        let cursor = MemoryResetSignalCursorStore()
        let monitor = ResetSignalMonitor(cursorStore: cursor)

        monitor.writeBaselineIfNeeded(container: container)
        let erste = cursor.load()
        #expect(erste?.executedNumber == 4)

        // Zweiter Aufruf überschreibt nichts — wer das Onboarding nach einem Reset erneut
        // durchläuft, hat seinen Stand schon.
        try einfuegen([signal(9)], in: container)
        monitor.writeBaselineIfNeeded(container: container)
        #expect(cursor.load()?.executedNumber == 4)
        #expect(cursor.load()?.baselineDate == erste?.baselineDate)
    }

    // --- Melden ---

    @Test func aNewFullSignalIsReported() throws {
        let container = try container()
        try einfuegen([signal(5, voll: true)], in: container)
        let cursor = MemoryResetSignalCursorStore(
            initial: ResetSignalCursor(executedNumber: 1, baselineDate: .distantPast)
        )
        let monitor = ResetSignalMonitor(cursorStore: cursor)

        monitor.check(container: container, ownMarkerIsBusy: false)

        #expect(monitor.pendingScope == .remoteFull(number: 5))
    }

    @Test func aNewCleanupSignalIsReported() throws {
        let container = try container()
        try einfuegen([signal(5, voll: false)], in: container)
        let cursor = MemoryResetSignalCursorStore(
            initial: ResetSignalCursor(executedNumber: 1, baselineDate: .distantPast)
        )
        let monitor = ResetSignalMonitor(cursorStore: cursor)

        monitor.check(container: container, ownMarkerIsBusy: false)

        #expect(monitor.pendingScope == .remoteCleanup(number: 5))
    }

    /// **Der eigene Marker hat Vorrang.** Ein laufender eigener Reset wird zuerst zu Ende
    /// gebracht; sonst überschrieben sich zwei Läufe im selben Marker.
    @Test func aBusyMarkerSilencesTheMonitor() throws {
        let container = try container()
        try einfuegen([signal(5)], in: container)
        let cursor = MemoryResetSignalCursorStore(
            initial: ResetSignalCursor(executedNumber: 1, baselineDate: .distantPast)
        )
        let monitor = ResetSignalMonitor(cursorStore: cursor)

        monitor.check(container: container, ownMarkerIsBusy: true)

        #expect(monitor.pendingScope == nil)
        #expect(cursor.load()?.executedNumber == 1, "Auch der Cursor bleibt unberührt.")
    }

    /// Die Meldung wird genau einmal verbraucht — sonst startete ein zweiter Prüfzeitpunkt
    /// denselben Lauf ein zweites Mal.
    @Test func thePendingScopeIsConsumedOnce() throws {
        let container = try container()
        try einfuegen([signal(5)], in: container)
        let monitor = ResetSignalMonitor(
            cursorStore: MemoryResetSignalCursorStore(
                initial: ResetSignalCursor(executedNumber: 1, baselineDate: .distantPast)
            )
        )

        monitor.check(container: container, ownMarkerIsBusy: false)
        #expect(monitor.consumePendingScope() == .remoteFull(number: 5))
        #expect(monitor.consumePendingScope() == nil)
    }

    /// Eine zweite Prüfung, während schon eine Meldung ansteht, darf sie nicht überschreiben.
    @Test func aSecondCheckDoesNotOverwriteAPendingScope() throws {
        let container = try container()
        try einfuegen([signal(5, voll: true)], in: container)
        let monitor = ResetSignalMonitor(
            cursorStore: MemoryResetSignalCursorStore(
                initial: ResetSignalCursor(executedNumber: 1, baselineDate: .distantPast)
            )
        )

        monitor.check(container: container, ownMarkerIsBusy: false)
        try einfuegen([signal(9, voll: false)], in: container)
        monitor.check(container: container, ownMarkerIsBusy: false)

        #expect(monitor.pendingScope == .remoteFull(number: 5))
    }

    // --- Die neue Phase und der Fehler-Vorsatz ---

    @Test func thePendingPhaseCarriesItsScope() {
        let phase = AppResetPhase.remoteResetPending(.remoteCleanup(number: 12))
        #expect(phase.pendingRemoteScope == .remoteCleanup(number: 12))
        #expect(AppResetPhase.released.pendingRemoteScope == nil)
    }

    /// Die Erklärkarte ist kein laufender Reset — sonst zeigte das Vollbild einen
    /// Fortschrittsbalken für Arbeit, die noch gar nicht begonnen hat.
    @Test func thePendingPhaseIsNotActivelyRunning() {
        #expect(!AppResetPhase.remoteResetPending(.remoteFull(number: 1)).isActivelyRunning)
    }

    /// **Der Vorsatz hängt am Scope des Markers**, nicht an einer Vermutung: Ein ferngesteuerter
    /// Lauf bekommt ihn, der eigene nicht.
    @Test func theFailurePreambleOnlyAppearsForRemoteRuns() {
        let fern = AppResetFailureOffer(
            state: AppResetPersistedState(
                isRunning: true, lastCompletedStep: .deleteSynced,
                scope: .remoteCleanup(number: 3)
            )
        )
        let eigen = AppResetFailureOffer(
            state: AppResetPersistedState(
                isRunning: true, lastCompletedStep: .deleteSynced,
                scope: .own(broadcastWipesDeviceState: true)
            )
        )
        let alt = AppResetFailureOffer(
            state: AppResetPersistedState(isRunning: true, lastCompletedStep: .deleteSynced)
        )

        #expect(fern.isRemoteRun)
        #expect(!eigen.isRemoteRun)
        #expect(!alt.isRemoteRun, "Ein Altmarker ohne Scope ist kein Fernlauf.")
    }
}

/// Die drei Blocker zu PR #405.
///
/// **Jeder dieser Tests ist gegen den Stand OHNE seinen Fix geprüft worden** — ein
/// Regressionstest, der auch ohne den Fix besteht, wäre wertlos.
@MainActor
@Suite(.serialized) struct RemoteResetTerminalStateHostedTests {
    /// **Eine frische Installation darf keinen alten Reset nachholen.**
    ///
    /// Vorher prüfte der Monitor auch vor Abschluss des Onboardings. Ohne Cursor adoptierte er
    /// sofort und schrieb dabei eine Basislinie in der fernen Vergangenheit fest; die spätere
    /// echte Basislinie durfte sie nicht mehr ersetzen. Ein altes Signal, das erst danach
    /// eintraf, galt gegen diese Vergangenheit als „neu" — und wurde ausgeführt.
    ///
    /// Dieser Test bildet die Reihenfolge nach: Signal ist schon da, Onboarding wird
    /// abgeschlossen, ein älteres Signal trifft verspätet ein.
    @Test func aFreshInstallNeverExecutesALateOldSignal() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        context.insert(ResetSignal(number: 2, wipesDeviceState: true, createdAt: .distantPast))
        try context.save()

        let cursor = MemoryResetSignalCursorStore()
        let monitor = ResetSignalMonitor(cursorStore: cursor)

        // **Die fehlerhafte Reihenfolge wird ausdrücklich nachgestellt:** eine Prüfung VOR dem
        // Abschluss des Onboardings. Genau daran scheiterte der erste Anlauf — sie adoptierte
        // und schrieb dabei eine Basislinie in der fernen Vergangenheit fest.
        monitor.check(container: container, ownMarkerIsBusy: false)
        monitor.writeBaselineIfNeeded(container: container)

        let basis = try #require(cursor.load()?.baselineDate)
        #expect(
            basis.timeIntervalSinceNow > -60,
            "Die Basislinie darf nicht in der Vergangenheit liegen — sonst gilt jedes alte Signal als neu."
        )

        // Ein ÄLTERES Signal mit HÖHERER Nummer trifft verspätet ein.
        context.insert(ResetSignal(number: 9, wipesDeviceState: true, createdAt: .distantPast))
        try context.save()
        monitor.check(container: container, ownMarkerIsBusy: false)

        #expect(monitor.pendingScope == nil, "Ein Signal von vor der Installation darf nie ausgeführt werden.")
        #expect(cursor.load()?.executedNumber == 9, "Es wird adoptiert, nicht ausgeführt.")
    }

    /// Die Abschluss-Entscheidung selbst. Die eigentlichen Zusagen — dass die Aufrufer sie auch
    /// benutzen — prüfen `AppResetPhaseMappingHostedTests`; ein Test des Typs allein hätte den
    /// ursprünglichen Fehler nicht gefangen, denn der lag darin, dass niemand ihn fragte.
    @Test func theTerminalDispositionFollowsTheScope() {
        #expect(AppResetTerminalDisposition.forScope(.ownLocal) == .successCard)
        #expect(AppResetTerminalDisposition.forScope(.own(broadcastWipesDeviceState: true)) == .successCard)
        #expect(AppResetTerminalDisposition.forScope(.remoteFull(number: 3)) == .onboarding)
        #expect(AppResetTerminalDisposition.forScope(.remoteCleanup(number: 3)) == .onboarding)
        #expect(AppResetTerminalDisposition.forScope(nil) == .successCard)
    }

    /// **Der Scope eines fortgesetzten Laufs kommt aus dem Marker.**
    ///
    /// `activeScope` überlebt keinen Prozessabbruch. Ein nach einem Absturz fortgesetzter
    /// ferngesteuerter Lauf hätte am Ende die Erfolgskarte des EIGENEN Resets gezeigt — also
    /// genau in dem Fall, für den der Marker überhaupt existiert.
    ///
    /// Dieser Test stellt den Neustart nach: ein frischer Controller ohne jeden
    /// Arbeitsspeicher-Stand, dazu der persistierte Scope aus dem Marker.
    @Test func aResumedRemoteRunTakesItsScopeFromTheMarker() {
        for scope in [AppResetScope.remoteFull(number: 6), .remoteCleanup(number: 6)] {
            let controller = AppResetController()
            #expect(controller.activeScope == nil, "Nach einem Neustart ist nichts im Speicher.")

            let effektiv = controller.resolveScopeForRun(persisted: scope)

            #expect(effektiv == scope)
            #expect(
                AppResetPhase.afterSuccessfulEngineCall(didCompleteReset: true, scope: effektiv)
                    == .finishIntoOnboarding,
                "Scope \(scope): Der fortgesetzte Lauf darf keine Erfolgskarte zeigen."
            )
            // Und die Fortschrittsanzeige beschriftet danach die richtigen Schritte.
            #expect(controller.activeScope == scope)
        }
    }

    /// Der frische Start hat noch keinen Marker — dort gilt der Arbeitsspeicher-Stand.
    @Test func aFreshStartKeepsItsInMemoryScope() {
        let controller = AppResetController()
        controller.activeScope = .own(broadcastWipesDeviceState: true)

        #expect(
            controller.resolveScopeForRun(persisted: nil)
                == .own(broadcastWipesDeviceState: true)
        )
    }
}

/// Der Vorlauf-Lesevorgang des Markers (B-743).
///
/// **Ein Lesefehler ist keine Antwort** — dieselbe Regel, die `FileAppResetStateStore.load()`
/// seit B-738 trägt. Wäre sie hier verletzt, hätte ein einziger klemmender Lesevorgang während
/// der Wiederherstellung eines löschenden Fernresets zur Erfolgskarte des eigenen geführt.
@MainActor
@Suite(.serialized) struct RemoteResetPreflightHostedTests {
    /// Ein Marker-Speicher, dessen Lesen immer scheitert.
    private struct WerfenderMarkerStore: AppResetStateStoring, Sendable {
        func load() throws -> AppResetPersistedState {
            throw AppResetError.stepFailed(step: .sweep)
        }
        func save(_ state: AppResetPersistedState) throws {}
        func clear() throws {}
    }

    /// Ein Cursor-Speicher ohne Inhalt — für diesen Test ohne Bedeutung.
    private struct LeererCursorStore: ResetSignalCursorStoring, Sendable {
        func load() throws -> ResetSignalCursor? { nil }
        func save(_ cursor: ResetSignalCursor) throws {}
    }

    /// **Der Lauf startet gar nicht.** Kein Löschschritt, keine Erfolgsphase — die Karte für den
    /// unlesbaren Marker ist die richtige Antwort auf „ich weiß nicht, was hier läuft".
    @Test func anUnreadableMarkerBlocksBeforeAnyWork() async {
        let controller = AppResetController()
        // **Echte Datei-URLs, sonst prüft der Test etwas anderes.** Ohne sie scheitert auf iOS
        // schon `makeAppResetFileCleaner` an der fehlenden geschützten Datei — der Test bestünde
        // dann, weil die KOMPOSITION scheitert, und nicht, weil der Marker unlesbar ist. Genau
        // so ist er beim ersten Anlauf durchgerutscht.
        let verzeichnis = URL.temporaryDirectory
            .appending(path: "b743-preflight-\(UUID().uuidString)", directoryHint: .isDirectory)
        let location = AppResetMarkerLocation(
            store: WerfenderMarkerStore(),
            cursorStore: LeererCursorStore(),
            protectedFileURL: verzeichnis.appending(path: FileAppResetStateStore.fileName),
            protectedCursorFileURL: verzeichnis.appending(
                path: FileResetSignalCursorStore.fileName
            )
        )

        var wurdeAufgerufen = false
        await controller.attemptEngineCall(location: location, participants: []) { _ in
            wurdeAufgerufen = true
            return true
        }

        #expect(!wurdeAufgerufen, "Ein unlesbarer Marker darf keinen Löschlauf starten.")
        #expect(controller.phase == .unreadableMarker)
        #expect(controller.phase != .succeeded)
    }
}
