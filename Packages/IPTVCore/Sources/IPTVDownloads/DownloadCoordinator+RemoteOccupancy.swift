import Foundation
import IPTVModels
import IPTVSync

/// **Fremdbelegung durch andere eigene Geräte** (B-860): Spielt oder lädt ein anderes Gerät auf
/// demselben Anbieter-Konto, ist das für den Koordinator eine zweite Sperrquelle neben
/// `playbackHolds` (`+PlaybackHold`). Der Koordinator kennt dafür weder CloudKit noch die
/// Präsenz-Typen; ein Adapter in der App reicht Aufnahmen herein.
///
/// **Drei Zusagen, an denen die Naht hängt:**
/// - Der Verfall wird **am Gebrauch** entschieden (`blockReason` vergleicht mit `now()`). Der Wecker
///   unten ist nur der Anlass, nicht die Wahrheit; ein verspätet feuernder Wecker ist harmlos.
/// - Die Uhren mischen sich nicht: Die Wanduhr des Absenders wird am Eingang **einmal** über
///   `observedAt` in die monotone Koordinator-Uhr umgerechnet.
/// - `remoteOccupancyChanged` schließt Tabelle, Diff und Wecker **vor dem ersten `await`** ab. Eine
///   zweite Aufnahme, die dazwischenkommt, sieht damit eine vollständige Tabelle; nach dem ersten
///   `await` arbeitet die Funktion nur noch mit lokalen Konstanten, und die Pause prüft am
///   Schreiben neu (`suspendForAccountBlock`).
extension DownloadCoordinator {

    /// Eine fremde Belegung in der Zeit des Koordinators.
    struct RemoteOccupant: Equatable {
        let kind: RemoteOccupancyKind
        let deviceID: String
        let deviceName: String
        let startedAt: Date
        let expiresAt: ContinuousClock.Instant
    }

    /// Was eine Belegung zum **Blockierer** macht — Erneuerung (`expiresAt`) gehört nicht dazu.
    private struct BlockKey: Hashable {
        let account: String
        let kind: RemoteOccupancyKind
        let deviceID: String
        let startedAt: Date
    }

    /// Nimmt die jüngste Fremdbelegung entgegen. Die Aufnahme **ersetzt** die vorige vollständig.
    ///
    /// - Returns: `true`, wenn **alle** mit dieser Aufnahme neu angekommenen Konten pausiert werden konnten
    ///   (auch wenn keines ankam oder die Aufnahme veraltet war — dann gab es nichts zu pausieren);
    ///   `false`, wenn mindestens eine Pause fehlschlug. Grundlage der Antwort `granted` auf eine
    ///   `yieldRequest` im lokalen Netz (B-860 PR 3b).
    @discardableResult
    public func remoteOccupancyChanged(_ snapshot: RemoteOccupancySnapshot) async -> Bool {
        // Ab hier bis zum ersten `await` ein ununterbrochener Abschnitt.
        guard snapshot.revision > remoteOccupancyRevision else { return true }
        remoteOccupancyRevision = snapshot.revision
        remoteOwnDeviceID = snapshot.ownDeviceID
        let current = now()
        // **Freigabe gegen die ungefilterte alte Tabelle:** Ein Eintrag, der verfiel, ohne dass der
        // Wecker feuerte, sperrte schon nicht mehr (Wahrheit am Gebrauch) — seine Freigabe ist aber
        // noch nicht verarbeitet und darf beim Ersetzen der Tabelle nicht untergehen.
        let beforeAll = blockKeys(at: nil)
        let before = blockKeys(at: current)
        remoteOccupancy = remoteTable(from: snapshot, at: current)
        let after = blockKeys(at: current)
        rearmRemoteExpiry()
        let released = Set(beforeAll.subtracting(after).map(\.account))
        let arrived = Set(after.subtracting(before).map(\.account))
        let hadOccupancy = !beforeAll.isEmpty
        // Ab hier nur noch lokale Konstanten.

        // Erst anhalten, dann freigeben: Dieselbe gemeinsame Pause wie bei der eigenen Wiedergabe,
        // inklusive des Wartens auf entstehende Aufträge. Ein fremder Download, der unseren
        // laufenden Transfer nicht schlägt, ergibt dort ohne Schreiben `true`.
        var allPaused = true
        for account in arrived.sorted() {
            let paused = await pauseTransfers(of: account)
            if !paused {
                allPaused = false
                downloadDiagnosticsLogger.error(
                    "dl-remoteHoldFailed: Pause nicht ausführbar, Transfer läuft trotz Fremdbelegung"
                )
            }
        }
        if !released.isEmpty { await schedulePass() }
        // Die Anzeige der Liste: Grenzen der Zeilen auffrischen (nur wenn es etwas zu zeigen gab
        // oder gibt), dann melden.
        if hadOccupancy || !arrived.isEmpty { _ = await refreshedSourceIDs() }
        publishRemoteBlocks()
        return allPaused
    }

