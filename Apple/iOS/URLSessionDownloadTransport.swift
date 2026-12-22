import Foundation
import IPTVModels
import IPTVSync
import os
import IPTVDownloads

/// Die **einzige** Datei, die URLSession kennt (B-624-Neuentwurf, PR 3).
///
/// Sie übersetzt Systemrückrufe in Ereignisse und tut sonst nichts: keine Entscheidung über
/// Zustände, kein Zugriff auf die Registry, keine Datei-Logik jenseits der einen synchronen
/// Übernahme. Alles Entscheidbare liegt im Paket (`DownloadTransferAssessment`), weil dieses
/// Target kein Test-Target hat — was hier steht, ist bewusst so wenig wie möglich.
///
/// `@unchecked Sendable`, weil der veränderliche Zustand vollständig unter einem
/// `OSAllocatedUnfairLock` liegt und die Delegate-Rückrufe von System-Queues kommen.
final class URLSessionDownloadTransport: NSObject, @unchecked Sendable, URLSessionDownloadDelegate {

    /// App-Wissen, nicht Paket-Wissen. Bewusst dieselben Kennungen wie im Vorgängerentwurf:
    /// Altaufträge aus Testbuilds entsorgt der Zombie-Abbruch beim ersten Start.
    enum SessionIdentifiers {
        static let wifiOnly = "de.lokalwerk.iptv.downloads.wifi"
        static let allowsCellular = "de.lokalwerk.iptv.downloads.cellular"
    }

    struct State {
        var sessions: [DownloadSessionPool: URLSession] = [:]
        var backgroundCompletions: [DownloadSessionPool: @Sendable () -> Void] = [:]
        /// Ein Abbruch, der **vor** dem Auftrag angefordert wurde, muss ihn verhindern — sonst
        /// liefe ein Transfer zu einer Zeile, die ihn nicht mehr will.
        var cancellationRequests: Set<UUID> = []
        /// Versuchskennungen, zu denen `dl-resumeHints` schon geschrieben wurde — einmal je Auftrag.
        var loggedResumeHints: Set<UUID> = []
        /// B-859: Dieselbe Auskunft, die `dl-resumeHints` protokolliert, für die Abfrage vor einer
        /// Pause. Prozessspeicher, nur Merkmale.
        var resumeHints: [UUID: DownloadResumeHints] = [:]
        /// **B-859.** Zurückstellungen, die wir selbst angefordert haben, mit dem Stand ihrer zwei
        /// Rückmeldungen: Der Abschluss der Abbruchanfrage (Fortsetzungsblock) und der Delegate-
        /// Rückruf `didCompleteWithError` treffen in keiner zugesagten Reihenfolge ein. Gemeldet wird
        /// erst, wenn beide da sind — sonst könnte `resumable` falsch ausfallen.
        var suspensions: [UUID: SuspensionStage] = [:]
        /// **Fortsetzungsblöcke — ausschließlich Prozessspeicher** (ADR 0002, Addendum): gebunden an
        /// die Versuchskennung, nie geschrieben, nie protokolliert. Der Block trägt die Adresse samt
        /// Zugangsdaten. Er stirbt mit dem Prozess; danach beginnt das Fortsetzen bei null.
        var resumeData: [UUID: Data] = [:]
        /// Höchststand von `totalBytesWritten` je Versuch — Grundlage von `DownloadContentionCheck`.
        /// Ein Höchststand, weil der Stand eines gekappten Auftrags am Ende nicht mehr lesbar ist.
        var highWaterBytes: [UUID: Int64] = [:]
        /// Versuche, die mit einem Fortsetzungsblock gestartet wurden: Scheitern sie vor dem ersten
        /// neuen Byte, war der Block unbrauchbar (`resumeRejected`).
        var resumedAttempts: Set<UUID> = []
        /// Sitzungen, die ihr **Ende bereits gemeldet** haben und deren Quittung noch aussteht.
        ///
        /// Getrennt von `backgroundCompletions` gefuehrt, weil beide Verschiedenes bedeuten: Ein
        /// gehaltener Handler heisst „eine Quittung ist faellig", nicht „die Zustellung ist
        /// durch". Ein frisches Aufwecken legt seinen Handler ab, **bevor** iOS die zugehoerigen
        /// Rueckrufe liefert — die beiden zu verwechseln hiesse, zu frueh zu quittieren.
        var finishedPools: Set<DownloadSessionPool> = []
    }

