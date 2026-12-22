import Foundation
import OSLog
import SwiftData
import IPTVEPG
import IPTVModels

/// Liest Now/Next für einen Kanal aus dem lokalen EPG-Cache. @ModelActor (Muster
/// `ChannelCacheRepository`) — die UI ruft on-demand pro sichtbarer Zeile auf, nie das ganze EPG.
@ModelActor
public actor ProgrammeStore {
    /// Öffentlicher Konstruktor für Clients außerhalb des Moduls (Muster `SourceRepository`/
    /// `ChannelCacheRepository`): die Sichtbarkeit des von `@ModelActor` synthetisierten
    /// `init(modelContainer:)` variiert zwischen Toolchain-Ständen — auf der aktuellen Beta ist
    /// er public, auf anderen modul-intern. Die Factory ist auf allen Ständen stabil.
    public static func make(modelContainer: ModelContainer) -> ProgrammeStore {
        ProgrammeStore(modelContainer: modelContainer)
    }

    /// Erzeugt den EPG-Actor außerhalb des UI-Executors. Die Senderlisten verwenden diese
    /// Variante, damit Now/Next-Abfragen die Navigation nicht blockieren (B-547).
    public static func makeBackground(modelContainer: ModelContainer) async -> ProgrammeStore {
        await Task.detached(priority: .utility) {
            ProgrammeStore(modelContainer: modelContainer)
        }.value
    }

    // MARK: - Lesereihenfolge (B-905 PR 3)

    /// Freigabeschalter der Lesereihenfolge. In der App immer `EPGSourcesReleaseGate`; nur Tests
    /// schalten ihn um (`setReadScopeGateForTesting`). Geschlossen liest jede API wie heute nur den
    /// eigenen Bestand.
    var readScopeGateIsOpen = EPGSourcesReleaseGate.isOfferedInThisBuild
    /// Kennungslisten benutzen (B-905 Stufe 2). In der App immer `true`; nur Tests erzwingen mit
    /// `setChannelListsEnabledForTesting(false)` den Weg ohne Liste. **Bewusst nur ein Schalter:** Der
    /// Aktor hält keine Liste über einen Leseversuch hinaus (Plan §21.5 L3) — die geladenen Listen leben
    /// im Seitenzustand des Versuchs.
    var channelListsEnabled = true
    /// **Abfragezähler der Lesungen** (Plan §4.6): jede Abfrage einer Lese-API samt Schnappschuss.
    /// Nicht mitgezählt wird die einmalige B-599-Diagnose je Instanz. Nur für Tests und Messungen.
    var readQueryCount = 0
    /// Versuche der konsistenten Lesung über die Lesefassung (eine Wiederholung zählt zwei).
    var readAttemptCount = 0
    /// Testnaht zwischen Lesung und Nachprüfung (`setAfterScopedReadForTesting`); in der App `nil`.
    var afterScopedReadForTesting: (@Sendable () throws -> Void)?
    /// Testnaht **innerhalb einer Seite**, nach der Auflösung jedes Senders von `nowNextBatch` und
    /// jeder Spur des Rasters (`setBetweenPageLookupsForTesting`); in der App `nil`.
    var betweenPageLookupsForTesting: (@Sendable () throws -> Void)?

    /// **„Hat Daten" (E2, Plan §4.3):** Ein Bestand hat für einen Sender Daten, wenn etwas läuft oder
    /// die nächste Sendung innerhalb dieses Abstands beginnt. Sonst wird der nächste Bestand gefragt.
    static let hasDataHorizon: TimeInterval = 24 * 60 * 60

    // MARK: - Jetzt/Gleich

    /// Kleine, index-gestützte Punktabfrage: nur kommende/laufende Sendungen des Kanals
    /// (`stop > at`), nach `start` sortiert, eng limitiert — nie das ganze EPG in den Speicher.
    /// Der Quellen-Filter steht IM Prädikat (nicht dahinter): teilen sich mehrere Quellen dieselbe
    /// tvgID, könnten die ersten 8 Zeilen sonst komplett von einer fremden Quelle stammen und die
    /// angefragte ginge trotz vorhandener EPG-Daten leer aus. Alt-Zeilen
    /// (`sourceID == nil`, Bestand vor Einführung des Felds) zählen weiterhin für jede Quelle.
    /// `channelName` (B-707): der Sendername, als **letzter** Rückfall.
    ///
    /// Er greift, wenn die Kennung nichts findet — und ausdrücklich auch, wenn der Sender gar keine
    /// trägt (Nutzerentscheid 2026-08-11; bei einer der Testquellen ist das die Mehrheit der
    /// Sender, und dort liegt der größte Teil des Gewinns). `nil` schaltet ihn ab.
    /// `channelNames` trägt die Rückfall-Namen **in der Reihenfolge ihres Vorrangs** (B-707):
    /// erst der Programmführer-Name der Playlist (`tvg-name`), dann der Anzeigename. Jeder wird
    /// buchstabengenau verglichen; der erste, der etwas findet, gewinnt.
    ///
    /// **Der EINZIGE öffentliche Einstieg ist der über den ganzen `ChannelLookup`** (B-893 PR 2):
    /// Er trägt den EPG-Zeitversatz mit, und ein Aufrufer, der nur Kennung und Namen übergäbe,
    /// könnte ihn nicht vergessen, sondern gar nicht erst weglassen. Gefragt wird bei „jetzt minus
    /// Versatz", die Ergebnisse kommen um den Versatz verschoben zurück.
    ///
    /// **`includingDescription` (B-890):** Standard aus — die Senderlisten lesen weiter nur Titel
    /// und Zeiten. Nur der Live-Player fordert die Beschreibung an. Sie wird erst NACH der Auswahl
    /// und nur für die gewählten Sendungen aus den Zeilen übernommen.
    ///
    /// **Lesereihenfolge (B-905):** Gelesen wird über `nowNextRead` — der Rückgabewert hier ist
    /// dessen Ergebnis ohne Lesefassung.
    public func nowNext(
        lookup: ChannelLookup, sourceID: UUID, at: Date, includingDescription: Bool = false
    ) throws -> NowNext {
        try nowNextRead(
            lookup: lookup, sourceID: sourceID, at: at, includingDescription: includingDescription
        ).nowNext
    }

    /// **Jetzt/Gleich samt Lesefassung** (B-905, Plan §4.3): Die Bestände der Lesereihenfolge werden
    /// der Reihe nach befragt, je Bestand mit der unveränderten Kette aus `firstHit`. Es gewinnt der
    /// erste Bestand, der „Daten hat" (E2, `hasDataHorizon`). Hat keiner Daten in diesem Sinn, gilt
    /// der erste Bestand mit irgendeinem Treffer — bei einem einzigen Bestand also genau das heutige
    /// Ergebnis.
    public func nowNextRead(
        lookup: ChannelLookup, sourceID: UUID, at: Date, includingDescription: Bool = false
    ) throws -> ProgrammeNowNextRead {
        try nowNextRead(
            tvgID: lookup.queryTVGID ?? "", channelNames: lookup.channelNames,
            sourceID: sourceID, at: at,
            options: ReadOptions(shiftSeconds: lookup.shiftSeconds, includingDescription: includingDescription)
        )
    }

    /// **Nur der eigene Bestand, immer über den heutigen Pfad** — für das Archiv-Angebot (Plan §4.3,
    /// §13: Das Archiv ändert sich durch externe Quellen nicht). Unabhängig von Freigabeschalter und
    /// Tabelle §4.4: Das Archiv gehört zum Anbieter, nicht zu einer EPG-Quelle.
    public func ownStoreNowNext(lookup: ChannelLookup, sourceID: UUID, at: Date) throws -> NowNext {
        let tvgID = lookup.queryTVGID ?? ""
        let options = ReadOptions(shiftSeconds: lookup.shiftSeconds)
        guard logLookupDiagnostics(tvgID: tvgID, channelNames: lookup.channelNames, sourceID: sourceID, at: at)
        else { return NowNext(now: nil, next: nil) }
        return try ProgrammeFetch.readConsistently(sourceID: sourceID, in: modelContext) { generation in
            let own = EPGReadStore(storeID: sourceID, access: .ownLegacy(generation: generation))
            return try storeNowNext(
                tvgID: tvgID, channelNames: lookup.channelNames, store: own, at: at, options: options
            ) ?? NowNext(now: nil, next: nil)
        }
    }

    /// Die zwei Stellschrauben einer Lesung, gebündelt (Parameteranzahl): EPG-Zeitversatz (B-893)
    /// und ob die Beschreibung mitgelesen wird (B-890).
    struct ReadOptions {
        var shiftSeconds = 0
        var includingDescription = false
        /// Seitenzustand der Lesung (`nil`: wie `release/2.0`, nur ein Bestand oder Archiv) und die
        /// Vorprobe des gerade aufgelösten Senders für den aktuellen Bestand.
        var page: ReadPageState?
        var probe: SenderProbe?
    }

    /// Die Auflösung ohne Versatz — nur für die Tests der Zuordnung (intern, Versatz 0).
    func nowNext(
        tvgID: String, channelNames: [String] = [], sourceID: UUID, at: Date,
        includingDescription: Bool = false
    ) throws -> NowNext {
        try nowNextRead(
            tvgID: tvgID, channelNames: channelNames, sourceID: sourceID, at: at,
            options: ReadOptions(includingDescription: includingDescription)
        ).nowNext
    }

    private func nowNextRead(
        tvgID: String, channelNames: [String], sourceID: UUID, at: Date, options: ReadOptions
    ) throws -> ProgrammeNowNextRead {
        guard logLookupDiagnostics(tvgID: tvgID, channelNames: channelNames, sourceID: sourceID, at: at) else {
            // Nichts zu fragen: Das Ergebnis hängt an keiner Fassung.
            return ProgrammeNowNextRead(nowNext: NowNext(now: nil, next: nil), version: nil)
        }
        // Nachprüfung um den GESAMTEN Aufruf — inklusive der Fallbacks
        // und aller Bestände, damit ein Umschwenk zwischen den Abfragen kein Misch-Ergebnis liefert.
        let read = try readScoped(playlist: sourceID) { snapshot in
            // Der Seitenzustand entsteht je Leseversuch neu (Plan §4.3, Leseweg Nr. 5). Einzellesung:
            // ohne Kennungslisten (B-905 PR 3b, Messung) — eine Listenladung je Bestand und Sender
            // kostete mehr, als sie sparte; es bleibt die Vorprobe aus PR 3.
            var pageOptions = options
            pageOptions.page = ReadPageState(snapshot: snapshot, channelNames: channelNames, usesChannelLists: false)
            return try resolveNowNext(
                tvgID: tvgID, channelNames: channelNames, stores: snapshot.version.stores, at: at,
                options: pageOptions
            )
        }
        return ProgrammeNowNextRead(nowNext: read.result, version: read.snapshot.version)
    }

    /// **Die eine Auflösung eines Senders über die Bestände** (Plan §4.3): Einzel- und Seitenlesung
    /// (`nowNextBatch`) rufen genau diese Schleife. Bestände der Reihe nach, je Bestand die Kette aus
    /// `firstHit`; es gewinnt der erste Bestand mit „Daten" (E2), sonst der erste mit irgendeinem
    /// Treffer. Der eigene Bestand wird immer ohne Vorprobe gefragt; jeder zusätzliche nach der
    /// Vorprobe (nur bei mehr als einem Bestand).
    /// `options.page` ist der Seitenzustand der Lesung; die Vorprobe entsteht hier je Sender.
    func resolveNowNext(
        tvgID: String, channelNames: [String], stores: [EPGReadStore], at: Date, options: ReadOptions
    ) throws -> NowNext {
        let storedNow = at.addingTimeInterval(-TimeInterval(options.shiftSeconds))
        let probe = options.page?.isMultiStore == true ? SenderProbe(boundary: storedNow) : nil
        var fallback: NowNext?
        for store in stores {
            var storeOptions = options
            storeOptions.probe = store.isAdditional ? probe : nil
            guard let hit = try storeNowNext(
                tvgID: tvgID, channelNames: channelNames, store: store, at: at, options: storeOptions
            ) else { continue }
            if Self.hasData(hit, at: at) { return hit }
            if fallback == nil { fallback = hit }
        }
        return fallback ?? NowNext(now: nil, next: nil)
    }

    /// Protokolliert die B-599-Diagnose und sagt, ob es überhaupt etwas zu fragen gibt.
    func logLookupDiagnostics(tvgID: String, channelNames: [String], sourceID: UUID, at: Date) -> Bool {
        let canonicalID = EPGChannelID.normalized(tvgID)
        if canonicalID == nil, channelNames.isEmpty {
            logDiagnosticsOnce(tvgID: nil, sourceID: sourceID, at: at)
            return false
        }
        logDiagnosticsOnce(tvgID: canonicalID, sourceID: sourceID, at: at)
        return true
    }

    /// E2 in angezeigter Zeit: Läuft etwas, oder beginnt die nächste Sendung binnen `hasDataHorizon`?
    static func hasData(_ result: NowNext, at: Date) -> Bool {
        if result.now != nil { return true }
        guard let next = result.next else { return false }
        return next.start < at.addingTimeInterval(hasDataHorizon)
    }

    /// Jetzt/Gleich eines einzelnen Bestands über die unveränderte Kette — `nil` ohne Treffer.
    private func storeNowNext(
        tvgID: String, channelNames: [String], store: EPGReadStore, at: Date, options: ReadOptions
    ) throws -> NowNext? {
        let chain = options.page.map { ChainState(page: $0, probe: options.probe) }
        return try firstHit(tvgID: tvgID, channelNames: channelNames, store: store, chain: chain) { id -> NowNext? in
            let result = try fetchNowNext(tvgID: id, store: store, at: at, options: options)
            return result.now != nil || result.next != nil ? result : nil
        }?.payload
    }

    /// **Die gemeinsame Auflösung „Lookup → wirksame Kennung"** (B-878) — für Now/Next
    /// UND die Rasterabfrage. Zwei getrennte Zuordnungsregeln würden Liste und Raster für
    /// denselben Sender verschiedene Programme zeigen lassen.
    ///
    /// Reihenfolge (B-707): kanonische Kennung → Rohkennung (Alt-Caches behalten sie bis zum
    /// nächsten gelungenen Import, rein lesend) → Namen in Vorrangreihenfolge. Eine Kennung, die
    /// trifft, ist die Aussage des Anbieters selbst und schlägt jede Namensgleichheit. `attempt`
    /// liefert `nil`, wenn die Kennung nichts Brauchbares ergibt; der erste Treffer gewinnt.
    ///
    /// Gilt je Bestand (B-905): Die Namenstabelle wird in genau diesem Bestand und seiner Generation
    /// gefragt. Aufrufe müssen innerhalb einer konsistenten Lesung stehen (`store` stammt von dort).
    ///
    /// **Seitenzustand und Vorprobe (Plan §4.3 Nr. 4 und 5):** Mit `chain.probe` wird vor jeder versuchten
    /// Kennung gefragt, ob es überhaupt eine Zeile mit Ende nach der Grenze gibt; bei „nein" entfällt
    /// die Abfrage dieses Versuchs. Mit aktiver `chain.page` kommen die Kennungen der Rückfallnamen aus der
    /// Namenstabelle des Bestands (eine Abfrage je Bestand und Seite) statt aus einer Abfrage je Name.
    /// Ohne beides ist es wörtlich der Weg von `release/2.0`.
    ///
    /// **Kennungsliste (B-905 Stufe 2, Plan §21.5 L1, L5, L6):** Ist der Bestand zusätzlich (streng
    /// gelesen) und hat er laut Schnappschuss eine gültige Liste, entscheidet die Liste mit derselben
    /// Grenze wie die Vorprobe (`probe.boundary`) — eine Vorprobe gibt es für diesen Bestand dann nicht.
    /// Ihr „nein" ist bewiesen, ihr „ja" führt zur unveränderten Punktabfrage. Der eigene Bestand nutzt
    /// die Liste nie, auch nicht in Phase 2 des Rasters. Ohne `chain.probe` (ein Bestand, eigener
    /// Bestand in Phase 1) wird die Listentabelle nie gelesen (L7).
    func firstHit<Payload>(
        tvgID: String, channelNames: [String], store: EPGReadStore, chain: ChainState? = nil,
        attempt: (String) throws -> Payload?
    ) throws -> (id: String, payload: Payload)? {
        /// Ein Versuch mit einer Kennung, nach Kennungsliste oder Vorprobe.
        func tried(_ id: String) throws -> Payload? {
            if let chain, let probe = chain.probe {
                if store.isAdditional, let list = try channelList(of: store, page: chain.page) {
                    if !list.mayHaveRows(id, after: probe.boundary) { return nil }
                } else if try !probeFindsRows(for: id, probe: probe) {
                    return nil
                }
            }
            return try attempt(id)
        }
        let canonicalID = EPGChannelID.normalized(tvgID)
        if let canonicalID {
            if let payload = try tried(canonicalID) { return (canonicalID, payload) }
            if tvgID != canonicalID, let payload = try tried(tvgID) { return (tvgID, payload) }
        }
        for name in channelNames {
            let aufgeloest: String?
            if let page = chain?.page, page.isMultiStore {
                guard let key = CachedEPGChannelName.canonical(name) else { continue }
                aufgeloest = try nameTable(of: store, page: page)[key]
            } else {
                readQueryCount += 1
                aufgeloest = try ProgrammeFetch.channelTvgID(
                    forChannelName: name, sourceID: store.storeID,
                    activeGeneration: store.generation, in: modelContext
                )
            }
            guard let aufgeloest, aufgeloest != canonicalID else { continue }
            if let payload = try tried(aufgeloest) { return (aufgeloest, payload) }
        }
        return nil
    }

    /// B-599-Diagnose (M5): Einmal je Store-Instanz drei Zählungen, die den Lesefall aufschlüsseln
    /// — Treffer mit vollem Prädikat, Zeilen für diesen Sender **ohne** die Endzeit-Bedingung, und
    /// Gesamtzeilen der Quelle. Damit ist unterscheidbar, ob nichts gespeichert wurde, ob die
    /// Zuordnung nicht trifft oder ob alle Zeilen zeitlich hinten liegen.
    ///
    /// Der Merker hängt an der **Instanz**, nicht global: Seine Lebensdauer ist genau die des
    /// Stores, den er beschreibt. Ein statischer Merker würde nach dem ersten Screen für den Rest
    /// der Sitzung schweigen.
    ///
    /// **Bewusst OHNE Gesamtzahl der Quelle:** `CachedProgramme` indiziert nur
    /// `channelTvgID` und `(channelTvgID, stop)`. Eine Zählung allein über `sourceID` wäre ein
    /// voller Tabellenscan — bei sechsstelligem Bestand also eine spürbare Verzögerung VOR der
    /// sichtbaren Abfrage, und das bei jedem neu erzeugten Store. Dieselbe Aussage ergibt sich aus
    /// der Zusammenschau mit der `epg-import written=`-Zeile desselben Mitschnitts; einen Index
    /// nachzurüsten wäre für eine Messung eine unverhältnismäßige Schemaänderung.
    ///
    /// **ADR 0002:** Die Senderkennung erscheint nur als gekürzter Hash — vergleichbar mit den
    /// Import-Zeilen, aber nicht rückrechenbar.
    private var didLogDiagnostics = false

    private func logDiagnosticsOnce(tvgID: String?, sourceID: UUID, at date: Date) {
        guard !didLogDiagnostics else { return }
        didLogDiagnostics = true

        // B-600: Auch die Diagnose zählt nur die SICHTBARE Generation — sonst meldete sie Zeilen,
        // die die Oberfläche gar nicht zeigt, und würde damit in die Irre führen.
        // `try?` bleibt hier bewusst: Diese Zeile ist best-effort, ihr Fehlschlag kostet nur die
        // Aussagekraft eines Log-Eintrags (auf dem Korrektheitspfad wirft die
        // Marker-Lesung jetzt).
        let generation = try? ProgrammeFetch.activeGeneration(sourceID: sourceID, in: modelContext)
        let activeGeneration = generation ?? nil
        let matching = tvgID.flatMap { id in
            try? modelContext.fetchCount(
                ProgrammeFetch.count(
                    tvgID: id, sourceID: sourceID, activeGeneration: activeGeneration, after: date
                )
            )
        }
        let ignoringTime = tvgID.flatMap { id in
            try? modelContext.fetchCount(
                ProgrammeFetch.count(
                    tvgID: id, sourceID: sourceID, activeGeneration: activeGeneration, after: nil
                )
            )
        }
        epgDiagnosticsLogger.info(
            """
            epg-lookup sourceID=\(sourceID, privacy: .public) \
            hasTvgID=\(tvgID != nil, privacy: .public) \
            idHash=\(tvgID?.hashValue ?? 0, privacy: .public) \
            matching=\(matching ?? -1, privacy: .public) \
            ignoringTime=\(ignoringTime ?? -1, privacy: .public)
            """
        )
    }

    func fetchNowNext(
        tvgID: String, store: EPGReadStore, at date: Date, options: ReadOptions
    ) throws -> NowNext {
        let (shiftSeconds, includingDescription) = (options.shiftSeconds, options.includingDescription)
        // Angezeigte Zeit = gespeicherte Zeit + Versatz → gespeichert wird bei „jetzt − Versatz"
        // gefragt, gewählt wird in gespeicherter Zeit und erst das Ergebnis verschoben.
        let storedNow = date.addingTimeInterval(-TimeInterval(shiftSeconds))
        let descriptor = ProgrammeFetch.nowNext(tvgID: tvgID, store: store, at: storedNow, limit: 8)
        readQueryCount += 1
        let rows = try modelContext.fetch(descriptor)
        let infos = rows.map { ProgrammeInfo(title: $0.title, start: $0.start, stop: $0.stop) }
        let chosen = NowNext.selectedIndices(from: infos, at: storedNow)
        // B-890: erst gewählt, dann gelesen — `desc` wird nur für die (höchstens zwei) gewählten
        // Zeilen angefasst, nie für alle acht Kandidaten. Die Zeile wird über ihre **Position**
        // gefunden, nicht über Titel oder Zeiten: gleiche Titel und überlappende Sendungen sind
        // dort nicht eindeutig.
        func chosenProgramme(_ index: Int?) -> ProgrammeInfo? {
            guard let index else { return nil }
            let info = infos[index]
            guard includingDescription else { return info }
            return ProgrammeInfo(
                title: info.title, start: info.start, stop: info.stop,
                desc: ProgrammeFetch.normalizedDescription(rows[index].desc)
            )
        }
        return NowNext(now: chosenProgramme(chosen.now), next: chosenProgramme(chosen.next))
            .shifted(bySeconds: shiftSeconds)
    }

    /// Test-Seam (intern, keine öffentliche API-Oberfläche): direktes Einfügen für Fälle, die kein
    /// Produktionscode-Pfad abbildet (z.B. Alt-Zeilen ohne `sourceID` aus der Zeit vor dem Feld).
    ///
    /// **Entwertet die Kennungsliste der Generation, in die es einfügt (B-905 Stufe 2, Plan §21.12
    /// P2).** Diese Naht fügt an der Einfügefunktion des Imports vorbei ein und sammelt nichts; eine
    /// gültige Liste (Marke gleich Generation) wäre danach nicht mehr Obermenge der Zeilen. Die Marke
    /// aller Meta-Zeilen der Quelle, die auf genau diese Generation zeigt, wird deshalb im SELBEN
    /// Speichervorgang geleert — die Naht kann so keine Liste zum Lügen bringen. Der Beweis „Liste
    /// deckt jede Zeile" gilt damit für die Produktionsschreibwege; Fixtures über diese Naht sind
    /// ungelistet.
    func insertForTest(_ programme: CachedProgramme) throws {
        // ZUERST die Meta-Zeilen laden — wirft der Abruf, ist noch nichts im langlebigen
        // Kontext. Erst danach einfügen und entwerten, gemeinsam speichern (`saveUnlessResetting`
        // rollt bei einem Fehler beides zurück).
        var metaRows: [CachedSourceMeta] = []
        if let sourceID = programme.sourceID, programme.generation != nil {
            try Self.insertForTestMetaFetchHook?()
            metaRows = try modelContext.fetch(
                FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
            )
        }
        modelContext.insert(programme)
        for meta in metaRows where meta.programmeChannelListGeneration == programme.generation {
            meta.programmeChannelListGeneration = nil
        }
        try modelContext.saveUnlessResetting()
    }

    /// Test-Naht: läuft unmittelbar vor dem Meta-Abruf von `insertForTest`; wirft sie, gilt der Abruf
    /// als gescheitert. Produktiv `nil`.
    @TaskLocal static var insertForTestMetaFetchHook: (@Sendable () throws -> Void)?

    /// Ob im Kontext dieses Aktors etwas Ungespeichertes liegt — nur für Tests.
    func hasUnsavedChangesForTest() -> Bool { modelContext.hasChanges }
}