    // MARK: - Tabelle

    private func remoteTable(
        from snapshot: RemoteOccupancySnapshot, at current: ContinuousClock.Instant
    ) -> [String: [RemoteOccupant]] {
        var table: [String: [RemoteOccupant]] = [:]
        for occupant in snapshot.occupants where occupant.deviceID != snapshot.ownDeviceID {
            // Einmalige Umrechnung: Restlaufzeit in der Uhr des Absenders, aufgesetzt auf unsere.
            let remaining = occupant.expiresAt.timeIntervalSince(snapshot.observedAt)
            guard remaining > 0 else { continue }
            table[occupant.account, default: []].append(RemoteOccupant(
                kind: occupant.kind, deviceID: occupant.deviceID, deviceName: occupant.deviceName,
                startedAt: occupant.startedAt, expiresAt: current + .seconds(remaining)
            ))
        }
        return table
    }

    /// `nil`: alle gespeicherten Einträge, auch verfallene, aber noch nicht verarbeitete.
    private func blockKeys(at current: ContinuousClock.Instant?) -> Set<BlockKey> {
        var keys: Set<BlockKey> = []
        for (account, occupants) in remoteOccupancy {
            for occupant in occupants where current.map({ occupant.expiresAt > $0 }) ?? true {
                keys.insert(BlockKey(
                    account: account, kind: occupant.kind, deviceID: occupant.deviceID,
                    startedAt: occupant.startedAt
                ))
            }
        }
        return keys
    }

    // MARK: - Verfall

    /// **Höchstens ein Wecker**, gestellt auf das früheste Verfallsdatum aller Einträge. Der alte
    /// Griff wird vorher abbestellt; es gibt keinen Stapel.
    private func rearmRemoteExpiry() {
        remoteExpiryHandle?.cancel()
        remoteExpiryHandle = nil
        // Jeder Wecker trägt seine Generation: Ein Rückruf, der schon abgelöst war, als er
        // feuerte (Abbestellen erreicht ihn nicht mehr), darf den aktuellen Griff nicht anrühren.
        remoteExpiryGeneration &+= 1
        let generation = remoteExpiryGeneration
        let earliest = remoteOccupancy.values.lazy.flatMap { $0 }.map(\.expiresAt).min()
        guard let earliest else { return }
        let components = (earliest - now()).components
        let seconds = max(0, Double(components.seconds) + Double(components.attoseconds) / 1e18)
        remoteExpiryHandle = deadlines.schedule(after: seconds) { [weak self] in
            await self?.remoteExpiryFired(generation: generation)
        }
    }

    /// Der Wecker ist abgelaufen: Griff loslassen, Verfallenes entfernen. **Nur wenn dabei ein
    /// Eintrag wegfiel**, bekommt der Scheduler einen Anlass (der Rest ändert nichts am Claim).
    func remoteExpiryFired(generation: UInt64) async {
        guard generation == remoteExpiryGeneration else { return }
        remoteExpiryHandle = nil
        let current = now()
        var dropped = false
        var kept: [String: [RemoteOccupant]] = [:]
        for (account, occupants) in remoteOccupancy {
            let alive = occupants.filter { $0.expiresAt > current }
            if alive.count != occupants.count { dropped = true }
            if !alive.isEmpty { kept[account] = alive }
        }
        remoteOccupancy = kept
        rearmRemoteExpiry()
        publishRemoteBlocks()
        if dropped { await schedulePass() }
    }

    // MARK: - Anzeige: Wer blockiert die Quelle?

