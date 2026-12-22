import Foundation
import IPTVModels
import IPTVSync

/// Die Wiedergabe-Sperre eines Anbieter-Kontos (B-859): Solange ein Player ein Konto über das Netz
/// abspielt, lädt keine eigene Zeile desselben Kontos.
///
/// **Nur bei Verbindungsgrenze 1** (`ConnectionLimit.single`). Bei mehreren Verbindungen oder
/// unbekannter Grenze ist `beginPlaybackHold` ein No-op, der `true` meldet: Download und
/// Wiedergabe laufen parallel wie vor B-859.
///
/// **Der Schlüssel ist das Konto, nicht die Quelle:** Die Playlist- und die Xtream-Fassung desselben
/// Kontos teilen sich die eine Verbindung und müssen einander sperren. Der Zähler läuft deshalb je
/// Konto; jede Quelle bildet über `ConnectionLimitProviding` auf ihr Konto ab.
///
/// Anbieter wie Testanbieter A dulden je Zugang praktisch eine Verbindung. Lädt das Gerät und spielt
/// zugleich, kappt der Anbieter eine von beiden — meist den Film. Deshalb hat die Wiedergabe
/// Vorfahrt: Der laufende Transfer wird zurückgestellt (Grund `ownPlayback`), und der Claim lässt
/// das Konto aus, bis die letzte Sperre endet. Danach setzen die Zeilen **von selbst** fort — im
/// Gegensatz zu `accessContended`, das auf „Jetzt fortsetzen" wartet, weil dort ein Fremder den
/// Zugang hält und jeder Anlauf ihn erneut kappte.
///
/// Gezählt wie die Datei-Lease (`playbackLeases`). Reiner Prozessspeicher — stirbt die App, stirbt
/// die Sperre mit.
extension DownloadCoordinator {

    /// Liest die Grenze der Quelle und merkt sie für die synchronen Prüfungen (Pipeline, Wache).
    ///
    /// Öffentlich seit B-860 PR 2c: Die App meldet die eigene Wiedergabe unter **demselben** Konto, das
    /// die Wiedergabe-Sperre gerade benutzt hat. Der Wert kommt aus dem Cache des Resolvers (der
    /// Wiedergabestart hat ihn eben aufgefrischt) — ein zweiter Resolver mit eigenem Budget wäre eine
    /// zusätzliche Anbieter-Anfrage.
    @discardableResult
    public func connectionLimit(forSource sourceID: UUID) async -> ConnectionLimit {
        let limit = await connectionLimits.connectionLimit(forSource: sourceID)
        limitBySource[sourceID] = limit
        return limit
    }

