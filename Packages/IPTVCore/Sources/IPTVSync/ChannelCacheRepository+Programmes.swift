import Foundation
import SwiftData
import IPTVModels
import IPTVParsing

/// EPG-/Programm-Schreibpfad des Cache-Repositories — ausgelagert aus
/// `ChannelCacheRepository.swift` (B-609, T-007-Muster wie B-528/B-594: file_length-Cap der
/// Kerndatei). Reine Struktur-Aufteilung, keine Verhaltensänderung; `private` wurde dabei zu
/// `internal`, weil der Kanal-Replace-Pfad in der Kerndatei `normalizeLegacyProgrammeIDs` ruft.
extension ChannelCacheRepository {
    /// Alte EPG-Caches können sechsstellige Bestände enthalten. Die einmalige B-564-Migration
    /// darf daher niemals alle passenden Programme zugleich im ModelContext materialisieren.
    static let legacyProgrammeMigrationBatchSize = 2_000

    /// Migriert beim ersten Live-Sender-Refresh Alt-Caches in das kanonische EPG-ID-Format.
    /// Die alte Senderliste trägt noch die rohe Provider-ID, während ein fehlgeschlagener
    /// EPG-Download die alten Programme absichtlich stehen lässt. Deshalb muss dieser
    /// indexgestützte Schritt VOR dem Sender-Replace laufen: Danach findet die neue, kanonische
    /// Sender-ID den weiterhin gültigen EPG-Stand auch ohne erfolgreichen Neuimport. Jeder Durchlauf
    /// holt nur einen begrenzten Batch; migrierte Einträge erfüllen danach das Raw-ID-Prädikat nicht
    /// mehr und werden nicht nochmals geladen.
    /// **Diese Migration hat bewusst KEINEN Abbruchpunkt** (B-612 PR 3, mehrfach
    /// geprüft).
    ///
    /// Der Grund ist nicht Bequemlichkeit, sondern dass es **keine sichere Stelle gibt**. Der
    /// Lesepfad (`ProgrammeStore`) fragt die kanonische Kennung zuerst und weicht nur dann auf die
    /// rohe aus, wenn die kanonische **vollständig** leer ist. Ein Abbruch, der eine kanonische
    /// Kennung halb migriert zurücklässt, macht die Ausweichlogik damit wirkungslos: Der Sender
    /// zeigt ein lückenhaftes Programm und verliert Now/Next, bis irgendein späterer Live-Refresh
    /// die Migration zu Ende bringt.
    ///
    /// Ein Abbruchpunkt wurde deshalb dreimal verschoben und jedes Mal als zu fein widerlegt:
    /// zwischen den Programm-Batches, dann zwischen den rohen Kennungen, dann zwischen den nach
    /// kanonischer Kennung gruppierten. Der letzte scheiterte an der **Seitengrenze**: Der
    /// Kanal-Scan liest 2000 Zeilen je Runde (Regel 7, Speicherdeckel), und Schreibvarianten
    /// derselben kanonischen Kennung können auf verschiedene Seiten fallen. Eine seitenübergreifend
    /// sichere Gruppierung müsste erst alle Kennungen der Quelle sammeln — und gäbe damit genau
    /// die Deckelung auf, für die es das Paging gibt.
    ///
    /// **Was der Verzicht kostet und was er nicht kostet:** Ein Abbruch wirkt hier nicht sofort,
    /// sondern erst am nächsten Punkt danach (den Batch-Grenzen des Kanal-Schreibens). Die
    /// Korrektheit ist davon unberührt — sie trägt der Anker am Ende von Phase ② des Umschwenks,
    /// und der greift unabhängig davon, was in ② passiert ist. Die Migration selbst ist idempotent
    /// und läuft nur, solange es überhaupt noch rohe Kennungen gibt: nach dem ersten vollständigen
    /// Durchlauf einer Quelle nie wieder.
    ///
    /// **Kennungsliste (B-905 Stufe 2, W5, Plan §21.12 P1):** Eine umgeschriebene Kennung macht die
    /// Kennungsliste ihrer Generation alt — die Liste kennt die rohe Form, die Zeile trägt danach die
    /// kanonische, und ein „nein" der Liste verschluckte einen Treffer. Deshalb leert der **erste
    /// tatsächlich zu ändernde Stapel** die Listenmarke auf **allen** Meta-Zeilen der Quelle, und zwar
    /// in dieser Reihenfolge:
    /// 1. **zuerst** alle Meta-Zeilen laden — scheitert das, ist noch nichts verändert;
    /// 2. **dann** Marken leeren und Kennungen umschreiben;
    /// 3. **gemeinsam speichern.** Scheitert das (auch der Reset-Riegel), verwirft `rollback()` beides:
    ///    Weder umgeschriebene Zeilen noch geleerte Marken bleiben halb im Kontext und kein späteres
    ///    `save()` eines anderen Vorgangs kann sie veröffentlichen.
    /// Eine geleerte Marke kehrt für dieselbe Generation nie zurück: Gesetzt wird sie nur in Phase ③
    /// eines Umschwenks, und der schreibt eine neue Generation. Ohne Konsolidieren — die Zeilenwahl
    /// bleibt unberührt. Beide Aufrufer laufen unter dem exklusiven Schreibtor der Quelle.
    func normalizeLegacyProgrammeIDs(sourceID: UUID) throws {
        // Die Migration verändert nur Programme; die Scan-Reihenfolge bleibt dabei stabil und
        // erlaubt einen sicheren Cursor über sehr große bestehende Senderlisten (Deskriptor in
        // `ChannelFetch+Scans`).
        var channelDescriptor = ChannelFetch.legacyIDMigrationScan(
            sourceID: sourceID, limit: Self.legacyProgrammeMigrationBatchSize
        )
        // W5: wird erst nach dem ersten erfolgreich gespeicherten Stapel wahr.
        var listMarksCleared = false
        var offset = 0
        while true {
            channelDescriptor.fetchOffset = offset
            let channels = try modelContext.fetch(channelDescriptor)
            guard !channels.isEmpty else { break }
            let legacyIDs = channels.reduce(into: [String: String]()) { ids, channel in
                guard let rawID = channel.tvgID,
                      let canonicalID = EPGChannelID.normalized(rawID),
                      rawID != canonicalID else { return }
                ids[rawID] = canonicalID
            }

            for (rawID, canonicalID) in legacyIDs {
                while true {
                    // Bewusst generations-agnostisch (B-600): Diese Migration schreibt nur die
                    // Senderkennung um und läuft VOR dem Staging-Schreiben.
                    let programmeDescriptor = ProgrammeFetch.legacyIDMigration(
                        rawID: rawID, sourceID: sourceID, limit: Self.legacyProgrammeMigrationBatchSize
                    )
                    let programmes = try modelContext.fetch(programmeDescriptor)
                    guard !programmes.isEmpty else { break }
                    // W5 Schritt 1: VOR jeder Änderung laden. Ein Fehler hier lässt den Kontext sauber.
                    let metaRows = listMarksCleared ? [] : try listMarkRowsForRewrite(sourceID: sourceID)
                    do {
                        // W5 Schritt 2: Marken leeren und Kennungen umschreiben, ein Speichervorgang.
                        for meta in metaRows { meta.programmeChannelListGeneration = nil }
                        for programme in programmes {
                            programme.channelTvgID = canonicalID
                        }
                        try Self.legacyIDRewriteHookForTest?(.saving)
                        try modelContext.saveUnlessResetting()
                    } catch {
                        // W5 Schritt 3, Rücksetzpfad: nichts davon darf im langlebigen Kontext liegen
                        // bleiben (`saveUnlessResetting` rollt selbst zurück; hier zusätzlich für jeden
                        // Fehler zwischen erster Änderung und gelungenem Speichern).
                        modelContext.rollback()
                        throw error
                    }
                    listMarksCleared = true
                }
            }
            offset += channels.count
        }
    }

