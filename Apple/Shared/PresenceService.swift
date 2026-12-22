import Foundation
import os
import SwiftData
import IPTVDownloads
import IPTVModels
import IPTVPlayerSession
import IPTVPresence
import IPTVPresenceCloud
import IPTVSync

/// Der Geräteabgleich der App (B-860, PR 2b): hält den Präsenzdienst (`PresenceCenter`) als Prozess-
/// Singleton wie `DownloadService`, ist Ziel der Push-Delegates und Teilnehmer des App-Resets.
///
/// **Besitzer statt „irgendein Stopp“:** Der Baum, der den Dienst startet (`PresenceBootstrapModifier`),
/// entsteht nach einem Reset neu (`.id(resetGeneration)`). Sein Vorgänger meldet sich beim Verschwinden
/// ab — unabhängig und womöglich *nach* dem Start des Nachfolgers. Ein Stopp zählt deshalb nur vom
/// aktuellen Besitzer; sonst beendete der alte Baum die Sitzung des neuen.
///
/// **Keine Logs mit Namen:** Die Datei schreibt nichts; der Dienst darunter protokolliert nur Zähler und
/// Codes (ADR 0002).
final class PresenceService: @unchecked Sendable, AppResetQuiesceParticipating {
    static let shared = PresenceService()

    /// Frist für einen Push-Abruf (das System gewährt rund 30 s).
    static let pushFetchDeadline: Duration = .seconds(20)

    private let client = CloudKitPresenceZoneClient()
    private let center: PresenceCenter
    /// Der Präsenz-Link im lokalen Netz (B-860 PR 3b).
    private let local: LocalPresenceController
    private let containerBox = OSAllocatedUnfairLock<ModelContainer?>(initialState: nil)
    private let owner = OSAllocatedUnfairLock<UUID?>(initialState: nil)
    #if os(tvOS)
    /// Apple TV hat keinen Download-Koordinator, dessen Cache es mitbenutzen könnte: Der Resolver
    /// gehört dem Dienst und wird mit dem Container jeder Sitzung neu gebaut.
    private let connectionLimits = OSAllocatedUnfairLock<ConnectionLimitResolver?>(initialState: nil)
    #endif

    private init() {
        let box = containerBox
        let hasSingleConnectionAccount: @Sendable () async -> Bool = {
            guard let container = box.withLock({ $0 }) else { return false }
            let digests = try? await ChannelCacheRepository.make(modelContainer: container)
                .singleConnectionAccountDigests()
            return digests?.isEmpty == false
        }
        let center = PresenceCenter(
            client: client,
            identity: KeychainPresenceIdentityStore(),
            hasSingleConnectionAccount: hasSingleConnectionAccount
        )
        self.center = center
        local = LocalPresenceController(ports: .live(
            center: center,
            hasLimitOneAccount: hasSingleConnectionAccount,
            yieldRequested: { account, device in
                await PlaybackPresencePublisher.shared.handleYieldRequest(account: account, from: device)
            }
        ))
        Task { @MainActor in
            LocalNetworkConsent.shared.onAcknowledged = { Task { await PresenceService.shared.localNetworkIntroAcknowledged() } }
        }
    }

    // MARK: - Lebenszyklus

    func start(owner ownerID: UUID, container: ModelContainer, accountID: String, deviceName: String) async {
        owner.withLock { $0 = ownerID }
        containerBox.withLock { $0 = container }
        #if os(tvOS)
        connectionLimits.withLock { $0 = nil }
        #endif
        await center.start(accountID: accountID, deviceName: deviceName)
        await local.sessionStarted()
    }

    /// Beendet die Sitzung — nur wenn `ownerID` noch der aktuelle Besitzer ist.
    func stop(owner ownerID: UUID) async {
        let isOwner = owner.withLock { current -> Bool in
            guard current == ownerID else { return false }
            current = nil
            return true
        }
        guard isOwner else { return }
        await local.sessionEnded()
        await center.stop()
    }

    func appBecameActive() async {
        await center.appBecameActive()
        await local.foregroundChanged(true)
    }

    func appWentBackground() async {
        await local.foregroundChanged(false)
        await center.appWentBackground()
    }

    /// Reset-Teilnehmer: laufende Arbeit abbrechen. Die Sperre an den Schreibwegen des Dienstes
    /// verhindert, dass er danach (vor dem Neuaufbau des Baums) wieder schreibt.
    func cancelInFlightWork() async {
        await local.sessionEnded()
        await center.cancelInFlightWork()
    }

    // MARK: - Eigene Tätigkeit und Fremdbelegung

    func setOwnDownload(_ claim: PresenceClaim?) async {
        await center.setOwnDownload(claim)
        await local.ownActivityChanged()
    }

    /// Die eigene Wiedergabe (B-860 PR 2c), gemeldet vom `PlaybackPresencePublisher`.
    /// `false`: Das Center hat die Zuweisung wegen widerrufener Startfreigabe abgelehnt; dann entfällt auch der LAN-Anstoß.
    func setOwnPlayback(_ claim: PresenceClaim?, permit: PlaybackStartPermit) async -> Bool {
        guard await center.setOwnPlayback(claim, permit: permit) else { return false }
        await local.ownActivityChanged()
        return true
    }

    // MARK: - Lokales Netz (B-860 PR 3b)