    /// Erwirbt eine Sperre für das Konto der Quelle und stellt jeden laufenden oder gerade
    /// entstehenden Transfer dieses Kontos zurück.
    ///
    /// **`true` heißt belegt oder nicht nötig:** Entweder gilt die Grenze 1 nicht (dann ist es ein
    /// No-op), oder es kann keinen Transfer des Kontos mehr geben, der eine Verbindung hält oder
    /// öffnet — der Abbruch ist ausgelöst, und der Claim sowie die Start-Pipeline respektieren die
    /// Sperre. Kehrt zurück, sobald der Abbruch ausgelöst ist, nicht erst nach dem terminalen
    /// Ereignis; der Player darf danach laden.
    ///
    /// **`false` heißt: nicht belegt, und es bleibt keine Sperre zurück.** Das passiert, wenn der
    /// Bestand nicht lesbar ist oder die Absicht nicht gespeichert werden konnte, während ein
    /// Transfer läuft. Der Zähler wird sauber zurückgenommen; der Aufrufer darf dann nichts
    /// freigeben. (Der Player spielt in dem Fall ohne Sperre weiter — Nutzerentscheid 2026-11-02.)
    ///
    /// **Die Startfreigabe bedingt nur den Erwerb** (B-907 PR 3b): Zähler und Stapel entstehen
    /// atomar unter `permit.performIfValid`, sonst bleibt keine Spur und das Ergebnis ist `false`.
    /// Ist die Pause durch, rastet die Sperre ein — gebundene Einträge verschwinden aus
    /// `conditionalHolds`, danach ist sie vorbehaltlos wie in der Basis (Übernahme in die nächste
    /// Folge, Rückgabe am Freigabepunkt). Wurde die Freigabe bis dahin widerrufen, nimmt die
    /// Funktion die Sperre zurück und meldet `false`. `.unconditional` läuft den Code der Basis:
    /// jede Körper-Ausführung gelingt, die `await`-Folge ist dieselbe, die Nebentabelle bleibt leer.
    @discardableResult
    public func beginPlaybackHold(sourceID: UUID, permit: PlaybackStartPermit) async -> Bool {
        let limit = await connectionLimit(forSource: sourceID)
        guard let account = limit.singleAccount else {
            return permit.performIfValid {
                holdAccountStacks[sourceID, default: []].append(HoldSlot(id: UUID(), account: nil))
            }
        }
        // Der Zähler steht direkt hinter der letzten Ablesung, ohne `await` dazwischen: Der Claim
        // und die Start-Pipeline lesen ihn, und jede Lücke ließe einen Start durch.
        let holdID = UUID()
        let bound = !permit.isUnconditional
        let committed = permit.performIfValid {
            playbackHolds[account, default: 0] += 1
            holdAccountStacks[sourceID, default: []].append(HoldSlot(id: holdID, account: account))
            if bound { conditionalHolds[holdID] = ConditionalHold(account: account, permit: permit) }
        }
        guard committed else { return false }
        guard await pauseTransfers(of: account) else {
            downloadDiagnosticsLogger.error(
                "dl-holdFailed: Pause nicht ausführbar, Wiedergabe läuft ohne Sperre"
            )
            await rollBackAcquisition(sourceID: sourceID, account: account, holdID: bound ? holdID : nil)
            return false
        }
        guard bound else { return true }
        // Einrasten: ohne `await` seit der Pause. Der Eintrag verschwindet nur unter gültiger
        // Freigabe; ein Widerruf bis hierher nimmt die ganze Sperre zurück.
        let latched = permit.performIfValid { conditionalHolds.removeValue(forKey: holdID) }
        guard latched else {
            await rollBackAcquisition(sourceID: sourceID, account: account, holdID: holdID)
            return false
        }
        return true
    }

    /// Nimmt einen gescheiterten oder widerrufenen Erwerb zurück. **Gebunden** (`holdID`) entfernt sie gezielt
    /// den eigenen Stapelplatz **über dessen Kennung** (`holdID`) und den Zähler des beim Erwerb gemerkten Kontos:
    /// Ein neuerer Erwerb derselben Quelle, etwa nach einem Wechsel der
    /// Grenze, behält seinen Eintrag. Ungebunden bleibt es `endPlaybackHold`, zeichengleich zur Basis.
    private func rollBackAcquisition(sourceID: UUID, account: String, holdID: UUID?) async {
        guard let holdID else {
            await endPlaybackHold(sourceID: sourceID)
            return
        }
        conditionalHolds.removeValue(forKey: holdID)
        guard var stack = holdAccountStacks[sourceID], let index = stack.firstIndex(where: { $0.id == holdID })
        else { return }
        stack.remove(at: index)
        if stack.isEmpty {
            holdAccountStacks.removeValue(forKey: sourceID)
        } else {
            holdAccountStacks[sourceID] = stack
        }
        await releaseAccountCount(account)
    }

    /// Der Zähler-Teil der Rückgabe: mit der letzten Sperre eines Kontos wird es wieder beansprucht.
    private func releaseAccountCount(_ account: String) async {
        guard let count = playbackHolds[account] else { return }
        if count > 1 {
            playbackHolds[account] = count - 1
            return
        }
        playbackHolds.removeValue(forKey: account)
        await schedulePass()
    }

