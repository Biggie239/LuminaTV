import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync
import SwiftData

// Der dauerhafte Kopf: Datei lesen, schreiben, und die Ruhigstellung beim App-Reset.

/// Ausgeliehene gespeicherte Plätze samt der Erneuerung, zu der sie gehören.
struct LentSlides {
    let slides: [CatalogHeroSlideModel]
    let task: Task<CatalogHeroStore.BuildResult, Never>
}

/// Die dauerhaften Zutaten des Schlüssels samt der Frage, ob eine Datei überhaupt gelten darf.
struct DurableKeyParts {
    let generation: UUID?
    let derivationVersion: Int
    let canPersist: Bool
    let sourceExists: Bool
}

extension CatalogHeroStore {
    typealias StoredRowsReading = (ModelContainer, MemoKey, CatalogStoredRowsRequest, ContentLockSnapshot)
        async throws -> CatalogStoredRows

    /// Der Produktionsweg des Nachschlagens (`readStoredRows`).
    nonisolated static func currentRows(
        _ container: ModelContainer, _ key: MemoKey, _ wanted: CatalogStoredRowsRequest, _ locks: ContentLockSnapshot
    ) async throws -> CatalogStoredRows {
        try await CatalogStoredRowsReader.read(
            modelContainer: container, sourceID: key.sourceID, kind: key.kind, wanted: wanted, locks: locks
        )
    }

    /// **Die Nachbedingung des Aufbaus:** Gemerkt und geschrieben wird nur, wenn sich seit dem Start
    /// nichts gedreht hat — der ganze Schlüssel ist gleich, die Quelle existiert noch, keine
    /// Epoche ist dazwischengekommen. Geschrieben wird gegen den Stand von `danach`.
    func remember(
        _ result: BuildResult, input: BuildInput, after danach: BuildInput, startEpoch: Int
    ) async {
        // B-980: Auch der Katalog von jetzt muss noch der des Schlüssels sein —
        // die Nachprüfung kann den alten Stand gelesen haben, während der Import umschwenkte.
        guard !result.isStale, !result.isInvalidForKey, danach.key == input.key, danach.sourceExists,
              startEpoch == epoch, belongsToCurrentCatalog(input.key) else { return }
        store(result.slides, for: input.key)
        await persistIfBuilt(result, input: danach)
    }

