import Foundation
import IPTVDownloads
import IPTVModels
import IPTVPlayerSession
import IPTVPresence
import IPTVPresenceCloud
import IPTVSync

/// Meldet die **eigene Wiedergabe** an den Geräteabgleich und liefert dem Player die Verdrängung durch
/// ein anderes Gerät (B-860, PR 2c). Der Player kennt weder die Präsenz noch CloudKit; diese Datei
/// ist die einzige Stelle, die beides verbindet (`IPTVPlayerSession` importiert keines der beiden Module).
///
/// **Der Lebenszyklus der Wiedergabe-Sperre ist die Lebensdauer der Präsenz:** `beginHold` meldet nach
/// Erfolg, `endHold` meldet ab. Zappen, nächste Folge und Bild-in-Bild-Rückkehr übernehmen die Sperre
/// (kein neuer `beginHold`), die Selbstheilung des Stalls läuft innerhalb der Engine — alles das ist
/// damit eine einzige, ununterbrochene Präsenz, ohne dass der Player etwas melden müsste.
///
/// **Der Wiedergabestart wartet nie auf die Präsenz.** Die zwei Eingänge `holdDidBegin`/`holdDidEnd`
/// sind synchron und reihen nur ein Ereignis ein; ein einziger Schleifen-Task arbeitet sie in
/// Reihenfolge ab (Kontoauskunft, Buchführung, Schreiben, Abruf). Die Reihenfolge bleibt so auch dann
/// erhalten, wenn die Kontoauskunft (Apple TV: eine budgetierte Anbieter-Abfrage) etwas dauert.
///
/// **Gemeldet wird nur bei Verbindungsgrenze 1** (`account != nil`); sonst gibt es keinen Konflikt.
/// Die Verdrängung wird nur beobachtet, solange wir selbst etwas melden — auf Apple TV läuft ohne
/// Wiedergabe also weiterhin keine Abruf-Schleife.
///
/// **Eine Ausnahme von „wartet nie“, nur für die Leseseite (B-860 PR 3a):** Der Hinweis vor dem Start
/// (`startLookup`) wartet **bei Grenze 1** höchstens `startFetchDeadline` (2 s) auf einen frischen
/// iCloud-Stand, bevor der Player fragt. Ohne Grenze 1, bei eigener Sperre oder eigenem Download gibt es
/// weder Abruf noch Wartezeit. Schreiben und Melden bleiben vom Start entkoppelt.
///
/// **Keine Protokolle:** Gerätenamen und Konten bleiben aus jedem Log (ADR 0002).
actor PlaybackPresencePublisher {
    /// Was der Hinweis vor dem Start über Konto und fremde Belegung weiß.
    struct StartLookup: Sendable, Equatable {
        /// Konto bei Grenze 1, sonst `nil`.
        let account: String?
        /// Eigene Sperren auf dem Konto laut Buch (Apple TV: Grundlage der Assessment).
        let ownHoldCount: Int
        let foreign: PlaybackStartAssessment.ForeignOccupant?
    }

    static let shared = PlaybackPresencePublisher(ports: Ports(
        account: { await PresenceService.shared.playbackAccount(forSource: $0) },
        setOwnPlayback: { await PresenceService.shared.setOwnPlayback($0, permit: $1) },
        fetchAtPlaybackStart: { await PresenceService.shared.fetchNow(reason: .playbackStart) },
        occupancyUpdates: { await PresenceService.shared.occupancyUpdates() },
        clock: { Date() },
        fetchForStartHint: { await PresenceService.shared.fetchNow(reason: .playbackStart) },
        currentOccupancy: { await PresenceService.shared.currentOccupancy() },
        awaitLocalNetworkIntro: { await PresenceService.shared.askForLocalNetworkIfNeeded(wait: true, permit: $0) },
        ingestProvisional: { await PresenceService.shared.ingestProvisionalPlayback(from: $0, account: $1, receivedAt: $2) },
        ownDownloadActive: { await PresenceService.shared.isOwnDownloading(account: $0) },
        requestYieldFromDevice: { await PresenceService.shared.requestYield(from: $0, account: $1, permit: $2) }
    ))

    private enum Event: Sendable {
        case begin(UUID, at: Date, permit: PlaybackStartPermit)
        case end(UUID)
    }

    private struct Subscriber {
        let sourceID: UUID
        let continuation: AsyncStream<PlaybackDisplacement?>.Continuation
        var last: PlaybackDisplacement?
    }

    /// Wie lange ein beim Hinweis gelesenes Konto für den folgenden `begin` taugt.
    private static let assessedAccountLifetime: TimeInterval = 300

    private struct AssessedAccount {
        let account: String?
        let at: Date
        /// Der Start, dessen Auskunft das Konto las; nur sein `begin` verbraucht es.
        let permit: PlaybackStartPermit
    }

    let ports: Ports
    private let events: AsyncStream<Event>.Continuation
    var ledger = PlaybackPresenceLedger()
    /// **Der Paarungsstapel** je Quelle: Jeder Beginn hinterlässt genau einen Eintrag, jedes Ende nimmt genau
    /// einen ab (B-907 PR 3b). Für alle Leser zählen nur gebuchte Einträge.
    private var accountsBySource: [UUID: [Booking]] = [:]

    private enum Booking: Equatable {
        /// Gebucht auf diesem Konto (Buch und Meldung).
        case account(String)
        /// Ohne Grenze 1: nichts gebucht, wie in der Basis (ein solcher Eintrag verdeckt darunter liegende).
        case none
        /// Ein gebundener Beginn, den die Freigabe oder das Center abgelehnt hat: nichts gebucht, **für Leser
        /// unsichtbar** (sie überspringen ihn), bleibt aber für die Paarung erhalten.
        case rejected
    }
    private var displacementsByAccount: [String: PresenceOccupant] = [:]
    private var lastSnapshot: PresenceOccupancySnapshot?
    /// Je Quelle das Konto, das der Hinweis vor dem Start eben gelesen hat; `begin` verbraucht es, statt
    /// den Anbieter ein zweites Mal zu fragen (Apple TV: `refreshConnectionLimit` je Aufruf).
    private var assessedAccounts: [UUID: AssessedAccount] = [:]
    /// Je Quelle der Belegende, den der Hinweis vor dem Start gefunden hat: Ziel der Bitte um Vorfahrt.
    /// **Gehört dem Start, dessen Auskunft ihn fand** (`permit`): Nur dieser Start liest, schreibt
    /// und löscht ihn; ein verworfener Start berührt das Ziel eines neueren nie.
    var conflicts: [UUID: Conflict] = [:]

    struct Conflict {
        let device: PresenceDeviceID
        let account: String
        let permit: PlaybackStartPermit
    }

    private var observation: Task<Void, Never>?
    private var subscribers: [UUID: Subscriber] = [:]

    init(ports: Ports) {
        self.ports = ports
        let (stream, continuation) = AsyncStream.makeStream(of: Event.self)
        events = continuation
        // Prozesslang wie der Publisher selbst (Singleton); endet, sobald der Publisher freigegeben wird.
        Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                await self.handle(event)
            }
        }
    }

    // MARK: - Eingänge (synchron, ohne Warten)

    /// Der Player hat die Sperre der Quelle erhalten. Die Startzeit ist **jetzt**, nicht der Zeitpunkt,
    /// an dem die Kontoauskunft fertig wird. Reiht **immer** ein — auch bei bereits widerrufener Freigabe, denn
    /// jeder Beginn braucht genau einen Stapel-Eintrag, den das spätere Ende wieder abnimmt (B-907 PR 3b).
    nonisolated func holdDidBegin(sourceID: UUID, permit: PlaybackStartPermit) {
        events.yield(.begin(sourceID, at: ports.clock(), permit: permit))
    }

    /// Die Sperre der Quelle ist freigegeben.
    nonisolated func holdDidEnd(sourceID: UUID) {
        events.yield(.end(sourceID))
    }

    /// Der Strom der Verdrängung für den Player dieser Quelle: der aktuelle Stand zuerst, danach jede
    /// Änderung (`nil` = keine Verdrängung).
    func displacementUpdates(sourceID: UUID) -> AsyncStream<PlaybackDisplacement?> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: PlaybackDisplacement?.self, bufferingPolicy: .bufferingNewest(1)
        )
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        let current = displacement(forSource: sourceID)
        continuation.yield(current)
        subscribers[id] = Subscriber(sourceID: sourceID, continuation: continuation, last: current)
        return stream
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    // MARK: - Hinweis vor dem Start (B-860 PR 3a)

    /// Liest, was der Start auf dieser Quelle stören würde: Konto bei Grenze 1 und, falls ein anderes
    /// eigenes Gerät es belegt, wer. **Bei Grenze 1** wartet der Aufruf höchstens `startFetchDeadline`
    /// auf einen frischen iCloud-Stand; sonst gibt es weder Abruf noch Wartezeit.
    ///
    /// - Parameters:
    ///   - knownAccount: Das Konto, falls der Aufrufer es schon hat (iOS: aus der Assessment des
    ///     Koordinators). Ohne Angabe fragt der Publisher seinen Port (Apple TV: budgetierte Anbieter-
    ///     Abfrage) und **merkt** das Ergebnis für den folgenden `begin`.
    ///   - skipForeign: Der Aufrufer weiß schon, dass kein Hinweis folgen kann (eigener Download hat
    ///     Vorrang, eigene Sperre übernommen) — dann kein Abruf und keine Wartezeit.
    func startLookup(
        forSource sourceID: UUID, knownAccount: String? = nil, skipForeign: Bool = false,
        permit: PlaybackStartPermit
    ) async -> StartLookup {
        let account: String?
        if let knownAccount {
            account = knownAccount
        } else {
            account = await ports.account(sourceID)
            // Nach dem Wartepunkt und nur unter gültiger Freigabe: Ein verworfener Start legt nichts mehr ab.
            let assessed = AssessedAccount(account: account, at: ports.clock(), permit: permit)
            permit.performIfValid { assessedAccounts[sourceID] = assessed }
        }
        let held = account.map { ledger.ownHoldCount(account: $0) } ?? 0
        writeConflict(nil, forSource: sourceID, permit: permit)
        guard let account, !skipForeign, held == 0 else {
            return StartLookup(account: account, ownHoldCount: held, foreign: nil)
        }
        // Der Abruf läuft eigenständig weiter, wenn die Frist ablief: Er ist der gemeinsame Abruf des
        // Präsenzdienstes (ein später Abschluss aktualisiert nur dessen eigenen Stand), kein Besitz dieses Aufrufs.
        let fetch = ports.fetchForStartHint
        _ = await DeadlineRace.start({ await fetch() }, waitingAtMost: ports.startFetchDeadline)
        // B-860 PR 3b: Der erste Start mit Grenze 1 fragt (bei einem bekannten Zweitgerät) vorab nach dem lokalen
        // Netz und wartet auf „Weiter“ — danach erst der Hinweis, damit sich beide Rückfragen nicht überlagern.
        await ports.awaitLocalNetworkIntro(permit)
        guard let snapshot = await ports.currentOccupancy(),
              let ownID = UUID(uuidString: snapshot.ownDeviceID).map({ PresenceDeviceID($0) }),
              let occupant = snapshot.startConflict(account: account, ownDeviceID: ownID, now: ports.clock())
        else { return StartLookup(account: account, ownHoldCount: held, foreign: nil) }
        if let target = UUID(uuidString: occupant.deviceID) {
            writeConflict(
                Conflict(device: PresenceDeviceID(target), account: account, permit: permit),
                forSource: sourceID, permit: permit
            )
        }
        return StartLookup(
            account: account, ownHoldCount: held,
            foreign: .init(
                kind: occupant.kind == .playback ? .playback : .download, deviceName: occupant.deviceName
            )
        )
    }

    /// Schreibt oder löscht das Ziel der Vorfahrtbitte **atomar unter der Freigabe des Starts**.
    /// Ein Löschen trifft nur den eigenen Eintrag (ungebunden wie zuvor jeden). Gilt die Freigabe nicht mehr,
    /// bleibt das Ziel eines neueren Starts unberührt.
    private func writeConflict(_ conflict: Conflict?, forSource sourceID: UUID, permit: PlaybackStartPermit) {
        permit.performIfValid {
            if let conflict {
                conflicts[sourceID] = conflict
            } else if permit.isUnconditional || conflicts[sourceID]?.permit.isSameStart(as: permit) ?? true {
                conflicts[sourceID] = nil
            }
        }
    }

    /// Das beim Hinweis gelesene Konto — genau einmal, nur frisch und nur für den Start, dessen Auskunft es
    /// gelesen hat; sonst `nil` (dann fragt `begin` neu). **Erst das Eigentum prüfen, dann entnehmen**:
    /// Der Eintrag eines anderen Starts bleibt stehen, und die Entnahme geschieht unter der Freigabe.
    private func takeAssessedAccount(forSource sourceID: UUID, permit: PlaybackStartPermit) -> AssessedAccount? {
        var taken: AssessedAccount?
        permit.performIfValid {
            guard let assessed = assessedAccounts[sourceID], assessed.permit.isSameStart(as: permit) else { return }
            assessedAccounts[sourceID] = nil
            taken = assessed
        }
        guard let taken, ports.clock().timeIntervalSince(taken.at) < Self.assessedAccountLifetime else { return nil }
        return taken
    }

    // MARK: - Ereignisse

    private func handle(_ event: Event) async {
        switch event {
        case let .begin(sourceID, at, permit):
            await begin(sourceID: sourceID, at: at, permit: permit)
        case let .end(sourceID):
            await end(sourceID: sourceID)
        }
    }

    /// **Ein Beginn, zwei Buchungswege** (B-907 PR 3b): Kontoauflösung und Abschluss sind
    /// gemeinsam, nur das Buchen unterscheidet sich. Ungebunden bucht vor dem Center wie in der Basis; gebunden
    /// bucht erst, nachdem das Center unter der Freigabe angenommen hat — ein abgelehnter oder verworfener
    /// Beginn berührt weder Buch noch Stapel-Sicht noch Untergrenze. Ungültig oder abgelehnt heißt: Eintrag
    /// `rejected`, damit das Ende paart.
    private func begin(sourceID: UUID, at start: Date, permit: PlaybackStartPermit) async {
        guard permit.isValid else { return push(.rejected, forSource: sourceID) }
        let account: String?
        if let assessed = takeAssessedAccount(forSource: sourceID, permit: permit) {
            account = assessed.account
        } else {
            account = await ports.account(sourceID)
        }
        guard permit.isValid else { return push(.rejected, forSource: sourceID) }
        guard let account else { return push(.none, forSource: sourceID) }
        let booked = permit.isUnconditional
            ? await bookBeforeCenter(account, sourceID: sourceID, at: start, permit: permit)
            : await bookAfterAcceptance(account, sourceID: sourceID, at: start, permit: permit)
        guard booked else { return }
        // Fire-and-forget: Der Abruf darf weder die Schleife noch gar den Start aufhalten.
        let fetch = ports.fetchAtPlaybackStart
        Task { await fetch() }
        startObservingIfNeeded()
        recompute()
    }

    private func push(_ booking: Booking, forSource sourceID: UUID) {
        accountsBySource[sourceID, default: []].append(booking)
    }

    /// Ungebundener Weg: genau die Reihenfolge der Basis — buchen, dann dem Center melden.
    private func bookBeforeCenter(
        _ account: String, sourceID: UUID, at start: Date, permit: PlaybackStartPermit
    ) async -> Bool {
        push(.account(account), forSource: sourceID)
        ledger.begin(account: account, now: start)
        _ = await ports.setOwnPlayback(ledger.claim, permit)
        return true
    }

    /// Gebundener Weg: Das Center entscheidet über einen **Entwurf auf einer Kopie** des Buchs; das echte Buch
    /// und der Stapel bleiben bis zur Annahme unberührt (die Kopie wird nie zurückgeschrieben). Angenommen wird
    /// in einem Zug ohne `await` gebucht — die Meldung ist dieselbe, denn Beginn und Ende laufen seriell und
    /// `displacements` ändert Untergrenzen nur für bereits gehaltene Konten.
    private func bookAfterAcceptance(
        _ account: String, sourceID: UUID, at start: Date, permit: PlaybackStartPermit
    ) async -> Bool {
        var draft = ledger
        draft.begin(account: account, now: start)
        guard await ports.setOwnPlayback(draft.claim, permit) else {
            push(.rejected, forSource: sourceID)
            return false
        }
        push(.account(account), forSource: sourceID)
        ledger.begin(account: account, now: start)
        assert(ledger.claim == draft.claim, "Entwurf und Buchung ergeben dieselbe Meldung.")
        return true
    }

    private func end(sourceID: UUID) async {
        guard var stack = accountsBySource[sourceID], let taken = stack.popLast() else { return }
        if stack.isEmpty {
            accountsBySource.removeValue(forKey: sourceID)
        } else {
            accountsBySource[sourceID] = stack
        }
        // Ein abgelehnter Beginn hat nichts gebucht: kein Schreiben, kein Neuberechnen.
        guard case let .account(account) = taken else { return }
        ledger.end(account: account)
        _ = await ports.setOwnPlayback(ledger.claim, .unconditional)
        if ledger.isEmpty { stopObserving() }
        recompute()
    }

    // MARK: - Fremdbelegung

    private func startObservingIfNeeded() {
        guard observation == nil else { return }
        let updates = ports.occupancyUpdates
        observation = Task { [weak self] in
            for await snapshot in await updates() {
                guard !Task.isCancelled, let self else { return }
                await self.apply(snapshot)
            }
        }
    }

    private func stopObserving() {
        observation?.cancel()
        observation = nil
        lastSnapshot = nil
    }

    private func apply(_ snapshot: PresenceOccupancySnapshot) {
        // Eine Aufnahme, die nach dem Abbestellen noch eintrifft, zählt nicht mehr.
        guard observation != nil else { return }
        lastSnapshot = snapshot
        recompute()
    }

    /// Rechnet die Verdrängung aus Buch und letzter Aufnahme neu und verteilt sie an die Abonnenten.
    /// Läuft bei jeder Aufnahme **und** bei jedem Beginn/Ende: Ein Player, der kurz nach der Aufnahme
    /// startet, bekommt den Stand sofort.
    private func recompute() {
        if let snapshot = lastSnapshot {
            displacementsByAccount = ledger.displacements(in: snapshot, now: ports.clock())
        } else {
            displacementsByAccount = [:]
        }
        for (id, subscriber) in subscribers {
            let value = displacement(forSource: subscriber.sourceID)
            guard value != subscriber.last else { continue }
            subscribers[id]?.last = value
            subscriber.continuation.yield(value)
        }
    }

    private func displacement(forSource sourceID: UUID) -> PlaybackDisplacement? {
        // Abgelehnte Einträge sind unsichtbar; ein `.none` verdeckt wie in der Basis.
        guard case let .account(account)? = accountsBySource[sourceID]?.last(where: { $0 != .rejected }),
              let foreign = displacementsByAccount[account] else { return nil }
        return PlaybackDisplacement(deviceName: foreign.deviceName, foreignStartedAt: foreign.startedAt)
    }
}
