import Foundation
import IPTVModels
import IPTVPlayerSession
import IPTVPresence
import IPTVPresenceCloud

extension PlaybackPresencePublisher {
    /// Alles, was der Publisher von außen braucht — austauschbar für Tests.
    struct Ports: Sendable {
        /// Konto einer Quelle bei Grenze 1, sonst `nil`.
        let account: @Sendable (UUID) async -> String?
        /// B-907 PR 3b: Meldet den Stand unter der Startfreigabe des Beginns. `false`: abgelehnt, nichts wurde
        /// übernommen — dann nimmt der Publisher den Beginn zurück.
        let setOwnPlayback: @Sendable (PresenceClaim?, PlaybackStartPermit) async -> Bool
        /// Frischer Abruf beim Start, damit eine laufende fremde Wiedergabe schnell sichtbar wird.
        let fetchAtPlaybackStart: @Sendable () async -> Void
        let occupancyUpdates: @Sendable () async -> AsyncStream<PresenceOccupancySnapshot>
        let clock: @Sendable () -> Date
        /// B-860 PR 3a: Abruf, auf den der Hinweis vor dem Start (begrenzt) wartet.
        let fetchForStartHint: @Sendable () async -> Void
        /// B-860 PR 3a: Der Stand nach dem Abruf; `nil` ohne Sitzung.
        let currentOccupancy: @Sendable () async -> PresenceOccupancySnapshot?
        /// B-860 PR 3a: Wie lange der Hinweis höchstens auf den Abruf wartet.
        let startFetchDeadline: Duration
        /// B-860 PR 3b: Trägt eine `yieldRequest` des Geräts als provisorische Fremdwiedergabe ein (60 s).
        /// `false`: Gerät unbekannt oder abgelaufen.
        let awaitLocalNetworkIntro: @Sendable (PlaybackStartPermit) async -> Void
        let ingestProvisional: @Sendable (PresenceDeviceID, String, Date) async -> Bool
        /// B-860 PR 3b: Läuft auf diesem Gerät ein eigener Download auf dem Konto (laut Präsenzmeldung)?
        let ownDownloadActive: @Sendable (String) async -> Bool
        /// B-860 PR 3b: Bittet ein anderes Gerät im lokalen Netz um Vorfahrt (der Link begrenzt auf 3 s).
        let requestYieldFromDevice: @Sendable (PresenceDeviceID, String, PlaybackStartPermit) async -> PlaybackYieldOutcome
        let sleep: @Sendable (Duration) async throws -> Void
        /// B-860 PR 3b: Wie lange A nach einer `yieldRequest` auf das Ende der eigenen Aktivität wartet.
        let yieldWaitDeadline: Duration
        let yieldPollInterval: Duration

        init(
            account: @escaping @Sendable (UUID) async -> String?,
            setOwnPlayback: @escaping @Sendable (PresenceClaim?, PlaybackStartPermit) async -> Bool,
            fetchAtPlaybackStart: @escaping @Sendable () async -> Void,
            occupancyUpdates: @escaping @Sendable () async -> AsyncStream<PresenceOccupancySnapshot>,
            clock: @escaping @Sendable () -> Date,
            fetchForStartHint: @escaping @Sendable () async -> Void = {},
            currentOccupancy: @escaping @Sendable () async -> PresenceOccupancySnapshot? = { nil },
            startFetchDeadline: Duration = .seconds(2),
            awaitLocalNetworkIntro: @escaping @Sendable (PlaybackStartPermit) async -> Void = { _ in },
            ingestProvisional: @escaping @Sendable (PresenceDeviceID, String, Date) async -> Bool = { _, _, _ in false },
            ownDownloadActive: @escaping @Sendable (String) async -> Bool = { _ in false },
            requestYieldFromDevice: @escaping @Sendable (PresenceDeviceID, String, PlaybackStartPermit)
                async -> PlaybackYieldOutcome = { _, _, _ in .unreachable },
            sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
            yieldWaitDeadline: Duration = .milliseconds(2_500),
            yieldPollInterval: Duration = .milliseconds(50)
        ) {
            self.account = account
            self.setOwnPlayback = setOwnPlayback
            self.fetchAtPlaybackStart = fetchAtPlaybackStart
            self.occupancyUpdates = occupancyUpdates
            self.clock = clock
            self.fetchForStartHint = fetchForStartHint
            self.currentOccupancy = currentOccupancy
            self.startFetchDeadline = startFetchDeadline
            self.awaitLocalNetworkIntro = awaitLocalNetworkIntro
            self.ingestProvisional = ingestProvisional
            self.ownDownloadActive = ownDownloadActive
            self.requestYieldFromDevice = requestYieldFromDevice
            self.sleep = sleep
            self.yieldWaitDeadline = yieldWaitDeadline
            self.yieldPollInterval = yieldPollInterval
        }
    }
}