    /// **Abgleich mit der Quellenliste** — die einzige Naht, an der der Kopf von gelöschten Quellen
    /// erfährt (`AppRootView` ruft ihn bei jeder Änderung von `allSources`). Kein Löschweg muss den
    /// Kopf kennen: UI-Löschung, Fernlöschung, Waisen-Bereinigung, Reset und Kontowechsel ändern
    /// alle die `Source`-Tabelle. Die Oberfläche ist nur der Auslöser; **die Wahrheit liest der
    /// Abgleich selbst** (`LiveSourceIDsReader`, abseits des Hauptthreads), und ein Lesefehler heißt
    /// nicht „keine Quellen": Dann geschieht nichts. Ein Gedächtnis über frühere Listen gibt es
    /// nicht, jeder Abgleich räumt gegen die tatsächlich lebende Menge.
    ///
    /// **Die Reihenfolge schützt eine neu angelegte Quelle:** (1) Kandidaten festhalten — Quellen
    /// mit laufender Arbeit (`activeWork`), Memo-Eintrag oder Datei; (2) erst danach die lebende
    /// Menge lesen;
    /// (3) nur Kandidaten räumen, die dort fehlen. Eine Quelle, die nach dem Schnappschuss entsteht,
    /// ist nie Kandidat; eine, die vorher Kopf-Zustand hatte, existierte schon vor dem Lesen und
    /// steht in dessen Ergebnis. Was ein einzelner Abgleich verpasst (Zustand, der nach dem
    /// Schnappschuss entsteht), räumt der nächste: Jede Listenänderung löst ihn erneut aus.
    ///
    /// **Entwertet** (Epoche, Tickets) wird genau dann, wenn Totes gefunden wurde. Die laufende
    /// Arbeit eines `slides`-Aufrufs bleibt vom Start bis nach dem Schreiben registriert — auch in
    /// der Nachprüfung, wenn weder Memo noch Datei existieren, und unabhängig vom verdrängbaren Memo.
    /// Eine tote Quelle mit unfertiger Arbeit ist damit immer Kandidat: Schreibt der Auftrag vor
    /// `fileStore.reconcile`, löscht dieser Abgleich die Datei; danach lehnt das Ticket ihn ab.
    /// Der Teil nach dem Lesen läuft bis zur Datei-Hälfte ohne Unterbrechung auf dem Hauptakteur.
    /// Den Schnappschuss der Hauptakteur-Zustände nimmt der Abgleich VOR dem Datei-Listing: Eine
    /// Quelle ist dann entweder noch registriert oder ihre Datei ist beim Listing schon da.
    /// - Parameter readLiveSources: Lesefunktion; Vorgabe ist der Produktionsweg, Tests setzen
    ///   eine eigene (Lesefehler, Nebenläufigkeit).
    func reconcile(
        readLiveSources: (ModelContainer) async throws -> Set<UUID> = {
            try await LiveSourceIDsReader.read(modelContainer: $0)
        }
    ) async {
        // Nur der jüngste Abgleich wirkt (B-985): Ein älterer, der seine Quellen vor einem jüngeren las, ändert nach dem Lesen nichts.
        // Ein schon abgebrochener oder überholter Lauf zieht keine Nummer und verdrängt so keinen gültigen Abgleich.
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
        reconcileSequence &+= 1
        let sequence = reconcileSequence
        var candidates = Set(activeWork.keys)
        candidates.formUnion(memo.keys.map(\.sourceID))
        candidates.formUnion(await fileStore.sourceIDsOnDisk())
        let live: Set<UUID>
        do {
            live = try await readLiveSources(container)
        } catch {
            Log.catalogHero.info("catalog-hero-reconcile-skipped reason=read-failed")
            return
        }
        let dead = candidates.subtracting(live)
        guard !dead.isEmpty, sequence == reconcileSequence, !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
        epoch &+= 1
        for key in buildTask.keys where dead.contains(key.sourceID) {
            buildTask[key]?.cancel()
            buildTask[key] = nil
        }
        memo = memo.filter { !dead.contains($0.key.sourceID) }
        memoOrder.removeAll { dead.contains($0.sourceID) }
        lent = lent.filter { !dead.contains($0.key.sourceID) }
        await fileStore.reconcile(removing: dead, invalidateTickets: true, confirmingDead: { [container] dead in
            // Gegenprüfung im Dateispeicher: eine inzwischen wieder lebende Quelle behält ihre Dateien.
            guard let live = try? LiveSourceIDsReader.readNow(modelContainer: container) else { return [] }
            return dead.subtracting(live)
        })
    }

    /// Meldet einen laufenden `slides`-Aufruf an. Jeder Aufrufer zählt, auch ein Mitnutzer eines
    /// Single-Flight-Aufbaus; `endWork` gehört in ein `defer`, damit kein Rückgabeweg ihn stehen lässt.
    func beginWork(_ sourceID: UUID) {
        activeWork[sourceID, default: 0] += 1
    }

    func endWork(_ sourceID: UUID) {
        let count = (activeWork[sourceID] ?? 1) - 1
        activeWork[sourceID] = count > 0 ? count : nil
    }

    /// Merkt das Ergebnis im Arbeitsspeicher; die letzten `memoCapacity` Schlüssel bleiben.
    func store(_ slides: [CatalogHeroSlideModel], for key: MemoKey) {
        memo[key] = slides
        memoOrder.removeAll { $0 == key }
        memoOrder.append(key)
        while memoOrder.count > Self.memoCapacity {
            memo[memoOrder.removeFirst()] = nil
        }
    }