    /// Gibt genau das zurück, was der letzte Erwerb dieser Quelle genommen hat. Mit der letzten
    /// Sperre eines Kontos wird es wieder beansprucht.
    public func endPlaybackHold(sourceID: UUID) async {
        // Den obersten **vorbehaltlosen** Platz: Plätze gebundener, noch nicht eingerasteter Erwerbe gehören deren
        // eigener Rücknahme (B-907 PR 3b). Ohne bedingte Einträge ist das der oberste Platz, wie in
        // der Basis.
        guard var stack = holdAccountStacks[sourceID],
              let index = stack.lastIndex(where: { conditionalHolds[$0.id] == nil }) else { return }
        let taken = stack.remove(at: index)
        if stack.isEmpty {
            holdAccountStacks.removeValue(forKey: sourceID)
        } else {
            holdAccountStacks[sourceID] = stack
        }
        guard let account = taken.account else { return }
        await releaseAccountCount(account)
    }

    /// Ob das Konto der Quelle gesperrt ist — eigene Wiedergabe oder ein anderes Gerät. Aus der
    /// zuletzt gelesenen Grenze, damit die Prüfung im selben Aktor-Zug bleibt. Wer sie braucht,
    /// hat die Grenze vorher mit `connectionLimit(forSource:)` aufgefrischt.
    ///
    /// Die Frage eines **neuen Starts**: Ein fremder Download sperrt hier unabhängig davon, wer
    /// früher begann. Für einen schon laufenden Transfer gilt `blockReason(forSource:ownStart:)`
    /// mit seiner Startzeit.
    func isPlaybackHeld(_ sourceID: UUID?) -> Bool {
        blockReason(forSource: sourceID, ownStart: nil) != nil
    }

    /// **Das eine Prädikat für beide Sperrquellen** (B-860): eigene Wiedergabe (`playbackHolds`) und
    /// Fremdbelegung durch andere Geräte (`remoteOccupancy`). Der Grund ist der, der **jetzt** gilt;
    /// wer ihn festhält, bestimmt ihn an der Mutation.
    ///
    /// - Parameter ownStart: Startzeit des eigenen **laufenden** Transfers, `nil` für einen neuen
    ///   Start. Nur ein fremder Download hängt davon ab (Gleichstand, `RemoteDownloadPrecedence`).
    ///
    /// **Die eigene Sperre hat Vorrang** beim Grund: Endet sie vor der fremden, bleibt die Zeile
    /// `suspended(.ownPlayback)` und setzt erst fort, wenn auch der Claim sie freigibt. Ohne
    /// `singleAccount` (mehrere Verbindungen, unbekannt) trifft nie etwas.
    ///
    /// **Der Verfall wird bei jedem Gebrauch gegen `now()` entschieden**, nie als zwischengespeicherter
    /// Wahrheitswert: Ein verfallener Eintrag sperrt nicht, auch wenn der Wecker noch nicht feuerte.
    func blockReason(forSource sourceID: UUID?, ownStart: Date?) -> DownloadSuspensionReason? {
        guard let sourceID, let account = limitBySource[sourceID]?.singleAccount else { return nil }
        if playbackHolds[account] != nil { return .ownPlayback }
        return remoteBlockReason(account: account, ownStart: ownStart)
    }

    /// Die Fremdbelegung allein — der zweite Teil von `blockReason`, wortgleich ausgelagert (B-907
    /// PR 3b), damit `holdBasis` sie ohne die eigene Sperre fragen kann.
    func remoteBlockReason(account: String, ownStart: Date?) -> DownloadSuspensionReason? {
        let current = now()
        for occupant in remoteOccupancy[account] ?? [] where occupant.expiresAt > current {
            switch occupant.kind {
            case .playback:
                return .remoteDevice
            case .download:
                guard let ownStart else { return .remoteDevice }
                if RemoteDownloadPrecedence.shouldYield(
                    ownStart: ownStart, ownID: remoteOwnDeviceID ?? "",
                    foreignStart: occupant.startedAt, foreignID: occupant.deviceID
                ) { return .remoteDevice }
            }
        }
        return nil
    }