    /// Die Schritte der Kennungsumschreibung, an denen ein Test eingreifen kann (W5, Plan §21.12 P1).
    enum LegacyIDRewriteStep: Sendable { case loadingMeta, saving }

    /// Test-Naht: läuft vor dem Laden der Meta-Zeilen und vor dem Speichern des Stapels. Wirft sie, gilt
    /// das als Fehler genau dieses Schritts. Produktiv `nil`.
    @TaskLocal static var legacyIDRewriteHookForTest: (@Sendable (LegacyIDRewriteStep) throws -> Void)?

    /// Alle Meta-Zeilen der Quelle für W5 — ohne zu konsolidieren, jede Duplikat-Zeile zählt.
    private func listMarkRowsForRewrite(sourceID: UUID) throws -> [CachedSourceMeta] {
        try Self.legacyIDRewriteHookForTest?(.loadingMeta)
        return try modelContext.fetch(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        )
    }

    /// Ersetzt den Programmführer einer Quelle in einem Zug — der Weg fürs **Räumen** (`[]`, wenn die
    /// Playlist keine Adresse mehr nennt) und für Test-Bestände.
    ///
    /// **Dieselbe Drei-Phasen-Ordnung wie die Streaming-Variante, nur ohne Parser**.
    /// Früher arbeitete dieser Weg ohne Generation: erst alles löschen, dann
    /// generationslos schreiben, dann den Marker auf `nil` zurücksetzen. Das hatte zwei Folgen, die
    /// beide entfallen:
    ///
    /// ① **Der Marker konnte auf einen früheren Wert zurückfallen.** `nil → G → nil` ist von außen
    /// nicht von „unverändert `nil`" zu unterscheiden — die Lese-Nachprüfung in
    /// `ProgrammeFetch.readConsistently` vergleicht Werte und hätte einen Stand durchgewunken, der
    /// mitten im Räumen zusammengesetzt wurde. Jetzt schreibt auch dieser Weg eine **frische**
    /// Generation, und weil UUIDs nie wiederkehren, ist ein Hin-und-Zurück strukturell unmöglich
    /// statt bloß unwahrscheinlich. `nil` bedeutet ab dem ersten Import genau noch zweierlei: nie
    /// importiert, oder Quelle gelöscht — in beiden Fällen ist leer die Wahrheit.
    ///
    /// ② **Die Ordnung war invertiert.** Löschen vor dem Marker-Commit brach den Lesebeweis, der an
    /// „Marker zuerst" hängt; das war nur deshalb harmlos, weil der einzige Produktions-Aufrufer
    /// `[]` übergibt. Diese Landmine ist damit ersatzlos weg statt dokumentiert.
    ///
    /// Für `[]` (Playlist nennt keine Adresse mehr) ist das Ergebnis unverändert: Sichtbar ist die
    /// neue Generation, und die hat keine Zeilen.
    /// `epgOrigin` (B-733 PR 3, Punkt 3+5, Default `.unchanged` — kein Verhalten für bestehende
    /// Aufrufer): reist als `EPGOriginUpdate` bis hierher statt als roher `Bool`/`String?` — „unan-
    /// getastet" und „auf diesen Wert setzen" hängen dadurch nicht mehr am selben `String?`.
    /// `.set(nil)` räumt `epgOriginRaw` im SELBEN
    /// gedeckten Umschwenk wie den (hier leeren) Bestand — genutzt ausschließlich von
    /// `skipEPGStage`, wenn die Playlist keine brauchbare EPG-Adresse mehr nennt. Kein separater,
    /// nachgelagerter Sperrenlauf mehr, in dem ein überlappender Import diesem hier zuvorkommen
    /// könnte.
    public func replaceProgrammes(
        sourceID: UUID, _ programmes: [CachedProgrammeDTO], epgOrigin: EPGOriginUpdate = .unchanged
    ) async throws {
        try await replaceProgrammes(
            sourceID: sourceID, programmes, epgOrigin: epgOrigin, legacyPool: .reclaimIfUnneeded
        )
    }