    /// **Ein Versuch, den Kopf zu liefern.** `nil` heißt: Der Startkontext wurde entwertet (Epoche
    /// verändert, Reset-Sperre zu); der Aufrufer setzt einmal neu an.
    ///
    /// **Die `await`-Punkte und was danach steht:** (1) `currentTicket`, (2) `makeInput` — danach
    /// `isCurrent`, dann `sourceExists`; (3) `existingAnswer`, (4) die Dateilesung samt Prüfung der
    /// Plätze gegen den Katalog (`lendableSlides`) — danach wieder `isCurrent`; (5) das zweite `existingAnswer` kehrt nur mit einer Antwort zurück, wenn es
    /// wartet, und suspendiert im `nil`-Fall nicht. Von der zweiten Prüfung bis zum Setzen von
    /// `buildTask` und `lent` folgt kein `await` mehr; was danach awaitet (`settle`), veröffentlicht
    /// über `remember`, das Epoche und Ticket selbst prüft.
    func attemptSlides(
        sourceID: UUID, kind: ChannelKind, hiddenGroupKeys: Set<HiddenGroupKey>,
        startGroupTitles: [String?]?, locks: ContentLockSnapshot = .off, titleMode: TitleListMode? = nil
    ) async -> [CatalogHeroSlideModel]? {
        // Solange ein Reset läuft, startet kein Aufbau und es wird kein Ticket ausgegeben.
        guard ResetGate.refuse() == nil else { return [] }
        let startEpoch = epoch
        let ticket = await fileStore.currentTicket()
        let input = await makeInput(
            sourceID: sourceID, kind: kind, hiddenGroupKeys: hiddenGroupKeys,
            startGroupTitles: startGroupTitles, ticket: ticket, locks: locks, titleMode: titleMode
        )
        guard isCurrent(startEpoch), belongsToCurrentCatalog(input.key) else { return nil }
        guard input.sourceExists else { return [] }
        if let answer = await existingAnswer(for: input.key) { return checked(answer, input.key) }
        let file = input.canPersist ? await readStored(fileStore, sourceID, kind) : nil
        let fileLevel = file.map { CatalogHeroCacheKey.staleness(stored: $0.key, current: input.key.persistent) }
        // Eine hart überholte Datei zeigt niemand; ihre Plätze werden nicht erst nachgelesen.
        let stored = if let file, fileLevel != .hard { await retitled(file) } else { file }
        let level = stored == nil ? nil : fileLevel
        let loan = await lendableSlides(stored, level: level, input: input)
        if let refusal = refusal(level: level, input: input, startEpoch: startEpoch) { return refusal.answer }
        if let answer = await existingAnswer(for: input.key) { return checked(answer, input.key) }

        let task = Task { [weak self] () -> BuildResult in
            guard let self else { return BuildResult(slides: [], isStale: true) }
            if level == .fresh, let stored { return self.restored(stored, for: input) }
            return await self.build(input)
        }
        buildTask[input.key] = task
        // **Die Nachbedingung, nicht nur die Vorbedingung**: `settle` liest
        // den ganzen Schlüssel nach dem Aufbau erneut (`recheck`) und merkt nur, wenn er gleich ist.
        let recheck: @MainActor @Sendable () async -> BuildInput = { [self] in
            await makeInput(
                sourceID: sourceID, kind: kind, hiddenGroupKeys: hiddenGroupKeys,
                startGroupTitles: startGroupTitles, ticket: ticket, locks: locks, titleMode: titleMode
            )
        }
        if let loan {
            renewInBackground(task, lending: loan, input: input, startEpoch: startEpoch, recheck: recheck)
            return checked(loan, input.key)
        }
        return checked(await settle(task, input: input, startEpoch: startEpoch, recheck: recheck), input.key)
    }

    /// `nil` (neu ansetzen), wenn die Antwort nicht mehr zum Katalog von jetzt gehört.
    private func checked(_ answer: [CatalogHeroSlideModel], _ key: MemoKey) -> [CatalogHeroSlideModel]? {
        belongsToCurrentCatalog(key) ? answer : nil
    }