    let state: OSAllocatedUnfairLock<State>
    private let fileStore: any DownloadFileStoring
    /// Eigene, paketgetestete Sperre für Auswahl UND Zustellung einer Meldung. Die App hält hier
    /// keine zweite Auslegung derselben Nebenläufigkeitsregel mehr vor.
    private let eventPipeline = DownloadTransportEventPipeline()

    /// Der Strom, den der **aktuelle** Konsument liest.
    var events: AsyncStream<DownloadTransportEvent> {
        eventPipeline.events
    }

    /// **Die serielle Reihe, an der die Ordnung hängt.**
    ///
    /// Beide Sitzungen liefern ihre Rückrufe hierher, und `aliveAttemptIDs()` stellt sich an
    /// dieselbe Reihe an. Was vorher eingereiht wurde, ist damit vorher zugestellt — das ist die
    /// Barriere, die PR 2 am Vertrag verlangt.
    private let delegateQueue: OperationQueue

    init(fileStore: any DownloadFileStoring) {
        self.state = OSAllocatedUnfairLock(initialState: State())
        self.fileStore = fileStore
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "de.lokalwerk.iptv.downloads.delegate"
        self.delegateQueue = queue
        super.init()
        // **Beide Sitzungen sofort**, nicht erst bei Bedarf: Erst die Delegate-Anbindung stellt
        // aufgelaufene Meldungen zu, und die System-Vollzugsmeldung kann für jede der beiden
        // kommen. Eine faul erzeugte Sitzung verlöre genau die Meldungen, für die es sie gibt.
        state.withLock { state in
            state.sessions[.wifiOnly] = makeSession(
                identifier: SessionIdentifiers.wifiOnly, allowsCellular: false
            )
            state.sessions[.allowsCellular] = makeSession(
                identifier: SessionIdentifiers.allowsCellular, allowsCellular: true
            )
        }
    }

    private func makeSession(identifier: String, allowsCellular: Bool) -> URLSession {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        // **Ohne diese Zeile kommt bei manchen Anbietern kein Byte an** (B-654). Einen
        // Hintergrund-Transfer führt ein Systemdienst aus, und die sonst automatisch ergänzte
        // Client-Kennung fehlt dabei; Anbieter, die eine verlangen, antworten mit HTTP 401. Der
        // Inhalt der Kennung entsteht im Paket, weil dieses Target kein Test-Target hat.
        configuration.httpAdditionalHeaders = DownloadClientIdentity.headers(
            name: AppClientIdentity.name, version: AppClientIdentity.version
        )
        configuration.allowsCellularAccess = allowsCellular
        // Teure Netze (Hotspot) gehören zur Mobilfunk-Freigabe, nicht zur WLAN-Sitzung.
        configuration.allowsExpensiveNetworkAccess = allowsCellular
        configuration.sessionSendsLaunchEvents = true
        // Kein `isDiscretionary`: Der Nutzer hat den Download ausdrücklich angestoßen und
        // erwartet, dass er läuft — nicht, dass das System einen günstigen Zeitpunkt sucht.
        configuration.isDiscretionary = false
        // **Ohne diese Zeile gilt Apples Vorgabe: sieben Tage** (B-682). Eine Hintergrund-Sitzung
        // lässt einen Auftrag bei einem Leitungsfehler nicht scheitern, sondern versucht still
        // weiter, bis genau diese Frist greift — und meldet der App bis dahin nichts. Bei B-676
        // stand eine Zeile deshalb ohne ein einziges Byte und ohne jedes Ereignis auf „lädt".
        // Der Wert liegt im Paket, weil dieses Target kein Test-Target hat.
        configuration.timeoutIntervalForResource = DownloadPolicy.transferResourceTimeout
        return URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
    }

    func session(for pool: DownloadSessionPool) -> URLSession? {
        state.withLock { $0.sessions[pool] }
    }

