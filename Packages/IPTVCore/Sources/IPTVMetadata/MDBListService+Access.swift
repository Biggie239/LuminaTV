import Foundation
import IPTVModels

/// Der Zugang zu MDBList innerhalb des einen Besitzers (B-909, Plan 5 und 17 Punkt 7; Muster
/// `TMDBAccess.perform`): Plätze, Tageszähler, Reserve, Server-Pause, Fehlerpausen, Ablehnungsmerker.
///
/// Jeder Netzabruf geht durch `perform`. Es gibt drei Abschnitte, jeder synchron: **Zulassen** (Entscheidung
/// und Buchung), der Abruf (`await`, das einzige Netz), **Verbuchen** (Gültigkeit prüfen, dann schreiben).
extension MDBListService {
    enum Kind {
        case title(MDBListTitleKey)
        case account

        var decisionKind: MDBListGateDecision.Kind {
            switch self {
            case .title: .title
            case .account: .account
            }
        }
    }

    /// Ausgang eines Abrufs. `recorded`: Das Ergebnis wurde im zugelassenen Abschnitt verbucht, der Nachweis
    /// galt bis zuletzt. Bei einer Verweigerung oder einer Probe ist es `false`.
    struct Performed<Output> {
        let result: Result<Output, Error>
        let recorded: Bool
    }

    /// Was ein Abruf ist: die Art, der Schlüssel und der Vorgangsnachweis.
    ///
    /// **`scope == nil` heißt Probe** (Verbinden): Sie schreibt nie persistenten Zustand — nicht bei Erfolg,
    /// nicht bei `401`/`429` — und merkt sich allenfalls eine Pause im Arbeitsspeicher.
    struct Request {
        let kind: Kind
        let key: MDBListKeyConfiguration.StoredKey
        let scope: MDBListScope?
        /// Nur bei einer Probe: der Vorgang, zu dem sie gehört. Ist er überholt (neuer `connect`, `disconnect`,
        /// beobachteter Wechsel) oder lag ein Reset dazwischen, geht die Probe nicht ins Netz und merkt sich
        /// auch keine Pause.
        var probe: ProbeTicket?
    }

    struct ProbeTicket {
        let ticket: UInt64
        let resetEpoch: UInt64
    }

    /// Gehört die Probe noch zum laufenden Vorgang? Synchron.
    func isProbeCurrent(_ probe: ProbeTicket?) -> Bool {
        guard let probe else { return false }
        let quiesce = ActivityQuiesce.current
        return probe.ticket == operationTicket && probe.resetEpoch == quiesce.epoch && quiesce.blockReason == nil
    }

    /// - Parameter inBlock: läuft im selben zugelassenen Abschnitt wie das Verbuchen (nur mit gültigem Nachweis).
    func perform<Output: Sendable>(
        _ request: Request,
        quotaOf: (Output) -> MDBListQuota?,
        apply: (Output, inout MDBListAccountState) -> Void,
        operation: (MDBListClient) async throws -> Output,
        admits: () -> Bool = { true },
        inBlock: (Result<Output, Error>) -> Void = { _ in }
    ) async -> Performed<Output> {
        // 1. Platz und Zulassung: Der Platz ist belegt, sobald dies `nil` meldet.
        if let refusal = await reserve(request, admits: admits) {
            return Performed(result: .failure(refusal), recorded: false)
        }

        // 2. Abruf — der einzige Punkt mit Netz.
        let client = MDBListClient(apiKey: request.key.apiKey, transport: transport)
        let result: Result<Output, Error>
        do {
            result = .success(try await operation(client))
        } catch {
            result = .failure(error)
        }

        // 3. Verbuchen — ohne `await`, und nur, solange der Nachweis gilt.
        return settle(request, result: result, quotaOf: quotaOf, apply: apply, inBlock: inBlock)
    }