    /// Alle Quellen, deren Konto gerade gesperrt ist — für den Claim. Ohne Sperren kostet das
    /// nichts; mit Sperren liest es die Quellen der Zeilen und fragt je Quelle die Grenze (aus dem
    /// lokalen Cache). **Eine veraltbare Momentaufnahme** — gerettet wird sie vom Start-Guard.
    func playbackHeldSourceIDs() async -> Set<UUID> {
        guard !playbackHolds.isEmpty || !remoteOccupancy.isEmpty else { return [] }
        var held: Set<UUID> = []
        for sourceID in await refreshedSourceIDs() where isPlaybackHeld(sourceID) {
            held.insert(sourceID)
        }
        publishRemoteBlocks()
        return held
    }

    /// Alle bekannten Quellen (Cache und Zeilen) mit frisch gelesener Grenze.
    func refreshedSourceIDs() async -> Set<UUID> {
        var candidates: Set<UUID> = Set(limitBySource.keys)
        if let rows = try? await registry.all() {
            candidates.formUnion(rows.compactMap(\.sourceID))
        }
        for sourceID in candidates { await connectionLimit(forSource: sourceID) }
        return candidates
    }

    /// **Alle Erwerber desselben Kontos warten auf dieselbe Pause.** `preempting` beweist nur die
    /// gespeicherte Absicht: Der echte Transport hat bis zum Abbruch weitere Wartepunkte, und in
    /// dieser Lücke hielte der Download seine Verbindung noch. Ein zweiter Erwerber, der den
    /// Zustand liest und „sicher" meldet, ließe den Player vor dem Abbruch laden. Deshalb läuft
    /// die Pause je Konto als ein Task, den spätere Erwerber abwarten.
    ///
    /// **Ein Erwerber verlässt sich nur auf eine Pause, deren Ablesung nach seinem Aufruf begann**
    /// (B-931, Restgrenze 3): Vor dem Ablesebeginn tritt er bei (`readingStarted == false`) und teilt
    /// das Ergebnis. Danach wartet er den Task nur ab (nie zwei Pausen eines Kontos zugleich), verwirft
    /// ein `true` und versucht es erneut mit einem frischen Task; ein `false` gibt er weiter (wie die Basis). Prüfung und Beitritt bzw.
    /// Anlegen liegen im selben Aktor-Zug, ohne `await` dazwischen.
    ///
    /// **Fortschritt, keine feste Schranke:** Jede Wiederholung wartet einen ganzen Task ab. Legt der Aufrufer
    /// selbst an oder tritt vor dem Ablesebeginn bei, endet er mit diesem Task. Ein verspätet eingeplanter
    /// Wartender kann aber einen Nachfolger, dessen Ablesung schon begonnen hat, erneut verwerfen, auch wenn
    /// diese Ablesung nach seinem ersten Eintritt lag. Bei endlich vielen konkurrierenden Erwerbern und
    /// abschließenden Tasks endet jeder Aufrufer; bei fortlaufender Konkurrenz gibt es keine feste Zahl an
    /// Durchläufen je Aufrufer. Eine künstliche Obergrenze gibt es bewusst nicht.
    func pauseTransfers(of account: String) async -> Bool {
        while true {
            if let running = inFlightPauses[account] {
                let outcome = await running.task.value
                clearPauseSlot(of: account, ifHolding: running.task)
                // Nur wer vor dem Ablesebeginn beitrat, darf ein `true` behalten. Ein `false` gilt
                // für jeden wie in der Basis (RG3-6): Der laufende Pass konnte die Pause nicht sichern.
                if !running.readingStarted || !outcome { return outcome }
                continue
            }
            let token = UUID()
            let pause = Task { () -> Bool in
                // Ein Versuch zwischen Sperrprüfung und `activeAttempt` ist für die Suche unten
                // unsichtbar: Erst warten, bis er steht (oder verworfen ist).
                await self.waitForBeginningAttempts(of: account)
                self.markPauseReadingStarted(of: account, token: token)
                return await self.suspendActiveTransferForAccountBlock(account: account, pauseSlot: account)
            }
            inFlightPauses[account] = InFlightPause(task: pause, token: token)
            let outcome = await pause.value
            clearPauseSlot(of: account, ifHolding: pause)
            return outcome
        }
    }