    private func pool(of session: URLSession) -> DownloadSessionPool? {
        switch session.configuration.identifier {
        case SessionIdentifiers.wifiOnly: .wifiOnly
        case SessionIdentifiers.allowsCellular: .allowsCellular
        default: nil
        }
    }

    /// **Ein frischer Strom für einen neuen Konsumenten — bei gleichbleibenden Sitzungen.**
    ///
    /// Endet die Verarbeitung (etwa weil ein Schreibvorgang endgültig scheiterte), muss ein
    /// späterer Anlauf im selben Prozess wieder lesen können. Ein `AsyncStream` trägt aber genau
    /// einen Konsumenten; ein zweiter `for await` auf demselben Strom ist nicht vorgesehen.
    ///
    /// **Die Sitzungen bleiben dabei bewusst unangetastet.** Sie neu zu erzeugen wäre der
    /// naheliegende, aber falsche Weg: Zwei Hintergrund-Sitzungen mit derselben Kennung sind
    /// undefiniertes Verhalten. Ausgetauscht wird nur die Tür, durch die gemeldet wird — die
    /// laufenden Systemaufträge merken davon nichts.
    func prepareForNewPipeline() {
        let pendingPools = state.withLock { state -> [DownloadSessionPool] in
            // Beides muss zutreffen: Ende gemeldet UND Quittung noch offen.
            let replayable = state.finishedPools.filter { state.backgroundCompletions[$0] != nil }
            return Array(replayable)
        }
        eventPipeline.prepareForNewConsumer()
        // **Was in der alten Leitung ungelesen lag, ist verloren — und eine Meldung darf das
        // nicht sein**: der Schlussmarker einer Sitzung. Nur er löst die
        // Quittung an das System aus, wenn es die App wegen fertiger Übertragungen geweckt hat.
        //
        // **Die Bedingung dafür ist enger, als sie zunächst aussieht**:
        // Nachgereicht wird nur für Sitzungen, die ihr Ende **schon gemeldet hatten**. Ein
        // gehaltener Handler allein genügt nicht — er heißt „eine Quittung ist fällig", nicht
        // „die Zustellung ist durch". Ein frisches Aufwecken legt seinen Handler ab, bevor iOS
        // die zugehörigen Rückrufe liefert; auf dieser Grundlage zu quittieren hieße, das System
        // die App suspendieren zu lassen, während die Fertigmeldungen noch unverarbeitet sind.
        for pool in pendingPools {
            eventPipeline.yield(.backgroundEventsFinished(pool: pool))
        }
    }

    func yield(_ event: DownloadTransportEvent) {
        eventPipeline.yield(event)
    }

    /// Jede Delegate-Methode beginnt hiermit. Ohne lesbare Kennung ist der Auftrag per Definition
    /// ein Zombie — er gehört zu keiner Zeile und ist auch nicht adressierbar.
    func attemptID(of task: URLSessionTask) -> UUID? {
        task.taskDescription.flatMap(UUID.init(uuidString:))
    }
}

// MARK: - DownloadTransporting

extension URLSessionDownloadTransport: DownloadTransporting {

    /// Einmaliger B-699-Reset: beendet alle Aufträge der beiden ausschließlich für Downloads
    /// verwendeten Hintergrundsitzungen. Die Registry ist zu diesem Zeitpunkt bereits geleert;
    /// nachlaufende Rückrufe sind deshalb absichtlich verwaist und können nur ihr eigenes
    /// Staging-Artefakt bereinigen.
    func cancelAllLegacyTasks() async {
        for pool in DownloadSessionPool.allCases {
            guard let session = session(for: pool) else { continue }
            for task in await session.allTasks {
                if let attemptID = attemptID(of: task) {
                    _ = state.withLock { $0.cancellationRequests.insert(attemptID) }
                }
                // Schlicht `cancel()`: Aufträge ohne Zeile gehören niemandem, ein Block daraus
                // wäre nur Adresse im Speicher ohne Nutzen (ADR 0002).
                task.cancel()
            }
        }
    }

