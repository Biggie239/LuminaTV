import Foundation
import IPTVModels
import IPTVPlayerSession
import IPTVPresence
import IPTVPresenceCloud
import IPTVPresenceLocal

/// Besitzt den Präsenz-Link im lokalen Netz und hält ihn mit dem Zustand der App im Gleichschritt
/// (B-860 PR 3b). Der Link läuft **nur**, solange alles zutrifft:
///
/// - eine Präsenz-Sitzung läuft und der Schlüssel ist abgeglichen (`keyReady`),
/// - die App ist im Vordergrund,
/// - der Vorab-Satz zu „Lokales Netzwerk“ wurde auf diesem Gerät beantwortet (`LocalNetworkConsent`),
/// - es gibt ein Konto mit Verbindungsgrenze 1 (sonst gibt es nichts abzustimmen).
///
/// Fällt eine Bedingung weg (Hintergrund, Reset, iCloud-Abgleich aus, Abmeldung, Kontowechsel), baut der Controller
/// Listener, Browser und Verbindungen vollständig ab; die Peer-Tabelle gehört dem Center und bleibt (lokale Einträge
/// verfallen von selbst). **Keine Protokolle** mit Namen oder Konten.
///
/// **Aufbau, strukturell statt Einzelfall (PR #632).** Zwei Schichten:
///
/// 1. **Eingänge sind synchron.** Jeder Eingang — `keyReady`, `halted`, `resumed`, Sitzungsstart, Sitzungsende,
///    Vordergrund, Hintergrund, Kontowechsel (= neuer Sitzungsstart), Schlüsselwechsel, Vorab-Satz beantwortet — ändert
///    den Zustand und die **Generation** sofort, baut bei Bedarf ab und wartet nie auf eine Abstimmung oder auf Netz.
///    Der Ereignisstrom des Centers (geordnet, damit `halted`/`resumed` ihre Reihenfolge behalten) hat genau einen
///    Verbraucher, und der ruft nur diese Eingänge.
/// 2. **Abstimmungen sind eigene Tasks mit Ticket.** Aufbauende Eingänge starten eine neue Abstimmung und entwerten
///    die ältere (Generation + Abbruch). Eine Abstimmung liest Schlüssel, Geräte-Kennung und Konto über `await`s hinweg
///    und darf den Link nur anlegen, wenn die Generation danach **ohne `await`** unverändert ist.
///
/// Damit kann kein langsamer Kontenabruf einen Halt aufhalten, und kein Halt wird von einer älteren Abstimmung überholt.
actor LocalPresenceController {
    /// Alles, was der Controller von außen braucht — das Center in Produktion, Fakes in den Tests.
    struct Ports: Sendable {
        /// Liegt ein abgeglichener, nutzbarer Schlüssel vor?
        let hasValidKey: @Sendable () async -> Bool
        let ownDeviceID: @Sendable () async -> PresenceDeviceID?
        /// Gibt es ein Konto mit Verbindungsgrenze 1?
        let hasLimitOneAccount: @Sendable () async -> Bool
        let makeTransport: @Sendable () -> any LocalLinkTransport
        let makeLinkPorts: @Sendable () -> LocalLinkPorts
        let introShown: @Sendable () -> Bool
        /// Meldet dem Controller Schlüsselwechsel und Lebenszyklusereignisse des Centers.
        let installHandlers: @Sendable (
            _ keyChanged: @escaping @Sendable () -> Void,
            _ lifecycle: @escaping @Sendable (PresenceLifecycleEvent) -> Void
        ) async -> Void
    }

    private let ports: Ports
    private var sessionActive = false
    private var foreground = false
    private var generation: UInt64 = 0
    /// **Offene Pflicht:** Die Kontenabfrage muss neu gelesen werden, auch wenn schon ein Link läuft (Vordergrundwechsel).
    /// Sie ist Zustand des Controllers, nicht Parameter eines Auftrags: Eine ersetzende Abstimmung übernimmt sie
    /// (ODER-Verknüpfung), eine entwertete oder abgebrochene lässt sie stehen, und erst eine Abstimmung mit aktuellem
    /// Ticket, die das Konto tatsächlich gelesen hat, löscht sie. Weitere solche Pflichten gibt es nicht: `reconcile`
    /// hat keinen anderen Parameter, und Schlüsselwechsel ruft `keyDidChange` direkt am Link.
    private var accountRecheckPending = false
    private var link: LocalPresenceLink?
    private var eventPump: Task<Void, Never>?
    /// Laufende Abstimmungen (Ticket → Task). Entwertete laufen aus, tun aber nichts mehr.
    private var reconciliations: [UInt64: Task<Void, Never>] = [:]

    init(ports: Ports) {
        self.ports = ports
    }

    var isRunning: Bool { link != nil }
    /// Nur für Tests: Generation und Zahl der noch laufenden (auch entwerteten) Abstimmungen.
    var currentGeneration: UInt64 { generation }
    var pendingReconciliations: Int { reconciliations.count }

    // MARK: - Eingänge (synchron im Zustand, ohne Warten auf Abstimmungen)

    /// Sitzungsstart. Gilt auch für einen **Kontowechsel**: Eine neue Sitzung beginnt ohne den Link der alten.
    func sessionStarted() async {
        invalidate()
        // Ohne Link gibt es nichts neu zu prüfen: Ein Start liest das Konto ohnehin.
        accountRecheckPending = false
        await teardown()
        sessionActive = true
        let controller = self
        // Ein Strom statt eines Tasks je Ereignis: `halted` und `resumed` behalten ihre Reihenfolge. Der Verbraucher
        // ruft nur die synchronen Eingänge und wartet nie auf eine Abstimmung.
        let (events, continuation) = AsyncStream.makeStream(of: PresenceLifecycleEvent.self)
        eventPump?.cancel()
        eventPump = Task { [weak controller] in
            for await event in events { await controller?.handle(event) }
        }
        await ports.installHandlers(
            { Task { await controller.keyChanged() } },
            { continuation.yield($0) }
        )
        scheduleReconciliation()
    }

    func sessionEnded() async {
        invalidate()
        accountRecheckPending = false
        sessionActive = false
        eventPump?.cancel()
        eventPump = nil
        await teardown()
    }

    func foregroundChanged(_ isForeground: Bool) async {
        invalidate()
        foreground = isForeground
        if isForeground {
            // Beim Wechsel in den Vordergrund wird die Grenze-1-Bedingung neu gelesen.
            scheduleReconciliation(recheckAccount: true)
        } else {
            // Nach dem Abbau gibt es keinen Link mehr, dessen Berechtigung neu zu prüfen wäre.
            accountRecheckPending = false
            await teardown()
        }
    }

    func introAcknowledged() { scheduleReconciliation() }

    /// Ein Lebenszyklusereignis des Centers (vom Strom-Verbraucher gerufen).
    func handle(_ event: PresenceLifecycleEvent) async {
        switch event {
        case .keyReady, .resumed:
            scheduleReconciliation()
        case .halted:
            // Entwertet jede laufende Abstimmung sofort; der Abbau braucht keine eigene.
            invalidate()
            accountRecheckPending = false
            await teardown()
        }
    }

    /// Die eigene Tätigkeit hat sich geändert: Die anderen sollen es sofort im WLAN erfahren, nicht erst
    /// über den 120-s-Tick oder iCloud.
    func ownActivityChanged() async {
        await link?.broadcastPresence()
    }

    private func keyChanged() async {
        if let link {
            await link.keyDidChange()
        } else {
            scheduleReconciliation()
        }
    }

    // MARK: - Generation und Abstimmungen

    /// Entwertet alle laufenden Abstimmungen (Generation hoch, Tasks abbrechen).
    private func invalidate() {
        generation &+= 1
        for task in reconciliations.values { task.cancel() }
    }

    /// Startet eine neue Abstimmung und entwertet die älteren.
    private func scheduleReconciliation(recheckAccount: Bool = false) {
        // Pflichten sammeln, nie überschreiben: Der Ersatz übernimmt alles Offene.
        if recheckAccount { accountRecheckPending = true }
        invalidate()
        let ticket = generation
        reconciliations[ticket] = Task { [weak self] in
            await self?.reconcile(ticket: ticket)
            await self?.finished(ticket)
        }
    }

    private func finished(_ ticket: UInt64) { reconciliations[ticket] = nil }

    private func isCurrent(_ ticket: UInt64) -> Bool { generation == ticket && !Task.isCancelled }

    /// Eine Abstimmung: Bedingungen lesen (jeder `await` ist ein Wartepunkt: Schlüssel, Geräte-Kennung, Konto), nach
    /// jedem das Ticket prüfen, zuletzt ohne `await` anlegen.
    private func reconcile(ticket: UInt64) async {
        // Ein Task startet verzögert: Wurde er vor dem ersten Lauf entwertet, tut er nichts (auch nichts Lesendes).
        guard isCurrent(ticket) else { return }
        guard sessionActive, foreground, ports.introShown() else {
            await teardownIfCurrent(ticket)
            return
        }
        guard let deviceID = await readKeyAndDevice(ticket) else {
            await teardownIfCurrent(ticket)
            return
        }
        if link != nil, !accountRecheckPending { return }
        let hasAccount = await ports.hasLimitOneAccount()
        // Überholt: Die Pflicht bleibt stehen, der Ersatz erfüllt sie.
        guard isCurrent(ticket) else { return }
        // Das Konto wurde mit aktuellem Ticket gelesen — die Pflicht ist erfüllt, egal wie die Antwort lautet.
        accountRecheckPending = false
        guard hasAccount else {
            await teardown()
            return
        }
        // Die letzte Prüfung: ohne `await` bis zum Anlegen. Nur ein Ergebnis der aktuellen Generation, in aktiver Sitzung,
        // im Vordergrund und ohne laufenden Link darf den Start festschreiben.
        guard isCurrent(ticket), sessionActive, foreground, link == nil else { return }
        let created = LocalPresenceLink(
            ownDeviceID: deviceID, transport: ports.makeTransport(), ports: ports.makeLinkPorts()
        )
        link = created
        await created.start()
    }

    /// Wartepunkte Schlüssel und Geräte-Kennung; `nil`, wenn sie fehlen oder die Abstimmung überholt wurde.
    private func readKeyAndDevice(_ ticket: UInt64) async -> PresenceDeviceID? {
        guard await ports.hasValidKey(), isCurrent(ticket) else { return nil }
        guard let deviceID = await ports.ownDeviceID(), isCurrent(ticket) else { return nil }
        return deviceID
    }

    /// Baut nur ab, wenn die Abstimmung noch gilt (eine überholte überlässt es dem Eingang, der sie entwertet hat).
    private func teardownIfCurrent(_ ticket: UInt64) async {
        if isCurrent(ticket) { await teardown() }
    }

    private func teardown() async {
        guard let stopped = link else { return }
        link = nil
        await stopped.stop()
    }

    // MARK: - Bitte um Vorfahrt (Sender)

    /// Bittet `device` um Vorfahrt auf `account`. Nur erreichbare Geräte (authentifizierte Verbindung); sonst
    /// sofort `unreachable`. Die Antwortfrist (3 s) hält der Link ein.
    ///
    /// Die Wirkung (Ticket, Wecker, Versand) geschieht im Tor des Links unter der Startfreigabe (B-907 PR 3b, S7).
    func requestYield(
        from device: PresenceDeviceID, account: String, permit: PlaybackStartPermit
    ) async -> PlaybackYieldOutcome {
        guard let link, await link.reachableDevices().contains(device) else { return .unreachable }
        switch await link.requestYield(
            to: device, account: account, sendingIf: { body in permit.performIfValid(body) }
        ) {
        case .granted: return .granted
        case .refused, .notApplicable: return .refused
        case .unreachable: return .unreachable
        }
    }
}