    /// Quelle → Name des Geräts, das ihr Konto gerade belegt. Nur Quellen mit bekannter Grenze 1.
    /// **Der Name wird nie gespeichert** — er ist eine flüchtige Behauptung der Gegenseite.
    private func currentRemoteBlocks() -> [UUID: String] {
        guard !remoteOccupancy.isEmpty else { return [:] }
        let current = now()
        var blocks: [UUID: String] = [:]
        for (sourceID, limit) in limitBySource {
            guard let account = limit.singleAccount,
                  let name = remoteBlockerName(account: account, at: current) else { continue }
            blocks[sourceID] = name
        }
        return blocks
    }

    /// Eine Wiedergabe vor einem Download, sonst der früheste Download — stabil über Aufnahmen.
    private func remoteBlockerName(account: String, at current: ContinuousClock.Instant) -> String? {
        let valid = (remoteOccupancy[account] ?? []).filter { $0.expiresAt > current }
        let ordered = valid.sorted { lhs, rhs in
            if lhs.kind != rhs.kind { return lhs.kind == .playback }
            if lhs.startedAt != rhs.startedAt { return lhs.startedAt < rhs.startedAt }
            return lhs.deviceID < rhs.deviceID
        }
        return ordered.first?.deviceName
    }

    /// Meldet den Beobachtern, welche Quellen gerade von einem anderen Gerät belegt sind. Nur bei
    /// Änderung — der Abruf alle 30 Sekunden erzeugt keine Oberflächen-Updates.
    func publishRemoteBlocks() {
        let blocks = currentRemoteBlocks()
        guard blocks != lastPublishedRemoteBlocks else { return }
        lastPublishedRemoteBlocks = blocks
        for observer in remoteBlockObservers.values { observer.yield(blocks) }
    }

    /// **Beobachterstrom für die Downloads-Liste** (B-860, Entwurf Punkt 6.3 b): Quelle → Gerätename
    /// für wartende (`queued`) und zurückgestellte (`remoteDevice`) Zeilen. Der aktuelle Stand
    /// kommt zuerst; der Actor besitzt die Continuations, also gibt es keine Lücke zwischen
    /// Registrierung und erstem Wert.
    public func remoteBlockUpdates() -> AsyncStream<[UUID: String]> {
        let observerID = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: [UUID: String].self, bufferingPolicy: .bufferingNewest(1)
        )
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeRemoteBlockObserver(observerID) }
        }
        remoteBlockObservers[observerID] = continuation
        continuation.yield(currentRemoteBlocks())
        return stream
    }

    private func removeRemoteBlockObserver(_ id: UUID) {
        remoteBlockObservers.removeValue(forKey: id)
    }

    // MARK: - Eigene Meldung nach außen

    /// Leitet die Meldung „ich lade Konto X seit T" aus dem aktiven Versuch ab. **Abgeleitet, nicht
    /// ereignisbasiert:** Sie wird nach jeder Zuweisung von `activeAttempt` und im Trichter
    /// `clearActiveAttempt` gerufen und kennt weder Reihenfolge noch Zählung. Derselbe Versuch
    /// behält seine Startzeit; ein neuer Versuch (auch die Fortsetzung) bekommt eine neue.
    func publishOwnTransferClaim() {
        let claim: DownloadOwnTransferClaim?
        if let active = activeAttempt, let sourceID = attemptSources[active.id],
           let account = limitBySource[sourceID]?.singleAccount {
            let started = ownTransferClaim?.attemptID == active.id
                ? ownTransferClaim?.startedAt ?? wallClock() : wallClock()
            claim = DownloadOwnTransferClaim(account: account, attemptID: active.id, startedAt: started)
        } else {
            claim = nil
        }
        guard claim != ownTransferClaim else { return }
        ownTransferClaim = claim
        for observer in ownTransferClaimObservers.values { observer.yield(claim) }
    }

    /// Der eigene Transfer für den Publisher der App; der aktuelle Wert zuerst, `nil` heißt „lädt
    /// nicht". Der Publisher blockiert den Koordinator nie: Er liest den Strom in einem eigenen Task.
    public func ownTransferClaimUpdates() -> AsyncStream<DownloadOwnTransferClaim?> {
        let observerID = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: DownloadOwnTransferClaim?.self, bufferingPolicy: .bufferingNewest(1)
        )
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeOwnTransferClaimObserver(observerID) }
        }
        ownTransferClaimObservers[observerID] = continuation
        continuation.yield(ownTransferClaim)
        return stream
    }

    private func removeOwnTransferClaimObserver(_ id: UUID) {
        ownTransferClaimObservers.removeValue(forKey: id)
    }
}