    /// Die URL lebt ausschließlich im Scope dieser Methode (ADR 0002): keine Eigenschaft, keine
    /// Sammlung, kein Log nimmt sie auf. Was das System danach intern über den laufenden Auftrag
    /// speichert, ist Hintergrund-Downloads inhärent und an dessen Lebensdauer gebunden.
    func begin(attemptID: UUID, url: URL, allowsCellular: Bool) async -> Bool {
        let pool = DownloadSessionPool.pool(allowsCellular: allowsCellular)
        guard let session = session(for: pool) else { return false }
        // Ein bereits angeforderter Abbruch sperrt diesen Versuch. Der Aufrufer vollzieht danach
        // selbst — von hier kommt zu diesem Versuch dann kein einziges Ereignis mehr.
        guard !state.withLock({ $0.cancellationRequests.contains(attemptID) }) else { return false }
        // **Fortsetzen statt neu starten** (B-859), wenn für diese Kennung ein Block im Speicher
        // liegt. Er wird dabei entnommen: Je Kennung gibt es nur einen Fortsetzungsversuch, und ein
        // verbrauchter Block soll nicht länger als nötig im Speicher bleiben. Die übergebene
        // Adresse bleibt in diesem Fall ungenutzt — der Block trägt seine eigene.
        let resume = state.withLock { state -> Data? in
            // Eine alte Vormerkung gehört zum beendeten Auftrag, nicht zu diesem.
            state.suspensions.removeValue(forKey: attemptID)
            state.highWaterBytes.removeValue(forKey: attemptID)
            let data = state.resumeData.removeValue(forKey: attemptID)
            if data != nil { state.resumedAttempts.insert(attemptID) }
            return data
        }
        let task: URLSessionDownloadTask
        if let resume {
            task = session.downloadTask(withResumeData: resume)
        } else {
            task = session.downloadTask(with: URLRequest(url: url))
        }
        // Vor `resume`: Ein Auftrag ohne Kennung wäre nach einem Prozessneustart nicht mehr
        // seiner Zeile zuzuordnen.
        task.taskDescription = attemptID.uuidString
        task.resume()
        return true
    }

    /// Bricht ab, was es wirklich gibt — und **meldet nur, was wirklich abgebrochen wurde.**
    /// Für einen nie existierenden Auftrag folgt kein `taskCancelled`; der Aufrufer weiß das und
    /// vollzieht selbst.
    func cancel(attemptID: UUID) async {
        // Verworfen, weil die Vormerkung idempotent ist: `insert` meldet zurück, ob die Kennung
        // schon vorlag — für einen zweiten Abbruchwunsch zum selben Versuch gilt aber genau
        // dasselbe wie für den ersten, und die Auswertung sitzt ohnehin beim Abschluss.
        state.withLock { state in
            state.cancellationRequests.insert(attemptID)
            // Ein Abbruch will keinen Neustart: Der Block hat keinen Besitzer mehr (B-859).
            state.resumeData.removeValue(forKey: attemptID)
        }
        for pool in DownloadSessionPool.allCases {
            guard let session = session(for: pool) else { continue }
            for task in await session.allTasks where self.attemptID(of: task) == attemptID {
                // Schlicht `cancel()` — hier entsteht kein Fortsetzungsblock. Der Block enthält die
                // vollständige Adresse samt Zugangsdaten (ADR 0002) und entsteht seit B-859
                // ausschließlich in `suspendTask`, im Prozessspeicher und an die Kennung gebunden.
                task.cancel()
            }
        }
    }

    /// **Die Antwort entsteht erst hinter allen bereits eingereihten Rückrufen.**
    ///
    /// `allTasks` wird auf der Delegate-Reihe beantwortet, an der auch die Rückrufe hängen; was
    /// das System vorher eingereiht hat, steht damit schon im Strom. **Was das nicht abdeckt:**
    /// Meldungen, die iOS nach einem Kaltstart noch gar nicht ausgeliefert hat — dafür sagt Apple
    /// keine Reihenfolge gegenüber `getAllTasks` zu. Die Barriere verkleinert das Fenster;
    /// geschlossen wird es paketseitig durch `interrupted`, das die Versuchskennung hält, bis der
    /// Beweis nachgereicht ist. Diese Zusage darf nicht stärker klingen, als sie ist.
    func aliveAttemptIDs() async -> [DownloadSessionPool: Set<UUID>] {
        var result: [DownloadSessionPool: Set<UUID>] = [:]
        for pool in DownloadSessionPool.allCases {
            guard let session = session(for: pool) else { continue }
            var alive: Set<UUID> = []
            for task in await session.allTasks {
                guard let attemptID = self.attemptID(of: task) else {
                    // Unlesbare Beschreibung: nicht adressierbar, also Zombie.
                    task.cancel()
                    continue
                }
                if task.state == .suspended { task.resume() }
                alive.insert(attemptID)
            }
            result[pool] = alive
        }
        return result
    }