    /// Ab hier liest der Task: spätere Erwerber treten ihm nicht mehr bei.
    private func markPauseReadingStarted(of account: String, token: UUID) {
        guard inFlightPauses[account]?.token == token else { return }
        inFlightPauses[account]?.readingStarted = true
    }

    private func clearPauseSlot(of account: String, ifHolding task: Task<Bool, Never>) {
        if inFlightPauses[account]?.task == task { inFlightPauses.removeValue(forKey: account) }
    }

    /// Marke für die Start-Pipeline: unmittelbar vor `transport.begin`, im selben Aktor-Zug wie die
    /// Prüfung. `false` heißt: Das Konto ist gesperrt, es darf kein Auftrag entstehen. **Zwischen
    /// dieser Prüfung und `transport.begin` darf kein `await` liegen** (B-860: gilt für beide
    /// Sperrquellen).
    func markBeginningUnlessHeld(attemptID: UUID, sourceID: UUID?) -> Bool {
        guard !isPlaybackHeld(sourceID) else { return false }
        if let sourceID { beginningAttempts[attemptID] = sourceID }
        return true
    }

    /// Der Versuch steht als `activeAttempt` (oder ist gescheitert): wartende Sperren dürfen suchen.
    func finishBeginning(attemptID: UUID) {
        guard beginningAttempts.removeValue(forKey: attemptID) != nil else { return }
        let waiters = beginningWaiters
        beginningWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func waitForBeginningAttempts(of account: String) async {
        while beginningAttempts.values.contains(where: { limitBySource[$0]?.singleAccount == account }) {
            await withCheckedContinuation { beginningWaiters.append($0) }
        }
    }

    /// Erst persistieren, dann abbrechen — wie jede Verdrängung. Der Guard steht an der Mutation:
    /// Endet die Sperre während des Schreibvorgangs, nimmt die Funktion ihre Absicht zurück, statt
    /// einen gesunden Transfer ohne Grund zu beenden.
    ///
    /// `false` nur, wenn ein Transfer des Kontos weiterlaufen könnte: Bestand nicht lesbar oder die
    /// Absicht nicht gespeichert. Ein bereits angefordertes Anhalten, eine weitergezogene Zeile
    /// oder kein Transfer des Kontos sind sicher und ergeben `true`.
    ///
    /// `pauseSlot` ist das Konto, wenn der Aufruf aus dem Pause-Task kommt (`pauseTransfers`), sonst
    /// `nil`; er wird nur durchgereicht (B-907 PR 3b).
    func suspendActiveTransferForAccountBlock(account: String, pauseSlot: String?) async -> Bool {
        guard let active = activeAttempt else { return true }
        guard let rows = try? await registry.all() else { return false }
        guard let row = rows.first(where: { $0.currentAttemptID == active.id }),
              let rowSource = row.sourceID else { return true }
        if row.status == .preempting {
            return await handlePreemptingRowForAccountBlock(
                row, active: active, rowSource: rowSource, account: account, pauseSlot: pauseSlot
            )
        }
        guard row.status == .downloading || row.status == .preparing else { return true }
        guard await connectionLimit(forSource: rowSource).singleAccount == account else { return true }
        return await suspendForAccountBlock(
            row, attemptID: active.id, pool: active.pool, pauseSlot: pauseSlot
        )
    }

    /// Prüft eine bereits in `preempting` stehende Zeile (B-968): Nur wenn für diesen Versuch ein
    /// Abbruch am Transport ausgesprochen wurde (`spokenCancellations`), gilt sie als „schon
    /// angehalten“ (`true`). Stammt das `preempting` aus einer eigenen gescheiterten Rücknahme
    /// (`unsavedAccountBlockWithdrawals`), übernimmt dieser Durchlauf die bereits gespeicherte
    /// Absicht und spricht den Abbruch direkt aus; bei fremdem unausgesprochenem `preempting`
    /// liefert er `false`, ohne in den fremden Ablauf einzugreifen.
    private func handlePreemptingRowForAccountBlock(
        _ row: DownloadSnapshot, active: ActiveAttempt,
        rowSource: UUID, account: String, pauseSlot: String?
    ) async -> Bool {
        let attemptID = active.id
        let runID = active.runID
        guard !spokenCancellations.contains(runID) else { return true }
        guard await connectionLimit(forSource: rowSource).singleAccount == account else { return true }
        guard activeAttempt?.id == attemptID, activeAttempt?.runID == runID else { return true }
        guard !spokenCancellations.contains(runID) else { return true }
        guard unsavedAccountBlockWithdrawals.contains(runID) else { return false }
        return await resumeUnspokenAccountBlockSuspension(
            row, attemptID: attemptID, pool: active.pool, pauseSlot: pauseSlot
        )
    }

    /// Setzt eine frühere Konto-Pause fort, deren Rücknahme nicht gespeichert werden konnte (B-968):
    /// `.suspensionRequested` steht bereits an der Zeile, ein Abbruch wurde aber noch nicht
    /// ausgesprochen.
    private func resumeUnspokenAccountBlockSuspension(
        _ row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool, pauseSlot: String?
    ) async -> Bool {
        let ownStart = ownTransferClaim?.startedAt
        if await speaksCancellation(row, attemptID: attemptID, ownStart: ownStart) { return true }
        return await withdrawUnspokenPause(
            row, attemptID: attemptID, pool: pool, ownStart: ownStart, pauseSlot: pauseSlot
        )
    }

    /// Auch von der Start-Pipeline gerufen. `false` nur, wenn die Absicht nicht gespeichert werden
    /// konnte; eine abgelehnte Absicht heißt, die Zeile ist schon weitergezogen.
    ///
    /// **Der Grund wird an der Mutation bestimmt** (B-860), nicht vom Aufrufer mitgebracht: Zwischen
    /// Auslöser und Schreiben kann sich ändern, wer sperrt. Eine eigene Sperre gewinnt den Grund
    /// (`blockReason`); besteht gar keine Sperre mehr, wird nichts geschrieben. Nach dem Schreiben
    /// zählt nur noch, **dass** eine Sperre besteht — der Grund darf sich geändert haben. Sonst
    /// nimmt die Funktion ihre Absicht zurück, statt einen gesunden Transfer zu beenden.
    ///
    /// **Der Abbruch hängt an dem, worauf die Pause sich stützt** (B-907 PR 3b, `holdBasis`): Trägt
    /// sie eine vorbehaltlose Sperre, ruft sie `transport.suspend` wie die Basis. Trägt sie nur
    /// gebundene Sperren, spricht der Transport den Abbruch atomar unter deren Freigabe aus
    /// (`suspendIfPermitted`); war sie schon widerrufen, bleibt der Auftrag unangetastet und die
    /// Schleife liest die Grundlage neu. **R1:** Nach einem ausgesprochenen Abbruch gibt es keine
    /// Rücknahme — sie ließe die Zeile ohne Grund in `suspended` landen.
    ///
    /// `pauseSlot` ist das Konto, wenn der Aufruf aus dem Pause-Task kommt (`pauseTransfers`).
    @discardableResult
    func suspendForAccountBlock(
        _ row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool, pauseSlot: String?
    ) async -> Bool {
        let ownStart = ownTransferClaim?.startedAt
        let runID = activeAttempt?.id == attemptID ? activeAttempt?.runID : nil
        guard let reason = blockReason(forSource: row.sourceID, ownStart: ownStart) else { return true }
        guard let result = await applyTerminalAndSettle(
            .suspensionRequested(attemptID: attemptID, reason: reason), to: row.id
        ) else { return false }
        guard result.accepted else {
            guard let runID,
                  result.snapshot?.status == .preempting,
                  result.snapshot?.currentAttemptID == attemptID,
                  activeAttempt?.id == attemptID,
                  activeAttempt?.runID == runID,
                  !spokenCancellations.contains(runID) else { return true }
            guard unsavedAccountBlockWithdrawals.contains(runID) else { return false }
            return await resumeUnspokenAccountBlockSuspension(
                row, attemptID: attemptID, pool: pool, pauseSlot: pauseSlot
            )
        }
        // Ab hier ohne Unterbrechung bis zum Abbruch.
        if await speaksCancellation(row, attemptID: attemptID, ownStart: ownStart) { return true }
        return await withdrawUnspokenPause(
            row, attemptID: attemptID, pool: pool, ownStart: ownStart, pauseSlot: pauseSlot
        )
    }
}

/// Ein Platz im Stapel der Sperren einer Quelle (B-907 PR 3b): Die Kennung des Erwerbs
/// (bei gebundenen die Kennung in `conditionalHolds`) und das beim Erwerb gemerkte Konto (`nil`: ohne Grenze 1).
struct HoldSlot: Equatable {
    let id: UUID
    let account: String?
}

/// Eine gebundene Sperre, die noch nicht eingerastet ist (B-907 PR 3b): das Konto, das sie zählt,
/// und die Freigabe, unter der sie erworben wurde.
struct ConditionalHold {
    let account: String
    let permit: PlaybackStartPermit
}

/// Nur die Vorgabe der Paket-Tests: jede Quelle gilt als Zugang mit Grenze 1, geschlüsselt mit
/// der eigenen Kennung. Die Produktion übergibt immer eine echte Grenze (`ConnectionLimitResolver`).
struct AssumeSingleConnection: ConnectionLimitProviding {
    func connectionLimit(forSource sourceID: UUID) async -> ConnectionLimit {
        .single(account: sourceID.uuidString)
    }
}

/// Was ein anderes eigenes Gerät auf dem Konto tut (B-860 PR 3a).
public enum ForeignOccupantKind: Sendable, Equatable {
    case playback
    case download
}

/// Was der Player vor dem Start über den eigenen Download desselben Kontos wissen muss (B-859).
public struct PlaybackStartAssessment: Sendable, Equatable {
    /// Ein eigener Transfer dieses Kontos, der gerade läuft oder anläuft.
    public struct OwnTransfer: Sendable, Equatable {
        /// Fortschritt in Prozent (0 bei unbekannter Größe).
        public let percent: Int
        /// Läuft der Download nach einer Pause ab Byte-Stand weiter? Unbekannt (noch keine Antwort)
        /// zählt als „nein" — der Dialog nennt dann lieber den Verlust.
        public let resumable: Bool

