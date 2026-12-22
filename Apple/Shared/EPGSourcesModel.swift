import SwiftUI
import SwiftData
import IPTVSync

/// **Das Lesemodell der Seite „TV-Programm“** (B-905 PR 6a, Plan §24.2 U2/U3): hält nur das, was nicht aus `@Query`
/// kommt — den zuletzt gelesenen Laufstatus und den zuletzt angenommenen Adress-Schnappschuss. Es schreibt nichts.
///
/// **Status = Signal plus Nachlesen (U3).** Ein Element des Statusstroms ist nur ein Signal; zugewiesen wird, was
/// `status()` danach liefert, in einer **seriellen** Schleife. Der Verteiler liefert seinen Erstwert außerhalb der
/// Sperre, ein gleichzeitiges `publish` kann ihm zuvorkommen (§24.0 B-2); das Nachlesen macht die Reihenfolge der
/// Elemente bedeutungslos. Nach einem Abbruch (Seite verschwindet) wird nichts mehr zugewiesen.
///
/// **Adress-Lesung (U2).** Höchstens eine Lesung zur Zeit; eine Anforderung während einer Lesung führt zu genau einer
/// weiteren, nie zu einer überlappenden — auch nicht nach `stop()` (der Platz wird erst bei der Rückkehr frei).
/// Eine gescheiterte Lesung heißt für jede Quelle „unbekannt“ — nie „fehlt“.
/// Der Schnappschuss enthält nur Rohfakten; das Urteil fällt in `EPGSourceListState.build` mit der aktuellen Zeile.
@MainActor @Observable
final class EPGSourcesModel {
    /// Alles, was das Modell von außen braucht — austauschbar für Tests.
    struct Ports: Sendable {
        /// Der Statusstrom des Koordinators; sein Element zählt nur als Signal.
        var statusSignals: @Sendable () -> AsyncStream<[EPGRefreshTarget: EPGRunStatus]>
        /// Der aktuelle Stand des Statusbretts (`status()`).
        var readStatus: @Sendable () async -> [EPGRefreshTarget: EPGRunStatus]
        var readAddresses: @Sendable () async throws -> EPGSourceAddressSnapshot
        /// Signal nach erfolgreichem lokalem Adressschreiben (Handeingabe oder Nachzug, AT-4).
        var addressSignals: @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } }

        /// Der Produktionsweg. Das Modell greift erst darauf zu, wenn die Seite offen ist; geschlossen wird es nie gebaut.
        static func live(container: ModelContainer) -> Ports {
            let coordinator = EPGCoordinatorEntry.coordinator(container: container)
            return Ports(
                statusSignals: { coordinator.statusUpdates },
                readStatus: { await coordinator.status() },
                // Über dieselbe Fassade wie jede Handlung (eine Schreibstelle je Container, A-4); gelesen wird nur.
                readAddresses: { try await EPGSourceActions.forApp(container: container).addressSnapshot() },
                addressSignals: {
                    AsyncStream { continuation in
                        let task = Task {
                            for await _ in NotificationCenter.default.notifications(named: .epgLocalAddressDidStore) {
                                continuation.yield(())
                            }
                            continuation.finish()
                        }
                        continuation.onTermination = { _ in task.cancel() }
                    }
                }
            )
        }

        /// Vor dem Anschluss: kein Strom, kein Stand, keine Adressen.
        static let inert = Ports(
            statusSignals: { AsyncStream { $0.finish() } },
            readStatus: { [:] },
            readAddresses: { throw CancellationError() }
        )
    }

    /// Der zuletzt gelesene Stand des Statusbretts.
    private(set) var statuses: [EPGRefreshTarget: EPGRunStatus] = [:]
    /// Der zuletzt angenommene Schnappschuss; `nil`, solange keiner gelesen wurde oder die Lesung scheiterte.
    private(set) var addresses: EPGSourceAddressSnapshot?

    private var ports: Ports
    private var isAttached: Bool
    /// Belegt, solange eine Lesung **tatsächlich** läuft — auch nach `stop()`, bis sie zurückkehrt.
    /// Der Repository-Aufruf prüft keinen Abbruch; ein früheres Freigeben ließe zwei Lesungen zugleich laufen.
    private var isReading = false
    private var rereadRequested = false
    private var readTask: Task<Void, Never>?
    /// Wird bei jedem `stop()` erhöht: Eine Lesung einer früheren Generation weist nichts mehr zu.
    private var generation = 0
    /// Laufende Nummer der gestarteten bzw. zuletzt zurückgekehrten Lesung.
    private var startedReads = 0
    private var returnedReads = 0
    /// Wartende „Ziehen zum Aktualisieren“-Aufrufe mit der Nummer der Lesung, die ihre Anforderung erfüllt.
    private var refreshWaiters: [(read: Int, continuation: CheckedContinuation<Void, Never>)] = []

    init(ports: Ports? = nil) {
        self.ports = ports ?? .inert
        isAttached = ports != nil
    }

    /// Schließt das Modell an den Container an (einmal, beim Erscheinen der Seite).
    func attach(container: ModelContainer) {
        guard !isAttached else { return }
        isAttached = true
        ports = .live(container: container)
    }

    // MARK: - Status

    /// Die serielle Schleife der Seite (`.task`). Endet mit der Aufgabe; danach wird nichts mehr zugewiesen.
    func observeStatus() async {
        for await _ in ports.statusSignals() {
            let read = await ports.readStatus()
            guard !Task.isCancelled else { return }
            statuses = read
        }
    }

    /// Beobachtet lokale Adress-Signale (Nachzug und Handeingabe, AT-4) und stößt eine Bestandslesung an.
    func observeAddressSignals() async {
        for await _ in ports.addressSignals() {
            guard !Task.isCancelled else { return }
            requestAddressRead()
        }
    }

    /// Gemeinsame Beobachtung von Statusstrom und lokalen Adress-Signalen über die Lebensdauer eines
    /// freigegebenen Bereichs (z. B. Apple-TV-Shell über Pane und Detail hinweg).
    func observeLiveStreams() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.observeStatus() }
            group.addTask { await self.observeAddressSignals() }
        }
    }

    // MARK: - Adressen

    /// Fordert eine Lesung an: sofort, wenn keine läuft, sonst genau eine weitere nach der laufenden.
    func requestAddressRead() {
        if isReading {
            rereadRequested = true
            return
        }
        startRead()
    }

    /// „Ziehen zum Aktualisieren“: fordert eine Lesung an und wartet, bis **die Lesung, die diese Anforderung
    /// erfüllt**, zurückgekehrt ist — bei laufender Lesung also die vorgemerkte nächste, nicht die laufende.
    /// Endet auch, wenn die Seite vorher verschwindet.
    func refreshAddresses() async {
        // Läuft eine Lesung, erfüllt die vorgemerkte nächste die Anforderung; sonst die jetzt startende.
        let needed = startedReads + 1
        requestAddressRead()
        guard returnedReads < needed else { return }
        await withCheckedContinuation { refreshWaiters.append((needed, $0)) }
    }

    /// Die Seite verschwindet: Eine laufende Lesung weist nichts mehr zu, eine vorgemerkte entfällt. Die laufende
    /// Lesung bleibt belegt, bis sie zurückkehrt; eine neue Anforderung startet erst danach.
    func stop() {
        generation += 1
        readTask?.cancel()
        rereadRequested = false
        resumeRefreshWaiters(upTo: .max)
    }

    private func startRead() {
        isReading = true
        startedReads += 1
        let number = startedReads
        let mine = generation
        let read = ports.readAddresses
        readTask = Task { [weak self] in
            let snapshot = try? await read()
            let cancelled = Task.isCancelled
            self?.readReturned(snapshot, number: number, generation: mine, cancelled: cancelled)
        }
    }

    /// Jede Lesung kehrt hierher zurück — erfolgreich, gescheitert oder abgebrochen. Nur hier wird der Platz frei.
    private func readReturned(_ snapshot: EPGSourceAddressSnapshot?, number: Int, generation mine: Int, cancelled: Bool) {
        isReading = false
        returnedReads = number
        if !cancelled, mine == generation {
            addresses = snapshot
        }
        if rereadRequested {
            rereadRequested = false
            startRead()
        }
        resumeRefreshWaiters(upTo: number)
    }

    private func resumeRefreshWaiters(upTo number: Int) {
        let due = refreshWaiters.filter { $0.read <= number }
        refreshWaiters.removeAll { $0.read <= number }
        for waiter in due { waiter.continuation.resume() }
    }
}