    /// **Lesen und Abbrechen im selben Block auf der Delegate-Reihe** (B-676): `getAllTasks`
    /// beantwortet auf genau der Reihe, auf der auch die Rückrufe laufen. Zwischen dem gelesenen
    /// Byte-Stand und dem Abbruch kann damit keine Meldung liegen — anders als bei zwei getrennten
    /// Aufrufen, zwischen denen die Reihe sekundenlang mit einer synchronen Dateiübernahme belegt
    /// sein kann.
    func cancelIfWithoutBytes(
        attemptID: UUID, beyond baseline: Int64, permit: DownloadCancellationPermit?
    ) async -> DownloadCancellationOutcome {
        for pool in DownloadSessionPool.allCases {
            guard let session = session(for: pool) else { continue }
            let outcome: DownloadCancellationOutcome? = await withCheckedContinuation { continuation in
                session.getAllTasks { tasks in
                    guard let task = tasks.first(where: { self.attemptID(of: $0) == attemptID }) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    guard task.countOfBytesReceived > baseline else {
                        let cancelled: Bool
                        if let permit {
                            cancelled = permit.cancelIfValid {
                                // Vormerkung und Abbruch unter demselben Schloss wie die
                                // Gültigkeit: Ein Netzkipp dazwischen kann den Abbruch nicht
                                // mehr nachträglich durchsetzen oder verhindern.
                                _ = self.state.withLock { $0.cancellationRequests.insert(attemptID) }
                                // Schlicht `cancel()`, kein Block — siehe `cancel(attemptID:)`.
                                task.cancel()
                            }
                        } else {
                            _ = self.state.withLock { $0.cancellationRequests.insert(attemptID) }
                            task.cancel()
                            cancelled = true
                        }
                        continuation.resume(returning: cancelled ? .cancelled : .noLongerWanted)
                        return
                    }
                    continuation.resume(returning: .bytesArrived)
                }
            }
            if let outcome { return outcome }
        }
        return .noTask
    }

    /// Die Zahl kommt vom Systemauftrag selbst, nicht aus unserem Ereignisstrom — und sie entsteht
    /// auf derselben Delegate-Reihe wie die Rückrufe. Was das System gemeldet hat, ist damit
    /// enthalten, auch wenn die Meldung darüber noch unterwegs ist (B-676).
    func resumeHints(attemptID: UUID) async -> DownloadResumeHints? {
        state.withLock { $0.resumeHints[attemptID] }
    }

    func receivedByteCount(attemptID: UUID) async -> Int64? {
        for pool in DownloadSessionPool.allCases {
            guard let session = session(for: pool) else { continue }
            for task in await session.allTasks where self.attemptID(of: task) == attemptID {
                return task.countOfBytesReceived
            }
        }
        return nil
    }

    func acknowledgeBackgroundEvents(pool: DownloadSessionPool) async {
        let completion = state.withLock { state -> (@Sendable () -> Void)? in
            state.finishedPools.remove(pool)
            return state.backgroundCompletions.removeValue(forKey: pool)
        }
        guard let completion else { return }
        await MainActor.run { completion() }
    }
}

// MARK: - Hintergrund-Vollzugsmeldung

extension URLSessionDownloadTransport {
    /// Nimmt den System-Handler entgegen. Quittiert wird er ausschließlich über den Marker im
    /// Ereignisstrom — also erst, wenn alles davor verarbeitet und gespeichert ist.
    func storeBackgroundCompletion(pool: DownloadSessionPool, handler: @escaping @Sendable () -> Void) {
        state.withLock { $0.backgroundCompletions[pool] = handler }
    }