        public init(percent: Int, resumable: Bool) {
            self.percent = percent
            self.resumable = resumable
        }
    }

    /// Ein **anderes eigenes Gerät**, das dasselbe Konto gerade belegt (B-860 PR 3a) — nur Art und
    /// Anzeigename für den Hinweis vor dem Start. Der Name wird nie gespeichert oder protokolliert.
    public struct ForeignOccupant: Sendable, Equatable {
        public let kind: ForeignOccupantKind
        public let deviceName: String

        public init(kind: ForeignOccupantKind, deviceName: String) {
            self.kind = kind
            self.deviceName = deviceName
        }
    }

    public let limit: ConnectionLimit
    /// Wie viele Sperren dieses Konto schon hält (ein anderer eigener Player spielt es).
    public let ownHoldCount: Int
    public let transfer: OwnTransfer?
    /// Die fremde Belegung desselben Kontos laut iCloud-Stand, falls der Hinweis-Pfad sie gelesen hat.
    /// Der Koordinator selbst füllt sie nie; die App ergänzt sie (`DownloadUIController.live`).
    public let foreign: ForeignOccupant?

    public init(
        limit: ConnectionLimit, ownHoldCount: Int, transfer: OwnTransfer?,
        foreign: ForeignOccupant? = nil
    ) {
        self.limit = limit
        self.ownHoldCount = ownHoldCount
        self.transfer = transfer
        self.foreign = foreign
    }