    /// Wartet auf einen Platz (abbrechbar; ein Abbruch belegt und verbucht nichts) und lässt zu. `nil`: Der Platz
    /// ist belegt, der Abruf darf laufen. Sonst die Verweigerung — der Platz ist dann schon wieder frei. Ab dem
    /// Platz bis zum Ende der Zulassung **kein `await`**.
    /// `admits`: eine Zulassung des Aufrufers, synchron im selben Abschnitt geprüft (geteilter Titelabruf: wartet noch
    /// jemand?).
    private func reserve(_ request: Request, admits: () -> Bool) async -> Error? {
        do {
            try await acquireSlot()
        } catch {
            return error
        }
        if Task.isCancelled || !admits() {
            releaseSlot()
            return CancellationError()
        }
        if let denial = admit(request) {
            releaseSlot()
            return denial
        }
        return nil
    }

    private func settle<Output: Sendable>(
        _ request: Request,
        result: Result<Output, Error>,
        quotaOf: (Output) -> MDBListQuota?,
        apply: (Output, inout MDBListAccountState) -> Void,
        inBlock: (Result<Output, Error>) -> Void
    ) -> Performed<Output> {
        releaseSlot()
        if case .title(let title) = request.kind { titlesInFlight.remove(title) }
        let booking = Booking(
            kind: request.kind, fingerprint: request.key.fingerprint, now: clock.wall(), mono: clock.monotonic()
        )
        guard let scope = request.scope else {
            // Eine überholte Probe merkt sich keine Pause — sonst sperrte sie ein späteres `connect`.
            if isProbeCurrent(request.probe), case .failure(let error) = result,
               case MDBListError.rateLimited(let retryAfter, let resetAt, _) = error {
                let duration = MDBListGateRules.serverPauseDuration(retryAfter: retryAfter, resetAt: resetAt, now: booking.now)
                rememberProbePause(
                    fingerprint: booking.fingerprint, duration: duration, isDailyLimit: resetAt != nil, mono: booking.mono
                )
            }
            return Performed(result: result, recorded: false)
        }
        let recorded = write(in: scope) {
            switch result {
            case .success(let output):
                mutateState(booking.fingerprint) { state in
                    state.quota = MDBListQuota.merged(state.quota, quotaOf(output))
                    apply(output, &state)
                }
                if case .title = request.kind { consecutiveFailures = 0 }
            case .failure(let error):
                // Bei einem Abbruch bleibt der Tageszähler erhöht (der Abruf kann unterwegs gewesen sein);
                // sonst wird nichts verbucht.
                if !(error is CancellationError) {
                    settleFailure((error as? MDBListError) ?? .badResponse, booking)
                }
            }
            inBlock(result)
        }
        return Performed(result: result, recorded: recorded)
    }

    /// Was ein Verbuchen über den Abruf wissen muss.
    struct Booking {
        let kind: Kind
        let fingerprint: String
        let now: Date
        let mono: TimeInterval
    }

    // MARK: - Zulassen

    /// Entscheidung und Belegung — synchron. `nil`: zugelassen (Platz bleibt belegt, bei einem Titel auch der
    /// Titel und der Tageszähler). Sonst die Verweigerung; der Aufrufer gibt den Platz frei.
    ///
    /// Mit Nachweis läuft das **im Schreibabschnitt**: Buchung des Tageszählers und Gültigkeit stehen
    /// zusammen, ein überholter oder gesperrter Vorgang bucht nichts.
    private func admit(_ request: Request) -> MDBListDenial? {
        // Ein Reset schlägt alles: vor jeder Buchung und ohne Netz verweigern.
        if ResetGate.refuse() != nil { return .resetInProgress }
        let (kind, fingerprint) = (request.kind, request.key.fingerprint)
        let now = clock.wall()
        let mono = clock.monotonic()
        guard let scope = request.scope else {
            // Probe: Titelabrufe gibt es ohne Nachweis nicht; ein Kontoabruf liest nur. Eine überholte Probe
            // geht nicht ins Netz.
            if case .title = kind { return .staleKey }
            guard isProbeCurrent(request.probe) else { return .staleKey }
            return MDBListGateDecision.denial(for: decisionInputs(
                kind: kind, fingerprint: fingerprint, isProbe: true, now: now, mono: mono
            ))
        }
        var denial: MDBListDenial?
        let ran = write(in: scope) {
            denial = MDBListGateDecision.denial(for: decisionInputs(
                kind: kind, fingerprint: fingerprint, isProbe: false, now: now, mono: mono
            ))
            guard denial == nil else { return }
            if case .title(let title) = kind {
                titlesInFlight.insert(title)
                bookTitleCall(on: now)
            }
        }
        if !ran { return ResetGate.refuse() != nil ? .resetInProgress : .staleKey }
        return denial
    }