    /// **Die gespeicherten Plätze, die sofort gezeigt werden dürfen**, während der Neubau läuft (`nil` =
    /// keine, der Aufrufer wartet auf den Bau). Weicht nur die Trendliste ab, gelten sie unverändert.
    /// Hat sich der Katalog oder die Kategorienwahl geändert (B-980), gilt jeder Platz nur, wenn er im
    /// Katalog **dieses Schlüssels** noch steht, erlaubt und nicht ausgeblendet ist. Lesefehler, Abbruch
    /// und ein Import zwischen Schlüssel und Prüfung heißen „keine“, nie „ungeprüft zeigen“.
    private func lendableSlides(
        _ stored: CatalogHeroCacheFile?, level: CatalogHeroStaleness?, input: BuildInput
    ) async -> [CatalogHeroSlideModel]? {
        guard let stored else { return nil }
        if level == .trendOnly { return stored.slides }
        guard level == .verifiable else { return nil }
        let key = input.key
        guard let rows = try? await readStoredRows(
            container, key, CatalogHeroStoredCheck.request(for: stored.slides), input.locks
        ), rows.generation == key.persistent.catalogGeneration else { return nil }
        let valid = CatalogHeroStoredCheck.stillValid(stored.slides, rows: rows) { input.isGroupHidden($0) }
        Log.catalogHero.info(
            """
            catalog-hero-verified kind=\(key.kind.rawValue, privacy: .public) \
            kept=\(valid.count, privacy: .public) of=\(stored.slides.count, privacy: .public)
            """
        )
        return valid.isEmpty ? nil : valid
    }

    /// Der Produktionsweg des Scans (`readRecentAdditions`). Dieser Store lebt auf dem Hauptakteur;
    /// direkt gerufen hielt der Scheiben-Scan am Apple TV den Hauptthread sekundenlang fest
    /// (`scanOffCallerExecutor`-Doku).
    nonisolated static func scanRecentAdditions(
        _ container: ModelContainer, _ scan: HeroRecentScan
    ) async throws -> RecentAdditionsRead {
        try await RecentAdditionsScanner.scanOffCallerExecutor(
            modelContainer: container,
            kind: scan.kind,
            sourceID: scan.sourceID,
            perLanguageLimit: CatalogHeroSelection.perLanguageCandidateLimit,
            languageCode: { CatalogHeroSelection.languageCode(forGroupTitle: $0) },
            includeGroup: scan.includeGroup,
            locks: scan.locks, titleMode: scan.titleMode
        )
    }

    /// Der Produktionsweg der Dateilesung (`readStored`).
    nonisolated static func storedFile(
        _ store: CatalogHeroFileStore, _ sourceID: UUID, _ kind: ChannelKind
    ) async -> CatalogHeroCacheFile? {
        await store.stored(sourceID: sourceID, kind: kind)
    }

    /// **Die eine Gültigkeitsprüfung des Startkontexts:** Epoche unverändert und Reset-Sperre offen.
    /// Steht unmittelbar nach den vorbereitenden Unterbrechungen und vor jedem Veröffentlichen.
    func isCurrent(_ startEpoch: Int) -> Bool {
        epoch == startEpoch && ResetGate.refuse() == nil
    }

    /// Warum ein Versuch nach seinen Lesungen endet: `nil` setzt neu an, `[]` gibt auf.
    private struct Refusal {
        let answer: [CatalogHeroSlideModel]?
    }

    /// **Die Prüfung an der Übernahme**, synchron nach der letzten Lesung: Startkontext, und ein
    /// abgebrochener Aufruf leiht nichts aus und startet keinen Neubau (B-980). Den Katalogstand prüft
    /// `belongsToCurrentCatalog` an jeder Rückgabe.
    private func refusal(level: CatalogHeroStaleness?, input: BuildInput, startEpoch: Int) -> Refusal? {
        // Ein schon erkannter Katalogwechsel setzt neu an, bevor Bau oder Erneuerung starten.
        guard isCurrent(startEpoch), belongsToCurrentCatalog(input.key) else { return Refusal(answer: nil) }
        return level == .verifiable && Task.isCancelled ? Refusal(answer: []) : nil
    }

