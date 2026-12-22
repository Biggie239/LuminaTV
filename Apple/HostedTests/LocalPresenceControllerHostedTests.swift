import Foundation
import os
import Testing
@testable import IPTVPlayer_iOS
import IPTVPresence
import IPTVPresenceCloud
import IPTVPresenceLocal

/// B-860 PR 3b: Der Lebenszyklus des `LocalPresenceController`, **strukturell** geprüft.
///
/// **Alphabet der Eingänge:** `.keyReady`, `.halted`, `.resumed` (Hook des Centers → geordneter Strom), Sitzungsstart,
/// Sitzungsende, Vordergrund, Hintergrund, Kontowechsel (= neuer Sitzungsstart), Schlüsselwechsel, Vorab-Satz beantwortet.
/// **Wartepunkte einer Abstimmung:** Schlüssel lesen (`hasValidKey`), Geräte-Kennung (`ownDeviceID`), Kontenabfrage
/// (`hasLimitOneAccount`). Die Matrix **abschaltender Eingang × Wartepunkt × Auslöser der Abstimmung (Vordergrund / `resumed` über den Strom)** hält die Abstimmung am Wartepunkt an, löst
/// dann den Eingang aus (`.halted` über den **installierten Hook**, also den echten Strom; die übrigen über die echten
/// Eintrittspunkte) und gibt erst danach frei. Erwartet je Zelle: Advertise 0, Browse 0, `isRunning == false`.
///
/// Das Tor hält nur den ersten Aufruf seines Wartepunkts; die Antwort steht schon vor dem Warten fest (eine veraltete,
/// aber „legitime“ Antwort), spätere Aufrufe lesen den dann aktuellen Zustand.
///
/// Namensliste:
///   aSupersededReconciliationNeverStartsTheLink (parametrisiert: 4 Eingänge × 3 Wartepunkte × 2 Auslöser = 24)
///   anUninterruptedReconciliationStartsTheLink
///   aReplacingReconciliationInheritsThePendingAccountRecheck (parametrisiert: 3 Ersatz-Eingänge × 3 Wartepunkte × 2 Antworten = 18)
///   aHaltBehindAPendingResumedReconciliationStillWins
///   aHaltTearsDownARunningLinkAndTheResumeEventStartsItAgainWithoutAKeyReady
///   aForegroundChangeAfterAHaltStartsTheLinkWithUnchangedKey
///   aHaltFollowedByAResumeKeepsTheEventOrder
@Suite struct LocalPresenceControllerHostedTests {
    /// Abschaltende Eingänge.
    enum Shutdown: CaseIterable, Sendable, CustomTestStringConvertible {
        case halted, sessionEnded, background, accountChange

        var testDescription: String {
            switch self {
            case .halted: "Halt (Hook)"
            case .sessionEnded: "Sitzungsende"
            case .background: "Hintergrund"
            case .accountChange: "Kontowechsel"
            }
        }
    }

    /// Was die angehaltene Abstimmung ausgelöst hat: ein Vordergrundwechsel (Eintrittspunkt) oder `resumed` über den
    /// Strom (Hook des Centers).
    enum Trigger: CaseIterable, Sendable, CustomTestStringConvertible {
        case foreground, resumedEvent

        var testDescription: String {
            switch self {
            case .foreground: "ausgelöst durch Vordergrund"
            case .resumedEvent: "ausgelöst durch resumed"
            }
        }
    }

    /// Wartepunkte einer Abstimmung.
    enum Point: CaseIterable, Sendable, CustomTestStringConvertible {
        case key, deviceID, account

        var testDescription: String {
            switch self {
            case .key: "Schlüssel"
            case .deviceID: "Geräte-Kennung"
            case .account: "Kontenabfrage"
            }
        }
    }

    private actor Gate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private(set) var entered = 0

        func wait() async {
            entered += 1
            if isOpen { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            isOpen = true
            let pending = waiters
            waiters = []
            pending.forEach { $0.resume() }
        }
    }

    /// Zählt, was der Link beim Netz anfordert.
    private final class CountingTransport: LocalLinkTransport, Sendable {
        let advertises = OSAllocatedUnfairLock<Int>(initialState: 0)
        let browses = OSAllocatedUnfairLock<Int>(initialState: 0)

        func advertise(serviceName: String) -> AsyncStream<any LocalLinkChannel> {
            advertises.withLock { $0 += 1 }
            return AsyncStream { _ in }
        }

        func browse() -> AsyncStream<LocalLinkDiscovery> {
            browses.withLock { $0 += 1 }
            return AsyncStream { _ in }
        }

        func connect(to serviceName: String) async throws -> any LocalLinkChannel {
            throw CancellationError()
        }
    }

