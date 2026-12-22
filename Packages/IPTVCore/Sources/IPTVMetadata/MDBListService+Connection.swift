import Foundation
import IPTVModels
import IPTVSync

/// Verbinden, Trennen, Zustand und Abgleich der MDBList-Anbindung (B-909, Plan 8.1).
///
/// - **Gespeichert wird erst nach erfolgreicher Prüfung** — bei jedem Fehler bleibt der Schlüsselbund so, wie er war.
/// - **Trennen** und **Abgleich** sind je **ein** synchroner Abschnitt ohne `await`: Epoche erhöhen, Schlüssel
///   entfernen, Zustand und Wertungen räumen. Der Tageszähler des Geräts bleibt.
/// - **Der Schlüssel liegt nie in einem Fehler, einer Beschreibung oder in den Defaults.**
extension MDBListService {
    // MARK: - Verbinden

    /// Verbinden ist ein **Vorgang**: Er merkt sich die Karte (`operationTicket`) und die Reset-Epoche, ruft den
    /// Kandidaten als **Probe** ab (die nie persistenten Zustand schreibt, auch nicht bei `401`/`429`) und
    /// übernimmt danach alles in **einem** synchronen, zugelassenen Abschnitt: Karte, Reset-Epoche und Abbruch
    /// prüfen (sonst `superseded`), ausstehendes Aufräumen erledigen, Schlüssel speichern, Epoche erhöhen,
    /// Abdruck, Generation und Kontozustand setzen. Ein bereits gespeicherter gleicher Schlüssel bleibt
    /// trotzdem eine Probe.
    public func connect(_ input: String) async -> MDBListConnectOutcome {
        guard let normalized = MDBListKeyConfiguration.normalizedKey(input) else { return .invalidInput }
        operationTicket &+= 1
        let ticket = operationTicket
        let resetEpoch = ActivityQuiesce.current.epoch
        func superseded() -> Bool {
            ticket != operationTicket || Task.isCancelled || ActivityQuiesce.current.epoch != resetEpoch
        }

        let candidate = MDBListKeyConfiguration.StoredKey(apiKey: normalized)
        let performed = await perform(
            Request(kind: .account, key: candidate, scope: nil, probe: ProbeTicket(ticket: ticket, resetEpoch: resetEpoch)),
            quotaOf: { $0.quota }, apply: { _, _ in },
            operation: { try await $0.account() }
        )
        let account: MDBListAccount
        switch performed.result {
        case .failure(let error):
            if superseded() { return .superseded }
            return outcome(for: error)
        case .success(let value):
            account = value
        }

        return takeOver(account, candidate: candidate, resetEpoch: resetEpoch, superseded: superseded)
    }

    /// Der eine Abschnitt: prüfen, dann übernehmen — ohne `await` dazwischen.
    private func takeOver(
        _ account: MDBListAccount, candidate: MDBListKeyConfiguration.StoredKey, resetEpoch: UInt64,
        superseded: () -> Bool
    ) -> MDBListConnectOutcome {
        enum Taken { case superseded, saveFailed, connected }
        var taken = Taken.superseded
        let admitted = ActivityQuiesce.current.performGuardedWrite(sinceEpoch: resetEpoch) {
            guard !superseded() else { return }
            // Ausstehendes Aufräumen zuerst, damit alte Zeilen nicht wieder sichtbar werden. Gelingt es nicht,
            // bleibt der Merker stehen und die Zeilen unsichtbar; das Verbinden gilt trotzdem.
            if isCleanupPending { _ = removeRatingsAndClearMarker() }
            do {
                try MDBListKeyConfiguration.save(
                    candidate.apiKey, store: keyStore, defaults: defaults, inAdmittedSection: true
                )
            } catch {
                taken = .saveFailed
                return
            }
            invalidateOperations()
            defaults.set(candidate.fingerprint, forKey: Self.lastSeenFingerprintKey)
            var state = MDBListAccountState(fingerprint: candidate.fingerprint)
            state.username = account.username
            state.quota = account.quota
            MDBListAccountStateStorage.write(state, defaults: defaults)
            taken = .connected
        }
        guard admitted else {
            return ActivityQuiesce.current.blockReason != nil ? .resetInProgress : .superseded
        }
        switch taken {
        case .superseded: return .superseded
        case .saveFailed: return .storageFailed
        case .connected: return .connected(username: account.username)
        }
    }