    private func decisionInputs(
        kind: Kind, fingerprint: String, isProbe: Bool, now: Date, mono: TimeInterval
    ) -> MDBListGateDecision.Inputs {
        let state = currentState(fingerprint)
        let pause = serverPause(for: fingerprint, state: state, isProbe: isProbe, now: now, mono: mono)
        var inputs = MDBListGateDecision.Inputs(kind: kind.decisionKind, now: now)
        inputs.isRejected = state?.isRejected ?? false
        inputs.serverPauseRemaining = pause?.remaining
        inputs.serverPauseIsDaily = pause?.isDaily ?? false
        inputs.quota = state?.quota
        if case .title(let title) = kind {
            let today = MDBListDayCounter.utcDay(of: now)
            inputs.dayCount = MDBListDayCounter.read(defaults: defaults)?.effectiveCount(on: today) ?? 0
            inputs.titleInFlight = titlesInFlight.contains(title)
            inputs.titleCooldownActive = (titleCooldowns[title] ?? 0) > mono
            inputs.generalCooldownActive = (generalCooldownUntil ?? 0) > mono
        }
        return inputs
    }

    private func settleFailure(_ failure: MDBListError, _ booking: Booking) {
        let fingerprint = booking.fingerprint
        if case .rateLimited(let retryAfter, let resetAt, let quota) = failure {
            let duration = MDBListGateRules.serverPauseDuration(retryAfter: retryAfter, resetAt: resetAt, now: booking.now)
            mutateState(fingerprint) { $0.quota = MDBListQuota.merged($0.quota, quota) }
            applyServerPause(
                duration: duration, isDailyLimit: resetAt != nil, fingerprint: fingerprint,
                now: booking.now, mono: booking.mono
            )
            return
        }
        switch (failure, booking.kind) {
        case (.unauthorized, _), (.forbidden, .account):
            mutateState(fingerprint) { $0.isRejected = true }
        case (.forbidden, .title(let title)):
            setTitleCooldown(title, mono: booking.mono)
        case (_, .title(let title)):
            setTitleCooldown(title, mono: booking.mono)
            consecutiveFailures += 1
            if consecutiveFailures >= MDBListGateRules.failuresBeforeGeneralPause {
                generalCooldownUntil = booking.mono + MDBListGateRules.generalErrorPause
                consecutiveFailures = 0
            }
        default:
            // Netz- und Serverfehler am Kontoabruf: weder Titelpause noch Fehlerzähler — der Kontoabruf
            // ist nutzergesteuert und kostenlos, er soll die Titelabrufe nicht anhalten.
            break
        }
    }

    // MARK: - Plätze

