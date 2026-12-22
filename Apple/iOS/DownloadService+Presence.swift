import Foundation
import IPTVDownloads
import IPTVModels
import IPTVPresence
import IPTVPresenceCloud

/// **Adapter zwischen Download-Koordinator und Geräteabgleich** (B-860, PR 2b). `IPTVDownloads` kennt
/// weder CloudKit noch die Präsenz-Typen; diese Datei übersetzt in beide Richtungen und ist die
/// einzige Stelle, die beide Module zusammenbringt.
///
/// - **Eigener Download → Präsenz:** Der Claim-Strom des Koordinators wird in einem **eigenen** Task
///   gelesen und an `PresenceService.setOwnDownload` gereicht. Der Koordinator wartet nie auf die
///   Cloud. `startedAt` geht unverändert durch, damit beide Seiten den Gleichstand aus denselben Zahlen
///   rechnen.
/// - **Fremdbelegung → Koordinator:** Jede Aufnahme des Präsenzdienstes wird 1:1 in die Port-Typen
///   kopiert (`RemoteOccupancySnapshot`); die Abflachung nach Konto und Art ist schon im Paket erfolgt.
///
/// **Bekannte Grenze (dokumentiert, Nutzerentscheid 3. Nov. 2026):** Ein im Hintergrund laufender
/// Download kann seine Präsenz nicht erneuern und verliert sie nach 5 Minuten; danach kann ein zweites
/// Gerät denselben Konto-Download starten.
extension DownloadService {

    /// Verdrahtet beide Richtungen **einmal je Koordinator**. Aufgerufen, sobald die Pipeline steht.
    func startPresenceAdapter(coordinator: DownloadCoordinator) {
        let shouldStart = state.withLock { state -> Bool in
            guard !state.presenceAdapterStarted else { return false }
            state.presenceAdapterStarted = true
            return true
        }
        guard shouldStart else { return }
        // Unstrukturiert und prozesslang, mit begründetem Lifecycle: Beide Ströme leben so lange wie
        // der Koordinator (ein Pro-Prozess-Singleton) und enden mit ihm.
        Task {
            for await claim in await coordinator.ownTransferClaimUpdates() {
                let presenceClaim = claim.map { PresenceClaim(accounts: [$0.account], startedAt: $0.startedAt) }
                await PresenceService.shared.setOwnDownload(presenceClaim)
            }
        }
        Task {
            for await snapshot in await PresenceService.shared.occupancyUpdates() {
                await coordinator.remoteOccupancyChanged(Self.remoteSnapshot(from: snapshot))
            }
        }
    }

    static func remoteSnapshot(from snapshot: PresenceOccupancySnapshot) -> RemoteOccupancySnapshot {
        RemoteOccupancySnapshot(
            ownDeviceID: snapshot.ownDeviceID,
            occupants: snapshot.occupants.map {
                RemoteAccountOccupant(
                    account: $0.account,
                    kind: $0.kind == .playback ? .playback : .download,
                    deviceID: $0.deviceID,
                    deviceName: $0.deviceName,
                    startedAt: $0.startedAt,
                    expiresAt: $0.expiresAt
                )
            },
            observedAt: snapshot.observedAt,
            revision: snapshot.revision
        )
    }

    /// Vor jedem Einreihen frisch lesen, **ohne zu warten**: Der Koordinator entscheidet mit dem
    /// Stand, der dann gilt. Die Restlücke bis zum nächsten Abruf (höchstens 30 s) bleibt eine
    /// dokumentierte Grenze.
    func refreshPresenceBeforeStart() {
        Task { await PresenceService.shared.fetchNow(reason: .downloadStart) }
    }

    /// B-860 PR 3b: Das Einreihen bei Verbindungsgrenze 1 ist einer der beiden Anlässe, nach dem lokalen Netz zu
    /// fragen (der andere ist der Wiedergabestart). Wartet nie; die Frage erscheint nur beim ersten Mal und nur,
    /// wenn iCloud ein anderes eigenes Gerät kennt.
    func noteDownloadStartForLocalNetwork(sourceID: UUID) {
        Task {
            guard await playbackAccount(forSource: sourceID) != nil else { return }
            await PresenceService.shared.askForLocalNetworkIfNeeded(wait: false, permit: .unconditional)
        }
    }

    /// Ein Download-Weckruf des Systems ist ein Anlass zum Nachlesen — aber nur, wenn eine Sitzung
    /// läuft; nach einem Kaltstart im Hintergrund gibt es keine (dokumentierte Grenze).
    func refreshPresenceAfterBackgroundWake() {
        Task { await PresenceService.shared.fetchNow(reason: .backgroundWake) }
    }
}