    private struct Fixture {
        let controller: LocalPresenceController
        let transport: CountingTransport
        let gate: Gate
        let keyAvailable: OSAllocatedUnfairLock<Bool>
        /// Antwort der Kontenabfrage für alle Aufrufe, die **nach** dem Setzen beginnen.
        let accountResult: OSAllocatedUnfairLock<Bool>
        /// Der Lebenszyklus-Hook, den der Controller beim Center „registriert“ hat — wie das Center ihn aufruft.
        let lifecycle: OSAllocatedUnfairLock<(@Sendable (PresenceLifecycleEvent) -> Void)?>
        /// Das Tor zählt erst ab hier (vorher laufen alle Wartepunkte durch).
        let armed: OSAllocatedUnfairLock<Bool>
    }

    /// Der erste Aufruf des Wartepunkts `gated` hängt am Tor; alle anderen laufen durch.
    private func fixture(gated: Point?, armed initiallyArmed: Bool = true) -> Fixture {
        let transport = CountingTransport()
        let gate = Gate()
        let keyAvailable = OSAllocatedUnfairLock<Bool>(initialState: true)
        let accountResult = OSAllocatedUnfairLock<Bool>(initialState: true)
        let lifecycle = OSAllocatedUnfairLock<(@Sendable (PresenceLifecycleEvent) -> Void)?>(initialState: nil)
        let calls = OSAllocatedUnfairLock<[Point: Int]>(initialState: [:])
        let armed = OSAllocatedUnfairLock<Bool>(initialState: initiallyArmed)
        let deviceID = PresenceDeviceID()

        /// Antwort zuerst festhalten, dann (nur beim ersten Aufruf des gewählten Punkts) am Tor warten.
        @Sendable func passPoint<T: Sendable>(_ point: Point, _ answer: () -> T) async -> T {
            let result = answer()
            guard armed.withLock({ $0 }) else { return result }
            let number = calls.withLock { counts -> Int in
                counts[point, default: 0] += 1
                return counts[point] ?? 0
            }
            if gated == point, number == 1 { await gate.wait() }
            return result
        }

        let ports = LocalPresenceController.Ports(
            hasValidKey: { await passPoint(.key) { keyAvailable.withLock { $0 } } },
            ownDeviceID: { await passPoint(.deviceID) { deviceID } },
            hasLimitOneAccount: { await passPoint(.account) { accountResult.withLock { $0 } } },
            makeTransport: { transport },
            makeLinkPorts: {
                LocalLinkPorts(currentKey: { nil }, ownPayload: { nil }, ingest: { _, _ in })
            },
            introShown: { true },
            installHandlers: { _, handler in lifecycle.withLock { $0 = handler } }
        )
        return Fixture(
            controller: LocalPresenceController(ports: ports), transport: transport, gate: gate,
            keyAvailable: keyAvailable, accountResult: accountResult, lifecycle: lifecycle, armed: armed
        )
    }

    // MARK: Hilfen (begrenzte Fristen, keine festen Pausen)