    private func outcome(for error: any Error) -> MDBListConnectOutcome {
        switch error {
        case MDBListError.unauthorized:
            return .invalidKey
        case MDBListError.forbidden:
            return .accountRejected
        case MDBListError.rateLimited(let retryAfter, let resetAt, _):
            let now = clock.wall()
            let duration = MDBListGateRules.serverPauseDuration(retryAfter: retryAfter, resetAt: resetAt, now: now)
            return .rateLimited(until: now.addingTimeInterval(duration), isDailyLimit: resetAt != nil)
        case MDBListDenial.serverPause(let until, let isDailyLimit):
            return .rateLimited(until: until, isDailyLimit: isDailyLimit)
        case MDBListDenial.resetInProgress:
            return .resetInProgress
        default:
            // `badResponse`, `network`, Abbruch und jede andere Verweigerung: nichts gespeichert.
            return .unreachable
        }
    }

    // MARK: - Trennen

    /// „MDBList trennen“ — **ein** synchroner, zugelassener Abschnitt ohne `await`.
    ///
    /// Epoche und Karte steigen; der Merker `mdblistPendingCleanup` wird **vor** dem Entfernen des Schlüssels
    /// gesetzt. Der Schlüssel wird entfernt und durch Nachlesen bestätigt. Nur bei Erfolg werden Kontozustand
    /// und Abdruck gelöscht, die Generation steigt und alle Wertungszeilen werden im selben Abschnitt gelöscht;
    /// scheitert **nur** das Löschen der Zeilen, bleibt der Merker stehen (die Zeilen sind unsichtbar, und jeder
    /// spätere Abschnitt versucht es erneut). Bei einem laufenden Katalog-Reset wird nichts geändert.
    public func disconnect() -> MDBListDisconnectOutcome {
        var outcome = MDBListDisconnectOutcome.resetInProgress
        ActivityQuiesce.current.performGuardedWrite(sinceEpoch: ActivityQuiesce.current.epoch) {
            invalidateOperations()
            let wasPending = isCleanupPending
            defaults.set(true, forKey: Self.pendingCleanupKey)
            guard MDBListKeyConfiguration.remove(store: keyStore, defaults: defaults, inAdmittedSection: true) else {
                if !wasPending { defaults.removeObject(forKey: Self.pendingCleanupKey) }
                outcome = .failed
                return
            }
            forgetLocalState()
            _ = removeRatingsAndClearMarker()
            outcome = .disconnected
        }
        return outcome
    }

    /// Liegt lokaler Zustand einer Verbindung vor (Wertungszeilen oder Kontozustand)? Ein unlesbarer Speicher
    /// zählt vorsichtshalber als „ja“. **Synchron.**
    private var hasLocalConnectionState: Bool {
        if MDBListAccountStateStorage.read(defaults: defaults) != nil { return true }
        guard let rows = try? table.count() else { return true }
        return rows > 0
    }

    /// Kontozustand und gemerkten Abdruck verwerfen (der Tageszähler bleibt). **Nur in einem zugelassenen
    /// Abschnitt aufrufen.**
    private func forgetLocalState() {
        MDBListAccountStateStorage.remove(defaults: defaults)
        defaults.removeObject(forKey: Self.lastSeenFingerprintKey)
    }

    // MARK: - Auffrischen

    /// Kostenloser Kontoabruf mit dem gespeicherten Schlüssel (beim Öffnen der Einstellungsseite): frischt
    /// Name und Kontingent auf bzw. merkt die Ablehnung. Verbucht wird nur, solange der Nachweis gilt.
    public func refreshAccount() async {
        guard case .present(let key) = readKey() else { return }
        _ = await perform(
            Request(kind: .account, key: key, scope: capture(key)),
            quotaOf: { $0.quota },
            apply: { output, state in
                state.username = output.username
                state.isRejected = false
            },
            operation: { try await $0.account() }
        )
    }

    // MARK: - Weitergabe an das Apple TV

    /// Was die iPhone-Bestätigung anzeigt: Kontoname und ein **opaker Identitätsnachweis** des Schlüssels, aus
    /// **einer** Lesung. Der Nachweis ist der nicht umkehrbare Abdruck (`MDBListKeyConfiguration.fingerprint`),
    /// nie der Schlüssel; er wird nicht geloggt und nicht gespeichert.
    public struct TransferOffer: Sendable, Equatable {
        /// `nil`, wenn MDBList keinen Namen lieferte.
        public let username: String?
        public let proof: String

        public init(username: String?, proof: String) {
            self.username = username
            self.proof = proof
        }
    }