extension LocalPresenceController.Ports {
    /// Der Produktionsweg: Center, Netz-Transport und Konsens-Merker.
    static func live(
        center: PresenceCenter,
        hasLimitOneAccount: @escaping @Sendable () async -> Bool,
        yieldRequested: @escaping @Sendable (String, PresenceDeviceID) async -> PresenceYieldResult
    ) -> Self {
        .init(
            hasValidKey: { await center.currentKey() != nil },
            ownDeviceID: { await center.ownDeviceID() },
            hasLimitOneAccount: hasLimitOneAccount,
            makeTransport: { NetworkLocalLinkTransport() },
            makeLinkPorts: {
                LocalLinkPorts(
                    currentKey: { await center.currentKey().map(LocalLinkKey.init(key:)) },
                    ownPayload: { await center.makeLocalPresencePayload() },
                    ingest: { payload, receivedAt in _ = await center.ingestLocal(payload, receivedAt: receivedAt) },
                    keyIDMismatch: { _ in
                        await center.refetchKeyAfterLocalMismatch() == .completed ? .completed : .skipped
                    },
                    yieldRequested: { account, device in await yieldRequested(account, device) }
                )
            },
            introShown: { LocalNetworkConsent.introShown },
            installHandlers: { keyChanged, lifecycle in
                await center.setKeyChangeHandler(keyChanged)
                await center.setLifecycleHandler(lifecycle)
            }
        )
    }
}