    /// B-897: Entnimmt alle gehaltenen Handler **synchron** — für einen Erstaufbau, der verweigert
    /// wurde oder scheiterte und deshalb nie einen Schlussmarker lesen wird. Synchron, damit der
    /// Aufrufer die Entnahme im selben Sperrabschnitt erledigen kann, in dem er seinen Lauf freigibt:
    /// Ein danach abgelegter Handler eines neuen Weckrufs gehört dem nächsten Lauf. Aufgerufen werden
    /// die Closures vom Aufrufer, außerhalb jeder Sperre.
    func takeAllBackgroundCompletions() -> [@Sendable () -> Void] {
        state.withLock { state in
            let taken = Array(state.backgroundCompletions.values)
            state.backgroundCompletions = [:]
            state.finishedPools = []
            return taken
        }
    }
}

// MARK: - Delegate → Ereignisse

extension URLSessionDownloadTransport {

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let attemptID = attemptID(of: downloadTask) else { return }
        logResumeHintsOnce(for: attemptID, response: downloadTask.response)
        state.withLock { state in
            state.highWaterBytes[attemptID] = max(state.highWaterBytes[attemptID] ?? 0, totalBytesWritten)
        }
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        yield(.progressed(
            attemptID: attemptID, byteCount: totalBytesWritten, expectedByteCount: expected
        ))
    }

    /// **Ohne ein einziges `await`.** Apples Vertrag: Die gemeldete Temp-Datei existiert nur bis
    /// zur Rückkehr aus dieser Methode. Wer hier den Aktor wechselt, findet sie nicht mehr vor.
    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let attemptID = attemptID(of: downloadTask) else { return }
        logResumeHintsOnce(for: attemptID, response: downloadTask.response)
        let response = downloadTask.response as? HTTPURLResponse
        let verdict = DownloadTransferAssessment.verdict(
            statusCode: response?.statusCode,
            mimeType: downloadTask.response?.mimeType,
            finalURL: downloadTask.response?.url,
            suggestedFilename: downloadTask.response?.suggestedFilename
        )
        switch verdict {
        case let .reject(reason):
            // Playlist-Maskerade oder Fehlerseite mit Status 200: nicht übernehmen. Das System
            // räumt die Temp-Datei selbst weg.
            let (highWater, wasResumed) = state.withLock {
                ($0.highWaterBytes[attemptID] ?? 0, $0.resumedAttempts.contains(attemptID))
            }
            // **Nach vorhandenen Bytes ist eine Absage ein Beleg für einen fremd belegten Zugang**
            // (B-859): Der Hintergrunddienst hat den gekappten Auftrag selbst wiederholt und die
            // ~162-Byte-Absage als „Erfolg" gemeldet. Ohne vorherige Bytes bleibt es bei der
            // sichtbaren Ablehnung — das ist die erste Antwort des Anbieters.
            switch DownloadContentionDiagnostics.judge(
                attemptID: attemptID, observation: .responseRejected(reason), errorCode: nil,
                highWaterBytes: highWater
            ) {
            case .contended:
                yield(.transferContended(
                    attemptID: attemptID, resumable: false, fallbackReason: reason
                ))
            case .notContended, .suspended:
                if wasResumed, highWater == 0 {
                    yield(.resumeRejected(attemptID: attemptID))
                } else {
                    yield(.transferFailed(attemptID: attemptID, reason: reason))
                }
            }
        case let .accept(containerExtension):
            do {
                try fileStore.stage(from: location, attemptID: attemptID)
            } catch {
                // Bandbreite bezahlt, Datei verloren — ehrlich gemeldet statt stillschweigend.
                yield(.transferFailed(attemptID: attemptID, reason: .storageUnavailable))
                return
            }
            yield(.fileStaged(
                attemptID: attemptID, containerExtension: containerExtension
            ))
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
    ) {
        guard let attemptID = attemptID(of: task) else { return }
        logResumeHintsOnce(for: attemptID, response: task.response)
        // Die Kennung ist einmalig; ohne Räumen wüchse die Menge mit jedem Versuch.
        let (highWater, wasResumed) = state.withLock { state -> (Int64, Bool) in
            state.loggedResumeHints.remove(attemptID)
            state.resumeHints.removeValue(forKey: attemptID)
            return (
                state.highWaterBytes.removeValue(forKey: attemptID) ?? 0,
                state.resumedAttempts.remove(attemptID) != nil
            )
        }
        guard let error else {
            // Kein Ereignis: Der Erfolgsweg lief über `didFinishDownloadingTo`.
            return
        }
        let urlError = error as? URLError
        let wasCancelledByUs = state.withLock { $0.cancellationRequests.remove(attemptID) != nil }
        if wasCancelledByUs, urlError?.code == .cancelled {
            // Ein Nutzerabbruch schlägt eine gleichzeitige Zurückstellung: kein Block mehr.
            state.withLock { state in
                state.suspensions.removeValue(forKey: attemptID)
                state.resumeData.removeValue(forKey: attemptID)
            }
            yield(.taskCancelled(attemptID: attemptID))
            return
        }
        // Der Fortsetzungsblock im Fehler (nur lesen, nie protokollieren — ADR 0002, Addendum).
        let errorResumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let isOurSuspension = state.withLock { $0.suspensions[attemptID] != nil }
        let observation = Self.contentionObservation(
            code: urlError?.code, isOurSuspension: isOurSuspension, hasResumeData: errorResumeData != nil
        )
        let fallbackReason = DownloadTransferAssessment.failureReason(for: error)
        switch DownloadContentionDiagnostics.judge(
            attemptID: attemptID, observation: observation, errorCode: urlError?.code.rawValue,
            highWaterBytes: highWater
        ) {
        case .suspended:
            noteCallbackOfSuspension(attemptID: attemptID, errorResumeData: errorResumeData)
        case let .contended(resumable):
            if resumable, let errorResumeData {
                state.withLock { $0.resumeData[attemptID] = errorResumeData }
            }
            yield(.transferContended(
                attemptID: attemptID, resumable: resumable, fallbackReason: fallbackReason
            ))
        case .notContended:
            if wasResumed, highWater == 0 {
                yield(.resumeRejected(attemptID: attemptID))
            } else {
                yield(.transferFailed(attemptID: attemptID, reason: fallbackReason))
            }
        }
    }

    /// Die geschlossene Beobachtung zum Fehlercode (B-859) — eigene Funktion, damit der Rückruf
    /// unter der Längengrenze bleibt (B-920).
    private static func contentionObservation(
        code: URLError.Code?, isOurSuspension: Bool, hasResumeData: Bool
    ) -> DownloadContentionCheck.Observation {
        if code == .cancelled {
            .cancelled(byUs: isOurSuspension, hasResumeData: hasResumeData)
        } else if code == .networkConnectionLost {
            .connectionLost(hasResumeData: hasResumeData)
        } else {
            .otherError
        }
    }

    /// Der Marker steht garantiert hinter allen Meldungen seiner Sitzung: Die Reihe ist seriell,
    /// und die Yield-Reihenfolge erhält sie im Strom.
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        guard let pool = pool(of: session) else { return }
        // Vermerkt, BEVOR gemeldet wird: Nur so kann ein Neuaufbau später unterscheiden, ob die
        // Sitzung ihr Ende schon gemeldet hatte oder ob ein Aufwecken noch mitten in der
        // Zustellung steckt.
        // Verworfen: Der Vermerk ist eine Menge, und ob diese Sitzung ihr Ende zum ersten oder
        // wiederholten Mal meldet, ändert nichts — gemeldet wird danach in jedem Fall.
        _ = state.withLock { $0.finishedPools.insert(pool) }
        yield(.backgroundEventsFinished(pool: pool))
    }

    /// Einmal je Versuch, sobald eine HTTP-Antwort da ist — auch ohne erstes Byte.
    private func logResumeHintsOnce(for attemptID: UUID, response: URLResponse?) {
        guard let http = response as? HTTPURLResponse else { return }
        let shouldLog = state.withLock { $0.loggedResumeHints.insert(attemptID).inserted }
        if shouldLog {
            let hints = DownloadResumeHints(http: http)
            state.withLock { $0.resumeHints[attemptID] = hints }
            logDownloadResumeHints(attemptID: attemptID, hints: hints)
        }
    }
}