    /// Dieselbe Auskunft samt fremder Belegung — die App ergänzt, was nur sie lesen darf.
    public func withForeign(_ foreign: ForeignOccupant?) -> PlaybackStartAssessment {
        PlaybackStartAssessment(
            limit: limit, ownHoldCount: ownHoldCount, transfer: transfer, foreign: foreign
        )
    }

    /// Keine Grenze 1, kein Transfer: nichts zu fragen.
    public static let unrestricted = PlaybackStartAssessment(
        limit: .unknown, ownHoldCount: 0, transfer: nil
    )
}

extension DownloadCoordinator {

    /// Vorauswahl vor dem letzten Wartepunkt: `downloading` und `preparing` wie in der Basis;
    /// `preempting` solange für genau diesen Lauf (`runID`) noch kein Abbruch am Transport
    /// ausgesprochen wurde (B-968).
    private func couldBeRunning(_ row: DownloadSnapshot, runID: UUID) -> Bool {
        if row.status == .downloading || row.status == .preparing { return true }
        return row.status == .preempting && !spokenCancellations.contains(runID)
    }

    /// Läuft der Transfer der Zeile noch? `downloading` und `preparing` immer, `preempting` solange
    /// derselbe Systemauftrag (`activeAttempt?.runID == runID`) aktiv ist und für diesen Lauf noch
    /// kein Abbruch ausgesprochen wurde (B-907 PR 3b, B-968). Gilt einheitlich für eigene und fremde
    /// Verdrängungen, damit die Rückfrage vor dem Wiedergabestart nicht ausfällt.
    private func isStillRunning(_ row: DownloadSnapshot, active: ActiveAttempt) -> Bool {
        guard activeAttempt?.id == active.id, activeAttempt?.runID == active.runID else {
            return false
        }
        if row.status == .downloading || row.status == .preparing { return true }
        return row.status == .preempting && !spokenCancellations.contains(active.runID)
    }