    /// Der Vorab-Satz zu „Lokales Netzwerk“ wurde beantwortet: Der Link darf starten (und löst die Systemabfrage aus).
    func localNetworkIntroAcknowledged() async { await local.introAcknowledged() }

    /// Beim ersten Start mit Verbindungsgrenze 1: zeigt den Vorab-Satz, **wenn** iCloud ein anderes eigenes Gerät
    /// kennt, und kehrt erst nach „Weiter“ zurück (`wait`) bzw. sofort. Nie beim App-Start, nie ohne zweites Gerät.
    func askForLocalNetworkIfNeeded(wait: Bool, permit: PlaybackStartPermit) async {
        guard !LocalNetworkConsent.introShown, await center.knowsOtherDevices() else { return }
        if wait {
            await LocalNetworkConsent.shared.presentAndWait(permit: permit)
        } else {
            await MainActor.run { LocalNetworkConsent.shared.present() }
        }
    }

    /// Eine `yieldRequest` im lokalen Netz als provisorische Fremdwiedergabe eintragen.
    func ingestProvisionalPlayback(from device: PresenceDeviceID, account: String, receivedAt: Date) async -> Bool {
        await center.ingestProvisionalPlayback(from: device, account: account, receivedAt: receivedAt)
    }

    func isOwnDownloading(account: String) async -> Bool { await center.isOwnDownloading(account: account) }

    /// Bittet `device` im lokalen Netz um Vorfahrt auf `account`.
    func requestYield(
        from device: PresenceDeviceID, account: String, permit: PlaybackStartPermit
    ) async -> PlaybackYieldOutcome {
        await local.requestYield(from: device, account: account, permit: permit)
    }

    /// Das Anbieter-Konto einer Quelle bei Verbindungsgrenze 1, sonst `nil` (dann gibt es nichts zu melden).
    ///
    /// iOS fragt den Cache des Download-Koordinators (kein zweiter Resolver, kein zweites
    /// Anfragebudget). Auf Apple TV, wo es keinen Koordinator gibt, liest der Resolver des Dienstes die
    /// Grenze beim Wiedergabestart budgetiert nach.
    func playbackAccount(forSource sourceID: UUID) async -> String? {
        #if os(iOS)
        return await DownloadService.shared.playbackAccount(forSource: sourceID)
        #else
        guard let container = containerBox.withLock({ $0 }) else { return nil }
        let resolver = connectionLimits.withLock { current -> ConnectionLimitResolver in
            if let current { return current }
            let created = ConnectionLimitResolver(
                modelContainer: container, store: SourceCredentialStore.live(), transport: .live
            )
            current = created
            return created
        }
        return await resolver.refreshConnectionLimit(forSource: sourceID).singleAccount
        #endif
    }

    /// Holt die fremde Präsenz jetzt; ohne Sitzung eine leere Rückgabe.
    @discardableResult
    func fetchNow(reason: PresenceFetchReason) async -> PresenceFetchOutcome {
        await center.fetchNow(reason: reason)
    }

    /// Der Stand der Fremdbelegung jetzt (B-860 PR 3a); `nil` ohne Sitzung.
    func currentOccupancy() async -> PresenceOccupancySnapshot? {
        await center.currentOccupancy()
    }

    func occupancyUpdates() async -> AsyncStream<PresenceOccupancySnapshot> {
        await center.occupancyUpdates()
    }

    // MARK: - Push

    /// Eine Fernbenachrichtigung der App-Delegates. **Der Completion-Handler wird auf jedem Pfad genau
    /// einmal gerufen:** fremde Nachrichten sofort mit `.skipped`, eigene nach dem Abruf oder spätestens
    /// nach der Frist. Ein nie gerufener Handler lässt das System die App als unfertig behandeln und
    /// drosselt künftige Hintergrundweckungen.
    func handleRemoteNotification(
        userInfo: [AnyHashable: Any], completion: @escaping @Sendable (PresenceFetchOutcome) -> Void
    ) {
        let once = OnceCompletion(completion)
        guard CloudKitPresenceZoneClient.isDatabaseNotification(userInfo) else {
            once.call(.skipped)
            return
        }
        Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { once.call(await self.center.fetchNow(reason: .push)) }
                group.addTask {
                    try? await Task.sleep(for: Self.pushFetchDeadline)
                    once.call(.failed)
                }
                await group.next()
                group.cancelAll()
            }
        }
    }

    // MARK: - Reset

    /// Der Port für `AppResetEngine` (Schritt `.deletePresenceZone`).
    func zoneCleaner() -> any AppResetPresenceZoneCleaning {
        PresenceZoneCleaner(client: client)
    }
}

/// Ruft den Handler genau einmal, egal welcher von mehreren Pfaden zuerst kommt.
private final class OnceCompletion: Sendable {
    private let state: OSAllocatedUnfairLock<(@Sendable (PresenceFetchOutcome) -> Void)?>

    init(_ completion: @escaping @Sendable (PresenceFetchOutcome) -> Void) {
        state = OSAllocatedUnfairLock(initialState: completion)
    }

    func call(_ outcome: PresenceFetchOutcome) {
        let handler = state.withLock { current -> (@Sendable (PresenceFetchOutcome) -> Void)? in
            defer { current = nil }
            return current
        }
        handler?(outcome)
    }
}