    /// Wie oben, mit der Angabe zum Altpool (B-905, C14): Die Räumwege (Leerpfad `[]`) übergeben
    /// `.keep` und fassen die Sendungen ohne Quelle nie an. Grundform **ohne Auftrag** — produktiv
    /// laufen der Leerpfad des Imports und die Räumregeln über die Fassungen mit `EPGOrder` darunter.
    func replaceProgrammes(
        sourceID: UUID, _ programmes: [CachedProgrammeDTO], epgOrigin: EPGOriginUpdate,
        legacyPool: LegacyPoolPolicy
    ) async throws {
        try await replaceProgrammesGated(
            sourceID: sourceID, programmes, epgOrigin: epgOrigin, legacyPool: legacyPool, order: nil
        )
    }

    /// **Der Leerpfad des Imports mit Auftrag** (B-905, Plan §7.2): Die Playlist nennt keine Adresse
    /// mehr, der Bestand wird geräumt. Altpool-Behandlung wie bisher (`.reclaimIfUnneeded`); unmittelbar
    /// vor dem Marker prüft `orderGuard` den Auftrag (Zweck `import`). Verneint er, bleibt der alte
    /// Stand sichtbar und `EPGOrderSuperseded` wird geworfen.
    func replaceProgrammes(
        order: EPGOrder, _ programmes: [CachedProgrammeDTO], epgOrigin: EPGOriginUpdate,
        orderGuard: any EPGOrderGuard
    ) async throws {
        guard order.purpose == .import else { throw EPGOrderSuperseded() }
        try await replaceProgrammesGated(
            sourceID: order.storeID, programmes, epgOrigin: epgOrigin, legacyPool: .reclaimIfUnneeded,
            order: SwapOrderHooks(admitMarker: { try orderGuard.admitMarker(order) }, wordOnSuccess: { nil })
        )
    }

    /// **Der Leerpfad einer Räumregel** (B-905, Plan §4.4, R3-4): räumt das Programm über einen
    /// Umschwenk auf eine leere Generation, nie mit `removeAll`, immer mit „Altpool behalten" (C14).
    /// Unmittelbar vor dem Marker prüft `orderGuard` die **aktuelle** R1- bzw. R2-Bedingung.
    func clearProgrammes(
        order: EPGOrder, epgOrigin: EPGOriginUpdate, orderGuard: any EPGOrderGuard
    ) async throws {
        guard case .clear = order.purpose else { throw EPGOrderSuperseded() }
        try await replaceProgrammesGated(
            sourceID: order.storeID, [], epgOrigin: epgOrigin, legacyPool: .keep,
            order: SwapOrderHooks(
                admitMarker: { try orderGuard.admitMarker(order) }, wordOnSuccess: { nil },
                clearsRefreshStamp: true
            )
        )
    }