    /// **Die eine Prüfung jeder Antwort** (B-980): Plätze gelten nur für den Katalog,
    /// gegen den ihr Schlüssel gelesen wurde. Ist der Sitzungszähler inzwischen gestiegen, setzt der
    /// Aufrufer neu an — gleich, ob die Antwort aus Datei, Leihgabe, Memo, laufendem oder neuem Bau
    /// stammt. Synchron an der Rückgabe, ohne `await` danach.
    func belongsToCurrentCatalog(_ key: MemoKey) -> Bool {
        key.catalogGeneration == DetailCatalogGeneration.shared.current(for: key.sourceID)
    }

    /// Die Plätze einer Datei mit exakt gleichem dauerhaftem Schlüssel (`fresh`).
    func restored(_ file: CatalogHeroCacheFile, for input: BuildInput) -> BuildResult {
        Log.catalogHero.info(
            """
            catalog-hero-restored kind=\(input.key.kind.rawValue, privacy: .public) \
            slides=\(file.slides.count, privacy: .public)
            """
        )
        return BuildResult(slides: file.slides, isStale: false, restored: true)
    }

    /// Was für diesen Schlüssel schon da ist: Memo, ausgeliehene Plätze oder ein laufender Aufbau,
    /// auf den gewartet wird. Ausgeliehene Plätze werden sofort geliefert — die Erneuerung läuft
    /// weiter, ohne dass noch jemand wartet.
    func existingAnswer(for key: MemoKey) async -> [CatalogHeroSlideModel]? {
        if let cached = memo[key] { return cached }
        if let lent = lent[key] { return lent.slides }
        // Mitwartende bekommen dasselbe geprüfte Ergebnis wie der Besitzer (`deliverable`).
        if let running = buildTask[key] {
            buildJoins += 1
            return await running.value.deliverable
        }
        return nil
    }

    /// Nach dem Aufbau: den eigenen Eintrag räumen (ein Abgleich oder Reset kann ihn schon ersetzt
    /// haben), die Nachprüfung lesen, merken und schreiben.
    func settle(
        _ task: Task<BuildResult, Never>, input: BuildInput, startEpoch: Int,
        recheck: @MainActor @Sendable () async -> BuildInput
    ) async -> [CatalogHeroSlideModel] {
        let result = await task.value
        if buildTask[input.key] == task { buildTask[input.key] = nil }
        let danach = await recheck()
        await remember(result, input: input, after: danach, startEpoch: startEpoch)
        return result.deliverable
    }

    /// **Still erneuern:** Die gespeicherten Plätze (`lendableSlides`) gehen sofort an
    /// den Aufrufer; der Aufbau für den aktuellen Schlüssel läuft hier weiter, nachdem `slides`
    /// längst zurückgekehrt ist. Das Ergebnis landet im Memo (und in der Datei) und erscheint beim
    /// nächsten Öffnen — nie in einer sichtbaren Ansicht.
    ///
    /// **Die Hintergrundarbeit ist selbst angemeldet** (`beginWork` vor der Rückkehr, `endWork` im
    /// `defer` der Task), unabhängig vom `defer` des kurzen Aufrufs. Sie endet auf jedem Weg: Erfolg,
    /// Verwerfen (Schlüssel, Quelle, Epoche, Ticket), Abbruch und Fehler — `settle` kehrt immer
    /// zurück. Ticket und Epoche stammen vom Start des Aufrufs.
    func renewInBackground(
        _ task: Task<BuildResult, Never>, lending slides: [CatalogHeroSlideModel], input: BuildInput,
        startEpoch: Int, recheck: @escaping @MainActor @Sendable () async -> BuildInput
    ) {
        let key = input.key
        beginWork(key.sourceID)
        lent[key] = LentSlides(slides: slides, task: task)
        Task { [weak self] in
            guard let self else { return }
            defer {
                // Nur die eigene Leihgabe: Ein Reset kann sie geräumt und ein neuer Aufruf sie
                // ersetzt haben.
                if lent[key]?.task == task { lent[key] = nil }
                endWork(key.sourceID)
            }
            _ = await settle(task, input: input, startEpoch: startEpoch, recheck: recheck)
        }
    }