    func acquireSlot() async throws {
        try Task.checkCancellation()
        if running < MDBListGateRules.maxConcurrent, waiters.isEmpty {
            running += 1
            return
        }
        let id = nextWaiterID
        nextWaiterID &+= 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters.append(Waiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func cancelWaiter(id: UInt64) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    /// Gibt den Platz frei oder reicht ihn an den ersten Wartenden weiter.
    func releaseSlot() {
        if waiters.isEmpty {
            running = max(0, running - 1)
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    // MARK: - Zustand (nur in zugelassenen Abschnitten schreiben)

    func currentState(_ fingerprint: String) -> MDBListAccountState? {
        guard let state = MDBListAccountStateStorage.read(defaults: defaults), state.fingerprint == fingerprint
        else { return nil }
        return state
    }

    /// Liest, ändert und schreibt den Zustand **dieses** Abdrucks; ein Zustand eines anderen wird ersetzt.
    func mutateState(_ fingerprint: String, _ body: (inout MDBListAccountState) -> Void) {
        var state = currentState(fingerprint) ?? MDBListAccountState(fingerprint: fingerprint)
        body(&state)
        MDBListAccountStateStorage.write(state, defaults: defaults)
    }

    private func bookTitleCall(on now: Date) {
        let today = MDBListDayCounter.utcDay(of: now)
        let counter = MDBListDayCounter.read(defaults: defaults) ?? MDBListDayCounter(day: today, count: 0)
        counter.incremented(on: today).write(defaults: defaults)
    }

    // MARK: - Pausen

    /// Restdauer der Server-Pause dieses Schlüssels; `nil` ohne laufende Pause. Eine Probe prüft zusätzlich ihre
    /// Pausen im Arbeitsspeicher (der Schlüssel ist noch nicht gespeichert); ein gespeicherter Zustand **desselben**
    /// Abdrucks zählt dabei mit, damit „Verbinden“ mit dem schon verbundenen Schlüssel eine laufende Pause nicht
    /// umgeht.
    private func serverPause(
        for fingerprint: String, state: MDBListAccountState?, isProbe: Bool, now: Date, mono: TimeInterval
    ) -> (remaining: TimeInterval, isDaily: Bool)? {
        var best: (remaining: TimeInterval, isDaily: Bool)?
        if isProbe, let probe = probePauses[fingerprint] {
            let remaining = probe.deadline - mono
            if remaining <= 0 {
                probePauses[fingerprint] = nil
            } else {
                best = (remaining, probe.isDailyLimit)
            }
        }
        guard let record = state?.pause else {
            if !isProbe { pauseMemo = nil }
            return best
        }
        let deadline: TimeInterval
        if let memo = pauseMemo, memo.fingerprint == fingerprint, memo.record == record {
            deadline = memo.deadline
        } else {
            // Wiederherstellung aus der Wanduhr (Neustart oder von außen geänderter Zustand).
            let duration = max(0, record.until.timeIntervalSince(record.setAt))
            let elapsed = now.timeIntervalSince(record.setAt)
            let remaining: TimeInterval
            if elapsed < 0 {
                // Uhr zurückgestellt: die ursprüngliche Dauer gilt ab jetzt neu.
                remaining = min(duration, MDBListGateRules.pauseCap)
            } else {
                remaining = min(record.until.timeIntervalSince(now), MDBListGateRules.pauseCap - elapsed)
            }
            deadline = mono + remaining
            pauseMemo = PauseMemo(fingerprint: fingerprint, record: record, deadline: deadline)
        }
        let remaining = deadline - mono
        guard remaining > 0 else { return best }
        if let existing = best, existing.remaining >= remaining { return existing }
        return (remaining, record.isDailyLimit)
    }

    private func applyServerPause(
        duration: TimeInterval, isDailyLimit: Bool, fingerprint: String, now: Date, mono: TimeInterval
    ) {
        let state = currentState(fingerprint)
        // Eine längere, schon laufende Pause bleibt (gleichzeitig eingetroffene Antworten).
        if let existing = serverPause(for: fingerprint, state: state, isProbe: false, now: now, mono: mono),
           existing.remaining >= duration {
            return
        }
        let record = MDBListServerPause(
            until: now.addingTimeInterval(duration), setAt: now, isDailyLimit: isDailyLimit
        )
        mutateState(fingerprint) { $0.pause = record }
        pauseMemo = PauseMemo(fingerprint: fingerprint, record: record, deadline: mono + duration)
    }

    private func rememberProbePause(fingerprint: String, duration: TimeInterval, isDailyLimit: Bool, mono: TimeInterval) {
        probePauses = probePauses.filter { $0.value.deadline > mono }
        if probePauses.count >= MDBListGateRules.probePauseCapacity, probePauses[fingerprint] == nil,
           let victim = probePauses.keys.first {
            probePauses[victim] = nil
        }
        probePauses[fingerprint] = ProbePause(deadline: mono + duration, isDailyLimit: isDailyLimit)
    }

    private func setTitleCooldown(_ title: MDBListTitleKey, mono: TimeInterval) {
        titleCooldowns = titleCooldowns.filter { $0.value > mono }
        if titleCooldowns.count >= MDBListGateRules.titleCooldownCapacity, titleCooldowns[title] == nil,
           let oldest = titleCooldowns.min(by: { $0.value < $1.value })?.key {
            titleCooldowns[oldest] = nil
        }
        titleCooldowns[title] = mono + MDBListGateRules.titleErrorPause
    }
}
