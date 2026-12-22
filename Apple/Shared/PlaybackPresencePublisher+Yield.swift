import Foundation
import IPTVDownloads
import IPTVModels
import IPTVPlayerSession
import IPTVPresence
import IPTVPresenceCloud
import IPTVSync

extension PlaybackPresencePublisher {
    /// **Die Auskunft ohne Download-Koordinator** (Apple TV): Konto aus dem Resolver des Dienstes,
    /// eigene Sperren aus dem Buch (nur gebuchte), Fremder aus iCloud. Plattformneutral herausgezogen, damit der
    /// tvOS-Zweig sie nur noch aufruft und das iOS-Testbündel sie prüfen kann.
    func assessmentWithoutCoordinator(
        forSource sourceID: UUID, permit: PlaybackStartPermit
    ) async -> PlaybackStartAssessment {
        let lookup = await startLookup(forSource: sourceID, permit: permit)
        guard let account = lookup.account else { return .unrestricted }
        return PlaybackStartAssessment(
            limit: .single(account: account), ownHoldCount: lookup.ownHoldCount,
            transfer: nil, foreign: lookup.foreign
        )
    }

    /// **Sender:** Bittet das Gerät, das der Hinweis als Belegenden gefunden hat, um Vorfahrt. Ohne gemerkten
    /// Belegenden (oder bei unerreichbarem Gerät) `unreachable` — dann bleibt der iCloud-Weg.
    func requestYield(forSource sourceID: UUID, permit: PlaybackStartPermit) async -> PlaybackYieldOutcome {
        // Nur das Ziel der eigenen Auskunft: Der Eintrag eines anderen Starts zählt nicht.
        guard let target = conflicts[sourceID], target.permit.isSameStart(as: permit) else { return .unreachable }
        return await ports.requestYieldFromDevice(target.device, target.account, permit)
    }

    /// **Empfänger:** Ein anderes Gerät bittet um Vorfahrt auf `account`.
    ///
    /// - Ohne eigene Wiedergabe und ohne eigenen Download auf dem Konto: `notApplicable`.
    /// - Sonst wird die Bitte als **provisorische Fremdwiedergabe** (60 s) in die Tabelle eingetragen; die
    ///   bestehenden Wege (Koordinator pausiert, Player weicht über 2c) laufen unverändert. Lässt sie sich
    ///   nicht eintragen (Gerät unbekannt oder abgelaufen): `refused`.
    /// - Danach wartet der Aufruf bis `yieldWaitDeadline` darauf, dass die eigene Aktivität auf dem Konto weg
    ///   ist: `granted`. Läuft die Frist ab (etwa weil ein Bild-in-Bild-Fenster die Engine hält oder die Pause
    ///   scheiterte): `refused`.
    func handleYieldRequest(account: String, from device: PresenceDeviceID) async -> PresenceYieldResult {
        guard await hasOwnActivity(on: account) else { return .notApplicable }
        guard await ports.ingestProvisional(device, account, ports.clock()) else { return .refused }
        var waited: Duration = .zero
        while waited < ports.yieldWaitDeadline {
            if !(await hasOwnActivity(on: account)) { return .granted }
            do { try await ports.sleep(ports.yieldPollInterval) } catch { return .refused }
            waited += ports.yieldPollInterval
        }
        return await hasOwnActivity(on: account) ? .refused : .granted
    }

    private func hasOwnActivity(on account: String) async -> Bool {
        if ledger.ownHoldCount(account: account) > 0 { return true }
        return await ports.ownDownloadActive(account)
    }

}