    private func replaceProgrammesGated(
        sourceID: UUID, _ programmes: [CachedProgrammeDTO], epgOrigin: EPGOriginUpdate,
        legacyPool: LegacyPoolPolicy, order: SwapOrderHooks?
    ) async throws {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                // B-616: innerhalb des Tors, nicht davor — siehe `requireSourceRow`. B-905: Besitzer
                // ist auch eine lebende externe Quelle.
                try requireEPGOwnerRow(sourceID)
                try withProgrammeGenerationSwap(
                    sourceID: sourceID, channelList: .whenStoredForStaging, epgOrigin: epgOrigin,
                    legacyPool: legacyPool, order: order
                ) { stagingGeneration in
                    insertProgrammes(programmes, sourceID: sourceID, generation: stagingGeneration)
                }
            }
        }
    }

    /// Der Array-Weg: Sendungen über die eine Einfügefunktion (sie sammelt), danach die Listenzeile
    /// am Ende des Schreibblocks — auch für `[]` (Leerpfad und Räumen: leere Liste, `entryCount` 0).
    private func insertProgrammes(_ programmes: [CachedProgrammeDTO], sourceID: UUID, generation: UUID) {
        var collector = EPGChannelListCollector(limit: Self.channelListLimit)
        for dto in programmes {
            insertProgramme(
                CachedProgramme(
                    channelTvgID: dto.channelTvgID, title: dto.title, desc: dto.desc,
                    start: dto.start, stop: dto.stop, sourceID: sourceID, generation: generation
                ),
                collector: &collector
            )
        }
        insertChannelList(collector, sourceID: sourceID, generation: generation)
    }

    /// Streaming-Variante für große EPG-Dateien: parst XMLTV direkt aus `fileURL` (SAX) und fügt
    /// jede Sendung sofort in den Model-Context ein — es entsteht **kein** Array aller Sendungen
    /// im Speicher. Zwischenspeicherungen (`save()`) alle `batchSize` Einträge halten den Context
    /// klein. Läuft komplett innerhalb des Aktors (Parser-Callback ist synchron).
    /// Wirft bei Parse-/Save-Fehlern — der bestehende Programmführer bleibt dabei **vollständig
    /// erhalten** (B-600, siehe unten).
    /// `onBatch` (B-414): meldet den kumulierten Sendungs-Count nach jedem erfolgreichen Zwischen-
    /// `save()` — Grundlage für den tickenden Fortschrittszähler im Import-Overlay während der oft
    /// minutenlangen EPG-Stufe. Default `nil` ändert das bestehende Verhalten nicht.
    /// `retainingFrom` (B-788): Ist eine Grenze gesetzt, werden Sendungen mit vorhandenem,
    /// lesbarem und chronologisch gültigem Roh-`stop <= Grenze` schon im Parser-Rückruf verworfen
    /// und erreichen SwiftData nicht. Fehlende, unlesbare oder dem Start widersprechende Enden
    /// bleiben erhalten. `nil` hält den Repository-Weg als allgemeine Speicheroperation
    /// unverändert; der Produktions-Importer setzt genau einmal je Schreiblauf `.now`. Es gibt
    /// bewusst KEINE obere Grenze: Laufende und sämtliche zukünftigen Sendungen bleiben erhalten,
    /// auch wenn ein späterer Feed-Abruf ausfällt.
    ///
    /// **Staging mit atomarem Umschwenken (B-600)** — der Grund, warum diese Funktion nicht mehr
    /// zuerst löscht:
    /// ① Reste früherer, abgebrochener Läufe dieser Quelle räumen;
    /// ② alle neuen Zeilen unter einer frischen Generation schreiben, **neben** dem bisherigen
    ///    Bestand — der bleibt die ganze Zeit sichtbar;
    /// ③ bei Erfolg **ausschließlich den Marker** auf die neue Generation setzen, mit eigenem
    ///    `save()`. Der Umschwenk ist damit unteilbar und übersteht einen App-Abbruch: davor gilt der
    ///    alte Stand, danach der neue, niemals etwas dazwischen. Das Räumen des alten Bestands folgt
    ///    ERST danach — ein früherer Entwurf legte beides in einen `save()`, was atomar aussah, aber
    ///    keines war (Begründung an `withProgrammeGenerationSwap`);
    /// ④ bei JEDEM Fehler die Staging-Zeilen verwerfen und NICHT umschwenken.
    ///
    /// Die Schritte ① bis ④ liegen in `withProgrammeGenerationSwap` und werden mit dem Array-Weg
    /// **geteilt** — zwei gespiegelte Kopien waren bereits einmal auseinandergelaufen.
    ///
    /// Vorher löschte der Import die alten Sendungen zu Beginn, und dieser Bulk-Delete ließ sich per
    /// `rollback()` nicht zurücknehmen: Ein gepackter Feed, eine Fehlerseite oder ein Absturz
    /// hinterließen einen leeren Programmführer, obwohl vorher ein vollständiger da war.
    ///
    /// **Preis, bewusst in Kauf genommen:** Zwischen ② und ③ liegt der Bestand transient doppelt auf
    /// der Platte. Bei sechsstelligen Sendungszahlen sind das abgeleitet einige hundert Megabyte
    /// Spitze — auf der Apple TV eng, aber vertretbar, weil das Räumen dem Umschwenk unmittelbar
    /// folgt. Ob es reicht, muss der Gerätetest zeigen; der Ausweg wäre ein Deckel auf die
    /// Sendungszahl je Import.
    public func replaceProgrammes(
        sourceID: UUID, streamingFrom fileURL: URL, batchSize: Int = 2000,
        onBatch: (@Sendable (Int) -> Void)? = nil, retainingFrom: Date? = nil
    ) async throws -> Int {
        // Delegation VOR der Sperre — die Mehr-Feed-Fassung nimmt sie selbst (nicht reentrant!).
        try await replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [fileURL], batchSize: batchSize,
            onBatch: onBatch, retainingFrom: retainingFrom
        )
    }

    /// Mehrere Feeds in **eine** Generation mit **einem** Umschwenk (B-600 PR 3).
    ///
    /// Die Feed-Schleife liegt bewusst HIER und nicht beim Importer: Die Generation entsteht
    /// ausschließlich in `withProgrammeGenerationSwap`, und N einzelne `replaceProgrammes`-Aufrufe
    /// wären N Generationen mit N Umschwenken — sichtbares Flackern und N-fache Räum-Läufe statt des
    /// entschiedenen „ein Umschwenk am Ende". Ein Fehler mitten in Feed n verwirft über den
    /// Fehlerpfad der Wirbelsäule die GESAMTE Generation; „mit den erreichbaren umschwenken" gilt
    /// nur für Feeds, die schon vor dem Schreiben ausfallen — das entscheidet der Importer.
    ///
    /// **Kanal-Dedup, erster Feed gewinnt (Produktentscheid):** Kennungen, die ein früherer Feed
    /// belegt hat, werden in späteren Feeds übersprungen — samt aller ihrer Sendungen. Innerhalb
    /// desselben Feeds gewinnt niemand gegen sich selbst.
    ///
    /// `epgOrigin` (B-733 PR 3, Punkt 3+5, Default `.unchanged` — kein Verhalten für bestehende
    /// Aufrufer, insbesondere den Xtream-Pfad, siehe T4): reist als `EPGOriginUpdate` statt als
    /// roher `String?` bis hierher — „unangetastet" und „auf diesen Wert setzen" hängen dadurch
    /// nicht mehr am selben Optional. Landet bei
    /// `.set` im SELBEN gedeckten Umschwenk wie der Generations-Marker, statt in einem
    /// separaten, nachgelagerten Sperrenlauf, den ein überlappender Import zwischenzeitlich
    /// überholen könnte.
    /// `retainingFrom` folgt derselben Regel wie die Ein-Feed-Fassung: ausschließlich Sendungen
    /// mit bekanntem, chronologisch gültigem und bereits erreichtem Ende fallen heraus; laufende,
    /// zukünftige und zeitlich nicht sicher einzuordnende Einträge bleiben vollständig.
    public func replaceProgrammes(
        sourceID: UUID, streamingFromFeeds feedURLs: [URL], batchSize: Int = 2000,
        onBatch: (@Sendable (Int) -> Void)? = nil, epgOrigin: EPGOriginUpdate = .unchanged,
        retainingFrom: Date? = nil
    ) async throws -> Int {
        try await replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: feedURLs, batchSize: batchSize, onBatch: onBatch,
            options: StreamingWriteOptions(
                dedupChannelIDLimit: Self.dedupChannelIDLimit, epgOrigin: epgOrigin,
                retainingFrom: retainingFrom
            )
        )
    }

    /// **Der Schreibweg des Vollimports und der stillen Erneuerung mit Auftrag** (B-905, Plan §7.2):
    /// dieselbe Generation und derselbe Umschwenk wie die Fassung ohne Auftrag, nur prüft
    /// `orderGuard` unmittelbar vor dem Marker den Auftrag (Zweck `import`). Verneint er, wird die
    /// Generation verworfen, der alte Stand bleibt sichtbar und `EPGOrderSuperseded` wird geworfen.
    /// Ohne Änderungszeilen und ohne parallelen Lauf derselben Playlist gilt der Auftrag immer — das
    /// Ergebnis ist dann dasselbe wie ohne Auftrag.
    func replaceProgrammes(
        order: EPGOrder, streamingFromFeeds feedURLs: [URL], batchSize: Int = 2000,
        onBatch: (@Sendable (Int) -> Void)? = nil, epgOrigin: EPGOriginUpdate = .unchanged,
        retainingFrom: Date? = nil, orderGuard: any EPGOrderGuard
    ) async throws -> Int {
        guard order.purpose == .import else { throw EPGOrderSuperseded() }
        var options = StreamingWriteOptions(
            dedupChannelIDLimit: Self.dedupChannelIDLimit, epgOrigin: epgOrigin, retainingFrom: retainingFrom
        )
        options.admitMarker = { try orderGuard.admitMarker(order) }
        return try await replaceProgrammes(
            sourceID: order.storeID, streamingFromFeeds: feedURLs, batchSize: batchSize,
            onBatch: onBatch, options: options
        )
    }

    /// Deckel für die Dedup-Kennungsmenge — dasselbe Kalkül wie `EPGImportDiagnostics
    /// .channelIDHashLimit`: Reale Feeds haben höchstens niedrige fünfstellige Senderzahlen;
    /// jenseits davon ist der Feed pathologisch. **Degradation bei Überlauf ist „Duplikate
    /// möglich", nie Datenverlust** — und sie wird protokolliert, kein stiller Deckel. Exakte
    /// Strings statt Hashes: Eine Hash-Kollision würde fälschlich Sendungen verwerfen.
    static let dedupChannelIDLimit = 50_000

    /// Wie viele Feed-Sendernamen die Zuordnungstabelle höchstens aufnimmt (B-707).
    ///
    /// Dieselbe Rolle und dieselbe Grössenordnung wie der Deckel darüber: Ein Sicherheitsnetz, kein
    /// Betriebsmittel. Die Degradation heisst „weniger Rückfälle", nie „falsche Zuordnung" — und
    /// sie wird protokolliert, damit eine unvollständige Zuordnung nicht wie eine vollständige
    /// aussieht.
    static let epgChannelNameLimit = 50_000

    /// Modulintern mit injizierbarem Deckel — nur so ist der Überlauf-Pfad testbar, ohne einen
    /// Test mit 50.000 Kennungen zu bauen. Die öffentliche Fassung reicht die Konstante durch.
    /// `epgOrigin` bleibt hier bewusst `.unchanged` (kein Parameter) — dieser Weg dient
    /// ausschließlich dem Deckel-Test; die Herkunft reist nur über `StreamingWriteOptions`, siehe
    /// die öffentliche Fassung oben.
    func replaceProgrammes(
        sourceID: UUID, streamingFromFeeds feedURLs: [URL], batchSize: Int,
        onBatch: (@Sendable (Int) -> Void)?, dedupChannelIDLimit: Int
    ) async throws -> Int {
        try await replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: feedURLs, batchSize: batchSize, onBatch: onBatch,
            options: StreamingWriteOptions(
                dedupChannelIDLimit: dedupChannelIDLimit, epgOrigin: .unchanged,
                retainingFrom: nil
            )
        )
    }

    /// Wie oben, mit injizierbarem Logo-Deckel (B-904) — nur so ist der Überlauf testbar, ohne
    /// 50.000 Sender zu bauen.
    func replaceProgrammes(
        sourceID: UUID, streamingFromFeeds feedURLs: [URL], batchSize: Int, channelIconLimit: Int
    ) async throws -> Int {
        try await replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: feedURLs, batchSize: batchSize, onBatch: nil,
            options: StreamingWriteOptions(
                dedupChannelIDLimit: Self.dedupChannelIDLimit, epgOrigin: .unchanged,
                retainingFrom: nil, channelIconLimit: channelIconLimit
            )
        )
    }

    /// Bündelt die beiden Zusatz-Regler des Mehr-Feed-Schreibwegs — Dedup-Deckel und EPG-Herkunft
    /// (B-733 PR 3) — in EINEM Parameter, damit `replaceProgrammesLocked` unter dem
    /// `function_parameter_count`-Limit bleibt. Kein eigenständiges Konzept, nur Bündelung.
    /// `epgOrigin` ist bewusst `EPGOriginUpdate` statt `String?` (PR #386): So bleibt
    /// „unangetastet" ein eigener Fall des Typs statt einer stillen `nil`-Konvention.
    struct StreamingWriteOptions {
        let dedupChannelIDLimit: Int
        let epgOrigin: EPGOriginUpdate
        let retainingFrom: Date?
        /// B-904: Deckel der Senderlogos, nur für Tests anders als die Konstante.
        var channelIconLimit = ChannelCacheRepository.epgChannelIconLimit
        /// B-905: Nur für eine externe Quelle gesetzt — die Deckel. Bei `nil` verhält sich der Weg
        /// wie bisher (Anbieter-Feeds unverändert).
        var external: ExternalStreamingOptions?
        /// B-905: Die Auftragsprüfung unmittelbar vor dem Marker (Plan §7.2 Punkt 2). `nil` nur bei
        /// den Grundformen ohne Auftrag (Test-Bestände).
        var admitMarker: (() throws -> Bool)?
    }

    /// Die Zusätze eines Abrufs für eine externe EPG-Quelle (B-905). Keine Quelle-Altpool-Anfassung:
    /// Ein externer Umschwenk behält den Altpool immer (C13).
    struct ExternalStreamingOptions {
        let rules: EPGExternalStreamRules
    }

    /// Ergebnis eines Streaming-Schreibens: Anzahl und ob auf die Sendungsgrenze gekürzt wurde.
    struct StreamingWriteResult {
        let written: Int
        let truncated: Bool
    }

    private func replaceProgrammes(
        sourceID: UUID, streamingFromFeeds feedURLs: [URL], batchSize: Int,
        onBatch: (@Sendable (Int) -> Void)?, options: StreamingWriteOptions
    ) async throws -> Int {
        try await replaceProgrammesStreaming(
            sourceID: sourceID, streamingFromFeeds: feedURLs, batchSize: batchSize,
            onBatch: onBatch, options: options
        ).written
    }

    /// Der Streaming-Weg mit Ergebnis (Anzahl und Kürzung) — gemeinsam für Anbieter-Feeds (Aufruf
    /// über `replaceProgrammes`) und externe Quellen (`replaceExternalProgrammes`).
    func replaceProgrammesStreaming(
        sourceID: UUID, streamingFromFeeds feedURLs: [URL], batchSize: Int,
        onBatch: (@Sendable (Int) -> Void)?, options: StreamingWriteOptions
    ) async throws -> StreamingWriteResult {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                // B-616: innerhalb des Tors, nicht davor — genau hier liegt der Fall:
                // Zwischen einer Prüfung VOR dem Feed-Download und diesem Schreiben liegen Minuten.
                // B-905: Besitzer ist auch eine lebende externe Quelle.
                try requireEPGOwnerRow(sourceID)
                return try replaceProgrammesLocked(
                    sourceID: sourceID, streamingFromFeeds: feedURLs, batchSize: batchSize,
                    onBatch: onBatch, options: options
                )
            }
        }
    }

    private func replaceProgrammesLocked(
        sourceID: UUID, streamingFromFeeds feedURLs: [URL], batchSize: Int,
        onBatch: (@Sendable (Int) -> Void)?, options: StreamingWriteOptions
    ) throws -> StreamingWriteResult {
        // `nonisolated(unsafe)`: Die Region-Isolation-Analyse kann über die Modulgrenze nicht
        // sehen, dass `XMLTVParser.parse` den (formal @escaping) Callback ausschließlich SYNCHRON
        // während dieses Aufrufs feuert — auf dem Executor-Thread dieses Aktors; der interne
        // SAX-Delegate (und damit der Closure) wird am Ende von `parse` freigegeben. Der Zugriff
        // auf `state` ist damit strikt sequenziell: anlegen → im synchronen Lauf mutieren → danach
        // lesen. Kein nebenläufiger Zugriff möglich.
        nonisolated(unsafe) let state = MultiFeedStreamingState(
            dedupChannelIDLimit: options.dedupChannelIDLimit,
            channelNameLimit: Self.epgChannelNameLimit,
            channelIconLimit: options.channelIconLimit
        )
        // B-599-Diagnose: dieselbe Begründung wie oben — rein synchron im Parse-Lauf beschrieben;
        // EINE Instanz über alle Feeds, die `epg-import`-Zeile bleibt eine Gesamtbilanz.
        nonisolated(unsafe) let diagnostics = EPGImportDiagnostics()

        // Alles Streaming-Spezifische bleibt hier drin: Parser, Zwischenspeicherungen, der
        // gemerkte Speicherfehler, das Dedup und die Fortschrittsmeldung. Die gemeinsame
        // Wirbelsäule kennt davon nichts — sie bekommt nur die Staging-Generation und den
        // Rückgabewert. Zähler und Batching laufen feedübergreifend weiter.
        // B-905: Externe Quellen behalten den Altpool immer (C13); Anbieter-Feeds unverändert. Wer
        // einen Auftrag trägt, prüft ihn unmittelbar vor dem Marker (Plan §7.2).
        let hooks = options.admitMarker.map { admitMarker in
            SwapOrderHooks(
                admitMarker: admitMarker,
                wordOnSuccess: { state.programmesTruncated ? .truncated : nil }
            )
        }
        let written = try withProgrammeGenerationSwap(
            sourceID: sourceID, channelList: .whenStoredForStaging, epgOrigin: options.epgOrigin,
            legacyPool: options.external == nil ? .reclaimIfUnneeded : .keep, order: hooks
        ) { stagingGeneration -> Int in
            try streamFeeds(
                feedURLs,
                run: FeedStreamRun(
                    sourceID: sourceID, generation: stagingGeneration,
                    batchSize: batchSize, onBatch: onBatch,
                    retainingFrom: options.retainingFrom,
                    external: options.external?.rules
                ),
                state: state, diagnostics: diagnostics
            )
            // **Erst nach allen Feeds** — vorher steht nicht fest, welche Namen mehrdeutig sind
            // (B-707). Die Zeilen tragen die Staging-Generation und werden vom selben Marker
            // sichtbar wie die Sendungen, die sie erschliessen.
            try insertChannelNameIndex(
                state.channelNames, sourceID: sourceID, generation: stagingGeneration,
                batchSize: batchSize
            )
            // B-904: Die Senderlogos im selben Block, direkt dahinter, unter derselben
            // Staging-Generation — derselbe Marker schaltet sie mit um.
            try insertChannelIcons(
                state.channelIcons, sourceID: sourceID, generation: stagingGeneration,
                batchSize: batchSize
            )
            // B-905 Stufe 2: Die Kennungsliste als LETZTES im Schreibblock, nach den Icons, unter
            // derselben Staging-Generation (W2). Die Marke setzt erst Phase ③.
            insertChannelList(state.channelListCollector, sourceID: sourceID, generation: stagingGeneration)
            return state.count
        }

        logEPGImportShape(
            sourceID: sourceID, written: written, diagnostics: diagnostics,
            duplicatesSkipped: state.duplicatesSkipped, dedupTruncated: state.dedupTruncated
        )
        if state.channelNamesTruncated {
            logEPGChannelNameOverflow(sourceID: sourceID, tracked: state.channelNames.count)
        }
        if state.channelIconsDropped > 0 {
            logEPGChannelIconOverflow(
                tracked: state.channelIcons.count, dropped: state.channelIconsDropped
            )
        }
        return StreamingWriteResult(written: written, truncated: state.programmesTruncated)
    }

    /// Schreibt die Namenszuordnung des Feeds (B-707).
    ///
    /// **Mehrdeutige Namen kommen gar nicht erst in die Tabelle.** Sie stehen im Sammelzustand als
    /// „gestrichen"; hier fallen sie beim Auspacken heraus. Eine Zeile, die es nicht gibt, kann der
    /// Lesepfad auch nicht versehentlich benutzen — das ist verlaesslicher als eine Zeile mit einem
    /// Merker, den jemand zu pruefen vergessen koennte.
    ///
    /// **Zwischengespeichert wie der Bestand darüber**: Bis zum Deckel von
    /// 50.000 Namen lagen sonst alle Zeilen gleichzeitig ungespeichert im Kontext — genau die
    /// Speicherspitze, die der Sendungs-Import mit demselben `batchSize` vermeidet, und
    /// [Architecture.md](../../../../Architecture.md) verlangt für lokale Cache-Ersetzungen
    /// ausdrücklich Batches.
    ///
    /// **Am Verhalten ändert das nichts.** Die Zeilen tragen weiterhin dieselbe eine
    /// Staging-Generation; zwischengespeichert wird nur, WANN geschrieben wird, nie unter welcher
    /// Generation. Auch die Abbruch-Zusage bleibt: Ein Fehler lässt den Marker unangetastet, und
    /// die Räum-Phasen des Umschwenks erfassen `CachedEPGChannelName` mit — festgeschriebene
    /// Staging-Zeilen eines gescheiterten Laufs verschwinden also wie bisher.
    ///
    /// **Bewusst OHNE eigenen Abbruchpunkt:** Der einzige Abbruchpunkt der EPG-Stufe liegt seit
    /// B-612 im Parser-Rückruf, und zwar nach mehreren Anläufen bewusst dort. Diese Schleife
    /// läuft über eine bereits im Speicher liegende Menge und dauert Sekunden; ein zweiter
    /// Abbruchpunkt wäre eine ungefragte Zusatzmaßnahme.
    private func insertChannelNameIndex(
        _ names: [String: String?], sourceID: UUID, generation: UUID, batchSize: Int
    ) throws {
        var geschrieben = 0
        for (displayName, tvgID) in names {
            guard let tvgID else { continue }
            modelContext.insert(CachedEPGChannelName(
                displayName: displayName, channelTvgID: tvgID,
                sourceID: sourceID, generation: generation
            ))
            geschrieben += 1
            if geschrieben.isMultiple(of: batchSize) { try modelContext.saveUnlessResetting() }
        }
        // Der Rest-Batch — die Prüfung oben greift nur an exakten Grenzen.
        try modelContext.saveUnlessResetting()
    }
}