    /// Schreibt nur einen frischen, gemerkten Bau. Ein leerer Kopf wird nie abgelegt; er entfernt die
    /// Datei davor (B-980), sonst liehe jeder Start ihre überholten Plätze erneut aus. Ein gescheiterter
    /// Scan kommt hier nicht an: Er gilt als `isStale` und wird weder gemerkt noch abgelegt.
    func persistIfBuilt(_ result: BuildResult, input: BuildInput) async {
        guard !result.restored, input.canPersist else { return }
        guard !result.slides.isEmpty else {
            return await fileStore.remove(sourceID: input.key.sourceID, kind: input.key.kind, ticket: input.ticket)
        }
        do {
            try await fileStore.write(
                slides: result.slides, key: input.key.persistent, ticket: input.ticket
            )
        } catch is CatalogHeroNotPersistable {
            // Ohne Adressinhalt: Der Kopf steht in der Sitzung weiter über das Memo.
            Log.catalogHero.info(
                "catalog-hero-not-persisted reason=address kind=\(input.key.kind.rawValue, privacy: .public)"
            )
        } catch is CatalogHeroTicketRevoked {
            Log.catalogHero.info(
                "catalog-hero-not-persisted reason=reset kind=\(input.key.kind.rawValue, privacy: .public)"
            )
        } catch is CatalogHeroSuperseded {
            Log.catalogHero.info(
                "catalog-hero-not-persisted reason=superseded kind=\(input.key.kind.rawValue, privacy: .public)"
            )
        } catch is ActivityQuiesced {
            Log.catalogHero.info(
                "catalog-hero-not-persisted reason=reset kind=\(input.key.kind.rawValue, privacy: .public)"
            )
        } catch {
            // Etwa voller Gerätespeicher: folgenlos, nur der nächste Start baut neu.
            Log.catalogHero.error(
                "catalog-hero-write-failed kind=\(input.key.kind.rawValue, privacy: .public)"
            )
        }
    }

    /// Liest ALLE veränderlichen Zutaten genau einmal und bündelt sie. Der Aufbau rührt danach
    /// keinen veränderlichen Zustand mehr an.
    func makeInput(
        sourceID: UUID, kind: ChannelKind, hiddenGroupKeys: Set<HiddenGroupKey>,
        startGroupTitles: [String?]?, ticket: CatalogHeroWriteTicket, locks: ContentLockSnapshot = .off,
        titleMode: TitleListMode? = nil
    ) async -> BuildInput {
        // B-980: Der Sitzungszähler VOR jeder Lesung. Ein Import, der während
        // der Lesungen umschwenkt, hinterlässt so einen Schlüssel, der zu keinem Zähler danach passt.
        let catalogCounter = DetailCatalogGeneration.shared.current(for: sourceID)
        let language = MetadataContentLanguage.current
        let list = await trending.cachedList()
        let policy = self.policy()
        let hasTMDB = hasTMDBKey()
        let durable = await durableState(sourceID: sourceID, kind: kind)
        return BuildInput(
            key: MemoKey(
                persistent: CatalogHeroCacheKey(
                    sourceID: sourceID,
                    kind: kind,
                    catalogGeneration: durable.generation,
                    derivationVersion: durable.derivationVersion,
                    trendFetchedAt: list?.fetchedAt,
                    contentLanguage: language.rawValue,
                    hiddenGroups: CatalogHeroCacheKey.hiddenGroups(
                        in: hiddenGroupKeys, sourceID: sourceID, kind: kind
                    ),
                    startGroups: CatalogHeroCacheKey.startGroups(from: startGroupTitles),
                    allowsArtwork: policy.allowsArtwork,
                    allowsInformation: policy.allowsInformation,
                    // Gehört zum v5-Dateivertrag (`CatalogHeroCacheKey.hasAPIKey`), wird aber nicht mehr
                    // belegt: der frühere TheTVDB-Schlüsselzustand ist entfernt (B-902 PR 8). Bleibt fest
                    // `false`, bis die Dateifassung bewusst gehoben wird.
                    hasAPIKey: false,
                    hasTMDBKey: hasTMDB,
                    lockFingerprint: locks.cacheFingerprint,
                    titleBundling: titleMode == nil ? nil : true
                ),
                catalogGeneration: catalogCounter,
                titleGate: titleMode?.gate.generation
            ),
            sourceExists: durable.sourceExists,
            ticket: ticket,
            list: list,
            policy: policy,
            hiddenGroupKeys: hiddenGroupKeys,
            canPersist: durable.canPersist,
            startGroupTitles: startGroupTitles,
            locks: locks,
            titleMode: titleMode
        )
    }

