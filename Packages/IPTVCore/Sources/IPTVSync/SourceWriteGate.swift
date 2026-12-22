import Foundation

/// Serialisiert **jede Schreib-Mutation am Quell-Cache** je Quelle über den gesamten Prozess
/// (B-600 PR 2; auf den Kanal-Import ausgeweitet mit B-617).
///
/// **Der Name war früher `EPGImportGate`.** Das Tor hat nie nur den Programmführer bewacht — die
/// Quellen-Löschung lief von Anfang an darunter —, und seit B-617 auch die beiden
/// `replaceChannels`-Überladungen. Ein Name, der einen engeren Zuschnitt behauptet als der Code
/// hält, lädt den nächsten Schreibweg dazu ein, sich nicht zuständig zu fühlen.
///
/// **Warum das nötig ist.** Der Import-Controller entsteht pro Fenster (`@State` in `AppRootView`),
/// und iOS nutzt `WindowGroup` — auf dem iPad WÜRDEN damit zwei Controller mit je eigener Sperre
/// und je eigener Repository-Instanz existieren. **Vorsorglich, nicht heute erreichbar:**
/// Mehrfenster ist bewusst aus und bleibt aus (kein `UIApplicationSceneManifest`, `Design.md:21`,
/// Plan 2026-09-03 „Import-Reservierung" §0) — auf dem ausgelieferten Stand gibt es genau eine
/// Aufruf**stelle** UND genau eine **Instanz**. Dieses Tor bleibt trotzdem die letzte Linie:
/// `ImportFlowController.start` reserviert seit demselben Plan zusätzlich „höchstens ein Import je
/// Quelle" — sollte Mehrfenster je aktiviert werden oder ein künftiger Aufrufer diese Reservierung
/// umgehen, serialisiert dieses Tor die Schreibzugriffe trotzdem korrekt.
///
/// **Was ohne diese Sperre passiert.** Import 1 trifft die schon persistierten Staging-Zeilen von
/// Import 2 **zweimal** — beim Räumen verwaister Generationen zu Beginn und beim Nachlauf nach dem
/// Umschwenk („alles außer meiner Generation"). Import 2 schwenkt danach auf seine nun
/// unvollständige Generation um: Der Marker zeigt dauerhaft auf einen lückenhaften Programmführer.
/// Zwei gleichzeitige Importe beschädigten den Bestand auch **vorher** (B-617) — neu wäre nur die
/// Form: vorher sichtbar chaotisch, jetzt sauber aussehend und dauerhaft falsch. Das ist der
/// schlechtere Fehler.
///
/// **Warum ein Aktor und keine `Mutex`-Registry** (anders als `ImportActivityRegistry`): Dort wird
/// nur *gefragt*, ob etwas läuft — ein Set-Lookup in einer synchronen Funktion. Hier muss der zweite
/// Import **warten**, und Warten braucht Suspendierung.
///
/// **Warum Warten und nicht Überspringen:** Der zweite Import läuft danach vollständig durch. Das
/// ist verschwenderisch, aber korrekt und erspart einen Produktentscheid darüber, was ein
/// „übersprungener" Refresh dem Nutzer melden soll.
///
/// **Abbruch-Vertrag, in einem Satz:** Ein Abbruch VOR dem Betreten der kritischen Sektion wirkt
/// sofort — beim Eintritt, im Warten und im Wettlauf gegen die Weitergabe. Ein Abbruch DANACH wirkt
/// an der nächsten Batch-Grenze (B-612 PR 3): Der Schreiblauf hört auf, das Staging wird verworfen,
/// der bisherige Bestand bleibt vollständig sichtbar. Bis PR 3 verpuffte er dort — damals
/// absichtlich, weil ohne Staging ein Abbruch einen vollständigen Katalog durch einen Teilbestand
/// ersetzt hätte.
///
/// **Zuschnitt (Stand B-617):** Jede öffentliche Schreibmethode von `ChannelCacheRepository` nimmt
/// dieses Tor als erste Aktion — beide `replaceChannels`-Überladungen, beide `replaceProgrammes`,
/// `markRefreshed` und `removeAll`. Die Abdeckung hängt nicht an Aufrufer-Disziplin, sondern wird
/// in `SourceWriteGateCoverageTests` je Methode belegt.
///
/// **Nicht reentrant** — und das ist eine Zusage an die getorten Methoden, nicht an das Tor: Keine
/// von ihnen darf eine andere getorte Methode aufrufen, sonst wartete sie auf sich selbst. Für den
/// Kanal-Pfad ist das nachgeprüft (die internen Helfer `withCatalogGenerationSwap`,
/// `insertChannels`, `replaceChannelGroups`, `replaceSeriesDirectory` und
/// `normalizeLegacyProgrammeIDs` sind alle ungetort).
actor SourceWriteGate {
    static let shared = SourceWriteGate(tracksCatalogRevision: true)

    /// **Ein ZWEITES Tor für die synchronisierten Nutzerdaten** (B-731) — Favoriten,
    /// Weiterschauen-Fortschritte und Ausblende-Regeln gegen die Löschsequenz derselben Quelle.
    ///
    /// **Warum nicht `shared`.** Das Katalog-Tor hält eine Quelle für die Dauer eines ganzen
    /// Imports — Minuten. Ein Favoriten-Tipp oder ein Fortschritts-Tick dahinter zu stellen, hieße
    /// eine Sekundenarbeit hinter eine Minutenarbeit zu hängen: aus einem seltenen verwaisten
    /// Datensatz würde eine regelmäßig hängende Bedienung. Das wäre der schlechtere Fehler.
    ///
    /// **Warum die Trennung trägt.** Die beiden Tore bewachen disjunkte Tabellen: `shared` den
    /// lokalen Katalog-Cache, dieses hier die drei synchronisierten Kindtypen. Kein Schreibweg
    /// fasst beide an, und die Quellen-Löschung nimmt sie NACHEINANDER (erst dieses Tor für die
    /// Kindzeilen und die Quelle, danach `shared` für den Cache-Nachlauf) — also nie verschränkt.
    static let syncedUserData = SourceWriteGate()

    /// **Das Lebenszyklus-Tor je Quelle** (B-906 PR A, Plan 9b): das **äußerste** Tor, nur vom
    /// `SourceMutationFunnel` genommen. Es serialisiert Anlegen, Ändern, Löschen und Ersetzen derselben
    /// Quelle über Zeile **und** Secret **und** Cache. Reihenfolge: `sourceLifecycle` → `syncedUserData`
    /// → `shared`; außer dem Trichter nehmen es nur die EPG-Übernahme und der Apple-TV-Nachzug (B-905 PR 4),
    /// beide als äußerstes Tor (Übernahme: danach `syncedUserData` der Playlist; Nachzug: danach `shared` der
    /// externen Quelle) — es gibt also keine umgekehrte Reihenfolge.
    static let sourceLifecycle = SourceWriteGate()

    /// Wie der Aufräum-Hop nach einem Abbruch eingeplant wird — die einzige nichtdeterministische
    /// Komponente dieses Tors und deshalb die Naht, an der Tests das Rennen um den Aufräum-Hop aufreißen.
    typealias CleanupScheduler = @Sendable (@escaping @Sendable () async -> Void) -> Void

    /// Produktiv immer ein neuer Task. `nonisolated let`, weil der Abbruch-Handler aktor-fremd läuft.
    private nonisolated let scheduleCleanup: CleanupScheduler

    /// Nur das Katalog-Tor (`shared`) zählt die Katalog-Revision (`CatalogRevision`).
    private nonisolated let tracksCatalogRevision: Bool

    init(
        scheduleCleanup: @escaping CleanupScheduler = { work in Task { await work() } },
        tracksCatalogRevision: Bool = false
    ) {
        self.scheduleCleanup = scheduleCleanup
        self.tracksCatalogRevision = tracksCatalogRevision
    }

    private var busy: Set<UUID> = []

    /// Warteschlange je Quelle, in Ankunftsreihenfolge. Die mitgeführte Kennung erlaubt es, einen
    /// abgebrochenen Wartenden gezielt herauszunehmen, ohne die Reihenfolge der übrigen zu störeng.
    private var waiting: [UUID: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)]] = [:]

    /// Führt `work` exklusiv für diese Quelle aus. Die Freigabe passiert auf **jedem** Ausgang —
    /// Erfolg, Fehler und Abbruch —, sonst blockierte eine Quelle für den Rest der Sitzung.
    ///
    /// **Geerbte Isolation des Aufrufers** (`isolation: isolated … = #isolation`): `work` überschreitet
    /// damit nie eine Aktor-Grenze, sondern läuft dort, wo es geschrieben steht. Ohne diesen Parameter
    /// lehnt Swift 6 den Aufruf aus einem Aktor heraus zu Recht ab — der Closure fasst dessen
    /// isolierten Zustand an (den `ModelContext` des Repositories) und wäre als gesendeter Wert ein
    /// Datenrennen. Dieses Tor verwaltet ausschließlich die Reihenfolge, nie die Arbeit selbst.
    ///
    /// **Warum `static` und nicht eine Methode am Aktor:** Eine Instanzmethode mit `isolated`-Parameter
    /// ist in Swift nicht erlaubt (sie hätte zwei Isolationen — `self` und den Parameter). Die
    /// statische Form hat kein isoliertes `self` und darf die Isolation des Aufrufers übernehmen; das
    /// Tor kommt als Parameter, Standard ist der Prozess-Singleton.
    ///
    /// **Katalog-Revision:** Am Katalog-Tor erhöht jeder Zugang die Revision der Quelle beim Beginn und beim Ende, auf jedem
    /// Ausgang (`CatalogRevision`). Wer das Tor nur per Sofortversuch nimmt (`withCatalogBracketIfFree`), zählt nicht.
    static func withExclusiveAccess<T>(
        sourceID: UUID,
        on gate: SourceWriteGate = .shared,
        isolation: isolated (any Actor)? = #isolation,
        _ work: () async throws -> T
    ) async throws -> T {
        try await gate.acquire(sourceID: sourceID)
        let counted = gate.tracksCatalogRevision
        if counted { CatalogRevision.shared.bump(sourceID: sourceID) }
        do {
            let value = try await work()
            if counted { CatalogRevision.shared.bump(sourceID: sourceID) }
            await gate.release(sourceID: sourceID)
            return value
        } catch {
            if counted { CatalogRevision.shared.bump(sourceID: sourceID) }
            await gate.release(sourceID: sourceID)
            throw error
        }
    }

    /// **Die Katalog-Schreibklammer als Sofortversuch** (B-908, Plan §31.2 „Stempel-Schreiber“): Katalog-Tor der Quelle plus
    /// Tabellen-Tor **geteilt**, **ohne je zu warten**. `nil` heißt: besetzt (ein Katalogschreiber der Quelle läuft, oder ein
    /// exklusiver Tabellen-Scan ist aktiv oder vorgemerkt); `work` ist dann nicht gelaufen. Ein besetztes Tor mit Wartenden
    /// lehnt ab, es gibt kein Vordrängeln (`release` vererbt den Platz an den ersten Wartenden, `busy` bleibt gesetzt).
    ///
    /// **Die Regel für Titelfelder** (Stempel-Schreiber, `TitleStamping` und der Abspiel-Stempel): Titelfelder einer
    /// synchronisierten Zeile schreibt nur, wer das Nutzerdaten-Tor der Quelle hält **und** diese Klammer per Sofortversuch
    /// bekommen hat. In der Klammer läuft alles synchron (Beleg lesen oder die Revision eines vorher gelesenen Belegs
    /// bestätigen, zuweisen, speichern). Besetzt heißt: kein Stempel.
    ///
    /// **Zählt nicht** (`CatalogRevision`): Der Halter schreibt Nutzerzeilen, keinen Katalog; in der Klammer kann zudem kein
    /// Katalogschreiber laufen, ein Vergleich der Revision ist dort also atomar mit dem Speichern. **Kein Abbruch-Check**
    /// zwischen Erwerb und Freigabe; die Freigabe läuft auf jedem Ausgang (Rückgabe und Wurf). `work` ist synchron: Die
    /// einzigen `await` sind Sprünge auf den Tor-Aktor, die Haltezeit ist eigene Arbeit.
    ///
    /// **Reihenfolge:** Wer von außen kommt, hält höchstens `syncedUserData` (davor `sourceLifecycle`); beide Tore hier
    /// werden nie gewartet, die Klammer kann also in keinem Wartekreis stehen.
    static func withCatalogBracketIfFree<T>(
        sourceID: UUID,
        on gate: SourceWriteGate = .shared,
        tables: CacheTableMutationGate = .shared,
        isolation: isolated (any Actor)? = #isolation,
        _ work: () throws -> T
    ) async throws -> T? {
        guard await gate.tryAcquire(sourceID: sourceID) else { return nil }
        do {
            let value = try tables.tryWithSharedAccess(work)
            await gate.release(sourceID: sourceID)
            return value
        } catch {
            await gate.release(sourceID: sourceID)
            throw error
        }
    }

    /// Sofortversuch: nimmt die Quelle nur, wenn weder ein Halter noch ein Wartender da ist (ein Wartender setzt `busy` voraus).
    private func tryAcquire(sourceID: UUID) -> Bool {
        busy.insert(sourceID).inserted
    }

    private func acquire(sourceID: UUID) async throws {
        try Task.checkCancellation()
        guard busy.contains(sourceID) else {
            busy.insert(sourceID)
            return
        }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting[sourceID, default: []].append((waiterID, continuation))
            }
        } onCancel: {
            // Eigener Task, weil der Abbruch-Handler synchron und aktor-fremd läuft. Ein wartender
            // Aufrufer, dessen Task abbricht, muss aus der Schlange verschwinden — sonst bliebe seine
            // Continuation für immer offen (Leck) und die Freigabe des Vorgängers ginge an ihn.
            scheduleCleanup { await self.removeWaiter(waiterID, sourceID: sourceID) }
        }
        // Rennen zwischen Abbruch und Weitergabe: Der Aufräum-Hop oben muss erst
        // auf den Aktor. Läuft `release` vorher, wird ein bereits abgebrochener Wartender NORMAL
        // fortgesetzt — `withTaskCancellationHandler` prüft nach erfolgreichem Body nichts nach. Ohne
        // diese Stelle liefe ein abgebrochener Refresh unnötig weit: Seit B-612 PR 3 hält der
        // Schreibpfad zwar an der nächsten Batch-Grenze an, aber hier gar nicht erst einzutreten ist
        // billiger — und beim Warten auf ein besetztes Tor gibt es noch keine Batch-Grenze.
        //
        // Freigeben VOR dem Werfen ist zwingend: Wer normal aus dem Warten zurückkehrt, hält das Tor
        // schon (siehe `release` — der Platz wird direkt vererbt, `busy` bleibt gesetzt). Ein bloßes
        // `checkCancellation` verklemmte die Quelle für den Rest der Sitzung. Ein verspätetes
        // `removeWaiter` ist danach ein No-op, weil dieser Eintrag längst ausgereiht ist.
        if Task.isCancelled {
            release(sourceID: sourceID)
            throw CancellationError()
        }
    }

    private func removeWaiter(_ waiterID: UUID, sourceID: UUID) {
        guard let index = waiting[sourceID]?.firstIndex(where: { $0.id == waiterID }) else { return }
        let waiter = waiting[sourceID]?.remove(at: index)
        if waiting[sourceID]?.isEmpty == true { waiting[sourceID] = nil }
        waiter?.continuation.resume(throwing: CancellationError())
    }

    /// Gibt die Quelle frei — der nächste Wartende erbt den Platz **direkt**, ohne `busy`
    /// zwischenzeitlich zu leeren. Sonst könnte ein frisch eintreffender Dritter sich vordrängeln.
    private func release(sourceID: UUID) {
        guard var queue = waiting[sourceID], !queue.isEmpty else {
            busy.remove(sourceID)
            return
        }
        let next = queue.removeFirst()
        waiting[sourceID] = queue.isEmpty ? nil : queue
        next.continuation.resume()
    }

    /// Nur für Tests: Läuft für diese Quelle gerade etwas, und wie viele warten?
    func state(sourceID: UUID) -> (isBusy: Bool, waiting: Int) {
        (busy.contains(sourceID), waiting[sourceID]?.count ?? 0)
    }
}

/// Modulübergreifender Sofortversuch auf die Katalog-Schreibklammer (`SourceWriteGate.shared` +
/// `CacheTableMutationGate.shared`) für Jugendschutz-geschützte Schreibwege außerhalb von `IPTVSync`
/// (z. B. `DownloadRegistry`, B-933). Wartet nie; `nil` heißt besetzt.
public enum CatalogLockBracket {
    public static func withBracketIfFree<T>(
        sourceID: UUID,
        isolation: isolated (any Actor)? = #isolation,
        _ work: () throws -> T
    ) async throws -> T? {
        try await SourceWriteGate.withCatalogBracketIfFree(
            sourceID: sourceID, isolation: isolation, work
        )
    }
}