    private func waitUntil(_ description: String, _ condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            await Task.yield()
        }
        Issue.record("Nicht rechtzeitig erreicht: \(description)")
        return false
    }

    private func waitUntilGateEntered(_ gate: Gate) async {
        _ = await waitUntil("Die Abstimmung erreichte den Wartepunkt") { await gate.entered > 0 }
    }

    private func waitUntilIdle(_ controller: LocalPresenceController) async {
        _ = await waitUntil("Alle Abstimmungen sind ausgelaufen") { await controller.pendingReconciliations == 0 }
    }

    /// Ein Ereignis, wie es das Center über seinen Hook liefert, und Warten, bis der Strom es verarbeitet hat
    /// (erkennbar an der erhöhten Generation).
    private func deliver(_ event: PresenceLifecycleEvent, via fixture: Fixture) async {
        let before = await fixture.controller.currentGeneration
        fixture.lifecycle.withLock { $0 }?(event)
        _ = await waitUntil("Der Strom verarbeitet \(event)") { await fixture.controller.currentGeneration != before }
    }

    private func startSession(_ fixture: Fixture) async {
        await fixture.controller.sessionStarted()
        await fixture.controller.foregroundChanged(true)
    }

    // MARK: Matrix

    /// Eine Zelle der Matrix.
    struct Cell: Sendable, CustomTestStringConvertible {
        let input: Shutdown
        let point: Point
        let trigger: Trigger
        var testDescription: String { "\(input.testDescription) × \(point.testDescription), \(trigger.testDescription)" }
    }

    static let matrix: [Cell] = Shutdown.allCases.flatMap { input in
        Point.allCases.flatMap { point in
            Trigger.allCases.map { Cell(input: input, point: point, trigger: $0) }
        }
    }

    @Test(arguments: matrix)
    func aSupersededReconciliationNeverStartsTheLink(cell: Cell) async throws {
        let (input, point, trigger) = (cell.input, cell.point, cell.trigger)
        let fixture = fixture(gated: point, armed: trigger == .foreground)
        switch trigger {
        case .foreground:
            await fixture.controller.sessionStarted()
            await fixture.controller.foregroundChanged(true)
        case .resumedEvent:
            // Erst ein ruhiger Zustand (kein Schlüssel), dann kommt `resumed` über den Strom und löst die Abstimmung aus.
            fixture.keyAvailable.withLock { $0 = false }
            await startSession(fixture)
            await waitUntilIdle(fixture.controller)
            fixture.armed.withLock { $0 = true }
            fixture.keyAvailable.withLock { $0 = true }
            await deliver(.resumed, via: fixture)
        }
        await waitUntilGateEntered(fixture.gate)

        switch input {
        case .halted:
            fixture.keyAvailable.withLock { $0 = false }
            await deliver(.halted, via: fixture)
        case .sessionEnded:
            await fixture.controller.sessionEnded()
        case .background:
            await fixture.controller.foregroundChanged(false)
        case .accountChange:
            // Die neue Sitzung gehört einem Konto ohne Verbindungsgrenze 1.
            fixture.accountResult.withLock { $0 = false }
            await fixture.controller.sessionStarted()
        }
        // Der alte Wartepunkt kehrt mit der „legitimen“, inzwischen veralteten Antwort zurück.
        await fixture.gate.open()
        await waitUntilIdle(fixture.controller)

        #expect(await fixture.controller.isRunning == false)
        #expect(fixture.transport.advertises.withLock { $0 } == 0, "Kein Advertise nach \(input.testDescription).")
        #expect(fixture.transport.browses.withLock { $0 } == 0, "Kein Browse nach \(input.testDescription).")
    }

    /// Eine Wiederaufnahme hängt am Kontentor, dahinter kommt der Halt — er darf nicht hinter
    /// der Abstimmung warten.
    @Test func aHaltBehindAPendingResumedReconciliationStillWins() async throws {
        let fixture = fixture(gated: .account)
        fixture.keyAvailable.withLock { $0 = false }
        await startSession(fixture)
        await waitUntilIdle(fixture.controller)
        #expect(await fixture.controller.isRunning == false)

        // Der Halt endet, der Schlüssel liegt wieder vor: `resumed` über den Hook, die Abstimmung hängt am Konto.
        fixture.keyAvailable.withLock { $0 = true }
        await deliver(.resumed, via: fixture)
        await waitUntilGateEntered(fixture.gate)

        // Das Center hält erneut an; `halted` kommt über denselben Hook und darf nicht warten.
        fixture.keyAvailable.withLock { $0 = false }
        await deliver(.halted, via: fixture)
        await fixture.gate.open()
        await waitUntilIdle(fixture.controller)

        #expect(await fixture.controller.isRunning == false)
        #expect(fixture.transport.advertises.withLock { $0 } == 0)
        #expect(fixture.transport.browses.withLock { $0 } == 0)
    }

    // MARK: Gegenfälle

    @Test func anUninterruptedReconciliationStartsTheLink() async throws {
        let fixture = fixture(gated: nil)
        await startSession(fixture)

        #expect(await waitUntil("Der Link läuft") { await fixture.controller.isRunning })
        #expect(await waitUntil("Veröffentlicht und gesucht") {
            fixture.transport.advertises.withLock { $0 } == 1 && fixture.transport.browses.withLock { $0 } == 1
        })
        await fixture.controller.sessionEnded()
    }

    @Test func aHaltTearsDownARunningLinkAndTheResumeEventStartsItAgainWithoutAKeyReady() async throws {
        let fixture = fixture(gated: nil)
        await startSession(fixture)
        #expect(await waitUntil("Der Link läuft") { await fixture.controller.isRunning })

        // Sync aus: Das Center hält an (Schlüssel bleibt gespeichert, liefert aber keinen).
        fixture.keyAvailable.withLock { $0 = false }
        await deliver(.halted, via: fixture)
        #expect(await fixture.controller.isRunning == false)

        // Sync an, derselbe Schlüssel: Der nächste Anlass hebt den Halt auf — das Center meldet `resumed`, NICHT
        // `keyReady` (der Schlüsselabgleich wird übersprungen).
        fixture.keyAvailable.withLock { $0 = true }
        await deliver(.resumed, via: fixture)
        #expect(await waitUntil("Zweiter Start") { fixture.transport.advertises.withLock { $0 } == 2 })
        #expect(await fixture.controller.isRunning)
        await fixture.controller.sessionEnded()
    }

    @Test func aForegroundChangeAfterAHaltStartsTheLinkWithUnchangedKey() async throws {
        let fixture = fixture(gated: nil)
        await startSession(fixture)
        #expect(await waitUntil("Der Link läuft") { await fixture.controller.isRunning })

        fixture.keyAvailable.withLock { $0 = false }
        await deliver(.halted, via: fixture)
        #expect(await fixture.controller.isRunning == false)

        // Der Halt endete still (Bedingungen wieder erfüllt); der nächste Vordergrundwechsel genügt als Anlass.
        fixture.keyAvailable.withLock { $0 = true }
        await fixture.controller.foregroundChanged(false)
        await fixture.controller.foregroundChanged(true)
        #expect(await waitUntil("Zweiter Start") { fixture.transport.advertises.withLock { $0 } == 2 })
        await fixture.controller.sessionEnded()
    }

    @Test func aHaltFollowedByAResumeKeepsTheEventOrder() async throws {
        let fixture = fixture(gated: nil)
        await startSession(fixture)
        #expect(await waitUntil("Der Link läuft") { await fixture.controller.isRunning })

        // Kurz hintereinander, ohne Warten dazwischen: Der Link muss danach laufen (kein vertauschtes
        // `resumed` vor `halted`).
        let before = await fixture.controller.currentGeneration
        fixture.lifecycle.withLock { $0 }?(.halted)
        fixture.lifecycle.withLock { $0 }?(.resumed)
        #expect(await waitUntil("Strom verarbeitet") { await fixture.controller.currentGeneration >= before + 2 })
        #expect(await waitUntil("Zweiter Start") { fixture.transport.advertises.withLock { $0 } == 2 })
        #expect(await fixture.controller.isRunning)
        await fixture.controller.sessionEnded()
    }
}