    nonisolated static func foldedGroupTitle(_ title: String?) -> String? {
        title.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Der dauerhafte Katalog-Stand, abseits des Hauptakteurs gelesen. `canPersist` ist falsch,
    /// wenn die Lesung scheiterte (`nil` hieße sonst „nie umgeschaltet") oder wenn die
    /// Serien-Nachpflege noch aussteht: Sie ändert Serien-Schlüssel und Verzeichnis unter
    /// derselben Generation, ein Serien-Kopf wäre währenddessen weder lesens- noch schreibenswert.
    /// Filme berührt die Nachpflege nicht — deren Ableitungsversion ist im Schlüssel fest `0`.
    func durableState(sourceID: UUID, kind: ChannelKind) async -> DurableKeyParts {
        guard let state = try? await readDurableState(container, sourceID, kind) else {
            // Nicht lesbar: im Zweifel keine Datei, aber auch kein Grund, den Kopf zu verweigern.
            return DurableKeyParts(generation: nil, derivationVersion: 0, canPersist: false, sourceExists: true)
        }
        guard kind == .series else {
            return DurableKeyParts(
                generation: state.generation, derivationVersion: 0, canPersist: true,
                sourceExists: state.sourceExists
            )
        }
        return DurableKeyParts(
            generation: state.generation, derivationVersion: state.derivationVersion,
            canPersist: state.derivationIsCurrent, sourceExists: state.sourceExists
        )
    }
}

/// **Ruhigstellung beim App-Reset** — dieselbe Schnittstelle wie `SeriesDirectoryHealCoordinator`
/// und `SourceSwitchCoordinator`. Die Schreibsperre selbst liegt im Dateispeicher
/// (`ResetGate`); hier geht es um laufende Aufbauten.
extension CatalogHeroStore {
    /// Der Speicher, den `AppResetController.makeParticipants` ruhigstellt. Von `AppBootstrapView`
    /// gesetzt; schwach, weil der Besitzer die Ansicht ist.
    static weak var registered: CatalogHeroStore?

    /// Bricht laufende Aufbauten ab, leert das Memo, zählt die Epoche hoch und macht alle
    /// Schreib-Tickets ungültig: Ein Aufbau, der vor dem Reset begann, merkt nichts mehr
    /// (Epoche) und schreibt nichts mehr (Ticket) — auch dann nicht, wenn sein Auftrag den
    /// Datei-Actor erst nach der Freigabe erreicht. Das Ungültigmachen ist zugleich die Barriere:
    /// Ein Schreiben, das schon läuft, ist fertig, bevor diese Methode zurückkehrt. Wartet
    /// **nicht** auf das Ende der Aufbauten (Netz, Plakate); das ist begrenzte Dateiarbeit.
    /// Danach arbeitet der Speicher ohne weiteres Zutun wieder: Neue Aufrufe holen neue Tickets.
    func cancelInFlightWork() async {
        epoch &+= 1
        for task in buildTask.values { task.cancel() }
        buildTask.removeAll()
        memo.removeAll()
        memoOrder.removeAll()
        lent.removeAll()
        await fileStore.invalidateTickets()
    }
}