    /// Die Auskunft für den Dialog vor dem Wiedergabestart. Liest nur; pausiert nichts.
    public func playbackStartAssessment(sourceID: UUID) async -> PlaybackStartAssessment {
        // Der Wiedergabestart ist der Anlass, die Grenze beim Anbieter aufzufrischen (budgetiert);
        // alle späteren Lesungen dieses Starts nehmen den gespeicherten Wert.
        let limit = await connectionLimits.refreshConnectionLimit(forSource: sourceID)
        limitBySource[sourceID] = limit
        guard let account = limit.singleAccount else {
            return PlaybackStartAssessment(limit: limit, ownHoldCount: 0, transfer: nil)
        }
        // **Nur vorbehaltlose Sperren** (B-907 PR 3b): Eine gebundene, noch nicht eingerastete
        // Sperre kann widerrufen werden; zählte sie hier, übersprünge der nächste Start Pause-Rückfrage und
        // Fremdhinweis wegen einer Sperre, die es gleich nicht mehr gibt. Ohne bedingte Einträge ist der Wert
        // der Zähler der Basis.
        let holds = (playbackHolds[account] ?? 0) - conditionalHolds.values.filter { $0.account == account }.count
        guard holds == 0, let active = activeAttempt, let rows = try? await registry.all(),
              let row = rows.first(where: { $0.currentAttemptID == active.id }),
              couldBeRunning(row, runID: active.runID),
              let rowSource = row.sourceID,
              await connectionLimit(forSource: rowSource).singleAccount == account,
              // Nach dem letzten Wartepunkt noch einmal gegen den **jetzigen** Koordinatorstand.
              isStillRunning(row, active: active) else {
            return PlaybackStartAssessment(limit: limit, ownHoldCount: holds, transfer: nil)
        }
        let percent: Int = if let expected = row.expectedByteCount, expected > 0 {
            Int(min(100, max(0, row.byteCount * 100 / expected)))
        } else {
            0
        }
        let hints = await transport.resumeHints(attemptID: active.id)
        return PlaybackStartAssessment(
            limit: limit, ownHoldCount: holds,
            transfer: .init(percent: percent, resumable: hints?.allowsResuming ?? false)
        )
    }
}