// MARK: - Konten-Neuprüfung als Pflicht

extension LocalPresenceControllerHostedTests {
    /// Aufbauende Eingänge, die eine laufende Abstimmung ersetzen.
    enum Replacement: CaseIterable, Sendable, CustomTestStringConvertible {
        case keyReady, resumed, introAcknowledged

        var testDescription: String {
            switch self {
            case .keyReady: "keyReady"
            case .resumed: "resumed"
            case .introAcknowledged: "Vorab-Satz beantwortet"
            }
        }
    }

    /// Eine Zelle der zweiten Matrix: ersetzender aufbauender Eingang während einer Konten-Neuprüfung.
    struct ReplacementCell: Sendable, CustomTestStringConvertible {
        let replacement: Replacement
        let point: Point
        /// Antwort der Kontenabfrage: `false` → der Link muss enden, `true` → er bleibt.
        let accountStillValid: Bool
        var testDescription: String {
            "\(replacement.testDescription) ersetzt Neuprüfung am \(point.testDescription), Konto \(accountStillValid ? "gültig" : "ungültig")"
        }
    }

    static let replacementMatrix: [ReplacementCell] = Replacement.allCases.flatMap { replacement in
        Point.allCases.flatMap { point in
            [true, false].map { ReplacementCell(replacement: replacement, point: point, accountStillValid: $0) }
        }
    }

    /// Die Vordergrund-Neuprüfung des Kontos ist eine Pflicht des Controllers. Ersetzt ein weiterer
    /// aufbauender Eingang die Abstimmung (an jedem Wartepunkt), muss der Ersatz sie übernehmen: Ein Link, dessen Konto
    /// nicht mehr gilt, endet; gilt es noch, bleibt er (ohne Neustart).
    @Test(arguments: replacementMatrix)
    func aReplacingReconciliationInheritsThePendingAccountRecheck(cell: ReplacementCell) async throws {
        let fixture = fixture(gated: cell.point, armed: false)
        await startSession(fixture)
        #expect(await waitUntil("Der Link läuft") { await fixture.controller.isRunning })
        await waitUntilIdle(fixture.controller)

        // Das Konto ändert sich; der Vordergrundwechsel fordert die Neuprüfung, sie hält am Wartepunkt an.
        fixture.accountResult.withLock { $0 = cell.accountStillValid }
        fixture.armed.withLock { $0 = true }
        await fixture.controller.foregroundChanged(true)
        await waitUntilGateEntered(fixture.gate)

        // Ein aufbauender Eingang ersetzt die Abstimmung, bevor die alte Antwort freigegeben wird.
        switch cell.replacement {
        case .keyReady: await deliver(.keyReady, via: fixture)
        case .resumed: await deliver(.resumed, via: fixture)
        case .introAcknowledged: await fixture.controller.introAcknowledged()
        }
        await fixture.gate.open()
        await waitUntilIdle(fixture.controller)

        #expect(await fixture.controller.isRunning == cell.accountStillValid)
        #expect(fixture.transport.advertises.withLock { $0 } == 1, "Kein Neustart, nur Abbau oder Bestand.")
    }
}