    /// Das Angebot für die Bestätigung — `nil`, wenn kein sendbarer Schlüssel gespeichert ist: nichts gespeichert,
    /// Schlüsselbund nicht lesbar oder die Verbindung abgelehnt (`401`/`403` am Kontoabruf).
    public func transferOffer() -> TransferOffer? {
        guard case .present(let key) = readKey() else { return nil }
        let state = MDBListAccountStateStorage.read(defaults: defaults).flatMap { $0.fingerprint == key.fingerprint ? $0 : nil }
        if state?.isRejected == true { return nil }
        return TransferOffer(username: state?.username, proof: key.fingerprint)
    }

    /// Der gespeicherte Schlüssel als Kopplungs-Nutzlast — **nur** für die bestätigte Übertragung vom iPhone an
    /// den Apple TV und **nur, wenn der aktuell gespeicherte Schlüssel der bestätigte ist** (`proof`). Wechselt
    /// der Schlüssel zwischen Anzeige und Bestätigung (iCloud) oder verschwindet er, gibt es `nil`; der Aufrufer
    /// holt dann eine neue Bestätigung ein. Der Aufrufer reicht die Bytes sofort an die Kopplung und hält sie
    /// nie in einem Zustand.
    public func storedKeyForTransfer(matching proof: String) -> Data? {
        guard let offer = transferOffer(), offer.proof == proof, case .present(let key) = readKey(),
              key.fingerprint == proof
        else { return nil }
        return MDBListKeyConfiguration.transferData(for: key.apiKey)
    }

    // MARK: - Zustand

    public func status(now: Date? = nil) -> MDBListConnectionStatus {
        Self.status(
            reading: readKey(),
            accountState: MDBListAccountStateStorage.read(defaults: defaults),
            now: now ?? clock.wall()
        )
    }

    /// Reine Funktion über (Schlüssel-Lesung, Kontozustand, Zeit). Ein Kontozustand eines anderen Abdrucks
    /// zählt nicht.
    static func status(
        reading: MDBListKeyConfiguration.Reading, accountState: MDBListAccountState?, now: Date
    ) -> MDBListConnectionStatus {
        switch reading {
        case .absent:
            return .notConnected
        case .unavailable:
            return .unavailable
        case .present(let key):
            let state = accountState.flatMap { $0.fingerprint == key.fingerprint ? $0 : nil }
            if state?.isRejected == true { return .rejected }
            let quota = state?.quota.flatMap { $0.resetAt > now ? $0 : nil }
            let pause = state?.pause.flatMap { $0.until > now ? $0 : nil }
            return .connected(
                username: state?.username, quota: quota, pausedUntil: pause?.until,
                isDailyLimit: pause?.isDailyLimit ?? false
            )
        }
    }

    // MARK: - Abgleich

    /// Für den Wechsel in den Vordergrund und das Öffnen der Einstellungen — **ohne `await`**, ein einziger
    /// zugelassener Abschnitt: Schlüsselbund lesen, mit dem gemerkten Abdruck vergleichen und die Folgen
    /// anwenden. Ein ausstehendes Aufräumen wird dabei erneut versucht.
    /// - **geändert:** Epoche und Karte steigen, Generation hochzählen, Abdruck merken; bei einem *anderen*
    ///   Schlüssel den Kontozustand verwerfen (der Wertungsspeicher bleibt);
    /// - **`absent` bestätigt, obwohl vorher ein Abdruck bekannt war:** wie Trennen aufräumen;
    /// - **`unavailable`:** nichts tun.
    public func reconcile() {
        ActivityQuiesce.current.performGuardedWrite(sinceEpoch: ActivityQuiesce.current.epoch) {
            if isCleanupPending { _ = removeRatingsAndClearMarker() }
            let lastSeen = defaults.string(forKey: Self.lastSeenFingerprintKey)
            switch readKey() {
            case .unavailable:
                return
            case .absent:
                // Auch ohne gemerkten Abdruck: Ein über iCloud eingetroffener Schlüssel kann schon Zeilen oder
                // Kontozustand hinterlassen haben, bevor ein Abgleich ihn merkte.
                guard lastSeen != nil || hasLocalConnectionState else { return }
                invalidateOperations()
                defaults.set(true, forKey: Self.pendingCleanupKey)
                forgetLocalState()
                MDBListKeyConfiguration.recordObservedKeyChange(defaults: defaults)
                _ = removeRatingsAndClearMarker()
            case .present(let key):
                guard key.fingerprint != lastSeen else { return }
                invalidateOperations()
                if lastSeen != nil { MDBListAccountStateStorage.remove(defaults: defaults) }
                MDBListKeyConfiguration.recordObservedKeyChange(defaults: defaults)
                defaults.set(key.fingerprint, forKey: Self.lastSeenFingerprintKey)
            }
        }
    }
}
