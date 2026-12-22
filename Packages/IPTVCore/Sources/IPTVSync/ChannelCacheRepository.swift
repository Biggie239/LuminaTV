import Foundation
import SwiftData
import IPTVModels
import IPTVParsing
import os

/// Fehler des Cache-Repositories jenseits von SwiftData-Fehlern.
public enum ChannelCacheError: Error, Sendable {
    /// Die übergebene EPG-Datei konnte nicht als Stream geöffnet werden.
    case unreadableFile
    /// Der Programmführer hat sich während des Lesens mehrfach hintereinander geändert, sodass kein
    /// in sich stimmiger Stand zu lesen war (B-600 PR 2).
    ///
    /// **Warum das ein Fehler und kein leeres Ergebnis ist:** Ein leeres Ergebnis wäre von einer
    /// echten Programmlücke nicht zu unterscheiden und würde als solche zwischengespeichert. Ein
    /// Wurf lässt den nächsten Aktualisierungstakt erneut versuchen.
    case inconsistentRead
}

/// Aktor-isoliertes Repository für den lokalen Kanal-/EPG-Cache (`CachedChannel`/`CachedProgramme`).
/// Läuft ausschließlich gegen die **lokale** Container-Config — beide Modelle sind nie CloudKit-synced.
/// „Replace" je Quelle: alte Einträge der `sourceID` löschen, neue einfügen — idempotenter Refresh,
/// kein Duplikate-Aufbau bei wiederholten Imports.
/// Der EPG-/Programm-Schreibpfad liegt seit B-609 in `ChannelCacheRepository+Programmes.swift`
/// (file_length-Cap, T-007-Muster) — reine Struktur-Aufteilung, keine Verhaltensänderung.
@ModelActor
public actor ChannelCacheRepository {
    /// Serialisiert die Schreibvorgänge auf den Programmführer **je Quelle** (B-600 PR 2).
    ///
    /// **Warum das Tor hier sitzt und nicht beim Importer**: Zuvor klammerte der
    /// Importer genau EINEN Aufruf. Damit war nicht die Mutation gesperrt, sondern ein Auslöser — und
    /// es gab zwei weitere Wege zu denselben Zeilen: den Array-Weg des übersprungenen EPG-Imports und
    /// die Quellen-Löschung, die gar nicht über den Importer läuft. Nach und nach fand sich
    /// immer ein weiterer Weg. Jetzt nimmt **jede** öffentliche Schreib-Methode das Tor als erste Aktion;
    /// ein neuer Aufrufer kann es nicht mehr vergessen, aus welchem Modul auch immer er kommt.
    ///
    /// **Nicht reentrant, und das ist Absicht:** Eine getorte Methode darf keine andere getorte
    /// Methode rufen — sie stellte sich hinter ihre eigene Freigabe und verklemmte sich selbst. Heute
    /// gibt es keine solche Verschachtelung; die drei getorten Wege rufen nur private Helfer.
    ///
    /// Bewusst der Prozess-Singleton und **kein injizierbares Tor**: Das Tor ist je Quelle geschlüsselt,
    /// und Tests arbeiten ohnehin mit einer frischen `sourceID` — sie stören sich also nicht. Eine
    /// Injektion nur für Tests wäre Produktionsfläche für einen Testzweck.
    ///
    /// Modulintern statt `private` aus demselben Grund wie `deleteExistingProgrammes` (siehe Kopf von
    /// `ChannelCacheRepository+Programmes.swift`): Swifts `private` ist datei-scoped, und die getorten
    /// EPG-Schreibwege liegen in der Erweiterungsdatei.
    let sourceWriteGate = SourceWriteGate.shared

    /// **Freigabeschalter der EPG-Quellen für Import, Räumen und Nachzug** (B-905 PR 4, Plan §5.2
    /// „Rückweg", §13). In der App immer `EPGSourcesReleaseGate.isOfferedInThisBuild`; nur Tests
    /// schalten ihn um (`setSourcesGateForTesting`, Gegenstück zu `ProgrammeStore
    /// .setReadScopeGateForTesting`). Geschlossen gehen voller Import und stille Erneuerung den Weg von
    /// `release/2.0` vor B-905, auch wenn Änderungszeilen da sind; Räumen und Nachzug laufen nicht.
    ///
    /// Eine Sperre statt einer Aktor-Variablen: Die Vorentscheidung des Imports
    /// (`programmeImportWrite`) und die Auftragsprüfung lesen ihn ohne Aktor-Sprung, und die
    /// Testgerüste setzen ihn in synchronen Initialisierern.
    let sourcesGate = OSAllocatedUnfairLock(initialState: EPGSourcesReleaseGate.isOfferedInThisBuild)

    /// **Der Adressspeicher der EPG-Quellen auf diesem Gerät** (B-905 PR 4, Nutzerentscheid „Erst Quelle
    /// laden"). Import und Auftragsprüfung fragen ihn nur in einem Fall: Bei „ausdrücklich an" ist P
    /// Stellvertreter einer übernommenen Quelle E — liegt deren Adresse hier, schreibt der Import nichts.
    /// In der App immer `EPGAddressStore.live()`; Tests setzen den Speicher ihres Geräts
    /// (`setEPGAddressStoreForTesting`).
    let epgAddressStore = OSAllocatedUnfairLock<any EPGAddressStoring>(initialState: EPGAddressStore.live())

    /// **Die gemerkten Kopf-Adressen der Playlists auf diesem Gerät** (B-905 PR 5a, E8 b). Gerätelokal,
    /// nie synchronisiert; in der App immer `EPGHeaderAddressStore.live()`, Tests setzen die Attrappe
    /// ihres Geräts (`setEPGHeaderAddressStoreForTesting`).
    let epgHeaderAddressStore = OSAllocatedUnfairLock<any EPGHeaderAddressStoring>(
        initialState: EPGHeaderAddressStore.live()
    )

    /// Test-Naht vor jeder Lesung der Änderungszeilen auf den Prüfwegen (`setChangeRowReadFailureForTesting`).
    /// Produktiv `nil`.
    let changeRowReadProbe = OSAllocatedUnfairLock<(@Sendable () throws -> Void)?>(initialState: nil)

    /// **Die Lebensdauer-Prüfung sitzt an der MUTATION, nicht am Auslöser** (B-616).
    ///
    /// Eine Prüfung vor dem Schreiben genügt nicht: Zwischen ihr und dem eigentlichen Schreiben
    /// liegt beim Import minutenlanges Laden. Wird die Quelle in dieser Zeit gelöscht, ist die
    /// Antwort von damals wertlos — und es entstünden genau die verwaisten Zeilen, die niemand
    /// mehr räumt, weil Aufräumen erst beim nächsten Import DIESER Quelle passiert.
    ///
    /// Innerhalb des Tors trägt sie dagegen: Die Quellen-Löschung räumt anschließend über das
    /// ebenfalls getorte `removeAll` auf. Wird die Zeile zwischen dieser Prüfung und dem `save()`
    /// entfernt, steht dieses `removeAll` bereits hinter uns in der Schlange und nimmt unsere
    /// frischen Zeilen mit — die richtige Endordnung, ohne Zusatzcode.
    /// Die Prüfung selbst steht seit B-731 einmal im Modul (`requireSourceExists`) — sie gilt
    /// wortgleich für die synchronisierten Nutzerdaten. Dieser Name bleibt als Aufrufstelle
    /// stehen, weil die getorten Cache-Schreibwege ihn an sechs Stellen tragen.
    func requireSourceRow(_ sourceID: UUID) throws {
        try requireSourceExists(sourceID, in: modelContext)
    }

    /// Test-Seam (B-908 A3, Muster `healForTest`): wirft zwischen der Vormerkung der Gruppenzeilen
    /// und dem `save()` der beiden Heiler. Nur so lässt sich der Fehlerpfad „nach der ersten
    /// Vormerkung" herstellen; produktiv bleibt der Wert `nil`.
    var failBeforeGroupSaveForTest: (@Sendable () throws -> Void)?

    /// Test-Seam (B-905 PR 4): wirft bei der zweiten Besitzprüfung im Programm-Umschwenk —
    /// so lässt sich ein Lesefehler **nach** der Anmeldung einspeisen. Produktiv `nil`.
    var ownerCheckInSwapForTest: (@Sendable () throws -> Void)?

    /// Test-Seam (B-946): wirft bei der zweiten Besitzprüfung im Katalog-Umschwenk — getrennt vom
    /// Programm-Seam, damit ein voller Import den EPG-Fehler testen kann, ohne schon in der
    /// Katalog-Stufe abzubrechen. Produktiv `nil`.
    var catalogOwnerCheckInSwapForTest: (@Sendable () throws -> Void)?

    /// Test-Naht (B-905 PR 5a): wirft im getorten M3U-EPG-Start vor dem
    /// Schlüsselbundzugriff (`.beforeKeychain`) bzw. vor dem Anmelden der Kennung (`.beforeRegistration`).
    /// Produktiv `nil`.
    var startFailureForTest: (@Sendable (M3UEPGStartPhase) throws -> Void)?

    /// Test-Naht: ersetzt im getorten M3U-EPG-Start die echte Auftragsprüfung (`orderCheck`), etwa um eine
    /// verweigerte Anmeldung herzustellen. Produktiv `nil`.
    var orderGuardForTest: (any EPGOrderGuard)?

    func setOrderGuardForTest(_ guardOverride: (any EPGOrderGuard)?) {
        orderGuardForTest = guardOverride
    }

    func setStartFailureForTest(_ hook: (@Sendable (M3UEPGStartPhase) throws -> Void)?) {
        startFailureForTest = hook
    }

    func setOwnerCheckInSwapForTest(_ hook: (@Sendable () throws -> Void)?) {
        ownerCheckInSwapForTest = hook
    }

    func setCatalogOwnerCheckInSwapForTest(_ hook: (@Sendable () throws -> Void)?) {
        catalogOwnerCheckInSwapForTest = hook
    }

    func setFailBeforeGroupSaveForTest(_ hook: (@Sendable () throws -> Void)?) {
        failBeforeGroupSaveForTest = hook
    }

    /// Öffentlicher Konstruktor für Clients außerhalb des Moduls — analog zu `SourceRepository.make`.
    public static func make(modelContainer: ModelContainer) -> ChannelCacheRepository {
        ChannelCacheRepository(modelContainer: modelContainer)
    }

    /// Erzeugt einen eigenen Model-Actor außerhalb des UI-Executors. Views verwenden diese
    /// Variante für große, paginierte Katalog- und LiveTV-Lesewege, damit ein eventuell nötiger
    /// Bestands-Heal keine Eingaben oder Übergänge blockiert (B-547).
    public static func makeBackground(modelContainer: ModelContainer) async -> ChannelCacheRepository {
        await Task.detached(priority: .utility) {
            ChannelCacheRepository(modelContainer: modelContainer)
        }.value
    }

    /// `batchSize` (B-404): reale Provider-Playlists können zehntausende bis hunderttausende
    /// Einträge tragen — ein einziges `save()` am Ende des Insert-Loops hält den GESAMTEN neuen
    /// Kanal-Bestand als ungespeicherten Change-Set im Speicher, bevor er committet wird. Auf dem
    /// Mac (Tests/Simulator) fällt das kaum auf, auf einem physischen Gerät (v.a. tvOS, deutlich
    /// knapperes Speicherbudget) kann der Spitzenverbrauch zum Jetsam-Kill führen — und weil dabei
    /// NICHTS gespeichert wurde, bleibt die Quelle bei 0 Kanälen hängen und jeder weitere
    /// Refresh-Versuch scheitert an derselben Stelle erneut. Gleiches Muster wie die bereits
    /// gebatchte EPG-Streaming-Stufe (`replaceProgrammes(sourceID:streamingFrom:batchSize:)`).
    /// `onBatch` (B-414): meldet den kumulierten Insert-Count nach jedem Zwischen-`save()` (siehe
    /// `insertChannels`) — für ein UI-Overlay, das sonst über eine 138k-Playlist minutenlang nichts
    /// zu zeigen hätte. Rein additiv, Default `nil` ändert das bestehende Verhalten nicht.
    ///
    /// **Läuft unter dem Quellen-Schreibtor** (B-617): Der Import-Controller entsteht pro Fenster,
    /// und iOS nutzt `WindowGroup` — auf dem iPad gibt es damit zwei Controller mit je eigener
    /// Sperre und je eigener Repository-Instanz. Zwei gleichzeitige Importe derselben Quelle
    /// zerschrieben sich sonst die Batches: Beide löschen, beide fügen ein, und das Ergebnis ist
    /// eine Mischung aus zwei Playlist-Ständen. Der Zweite **wartet** und läuft danach vollständig
    /// durch — dieselbe Zusage wie bei den EPG-Schreibwegen.
    ///
    /// `playlistIdentity` (B-708): Fingerabdruck der Playlist-Adresse, an dem ein **Wechsel** der
    /// Quelle erkennbar wird. `nil` heißt „unbekannt" und lässt Abdruck wie Richtung unangetastet.
    public func replaceChannels(
        sourceID: UUID, _ channels: [CachedChannelDTO], playlistIdentity: String? = nil,
        batchSize: Int = 2000, onBatch: (@Sendable (Int) -> Void)? = nil
    ) async throws {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                try requireSourceRow(sourceID)
                try replaceChannelsLocked(
                    sourceID: sourceID, channels, playlistIdentity: playlistIdentity,
                    batchSize: batchSize, onBatch: onBatch
                )
            }
        }
    }

    private func replaceChannelsLocked(
        sourceID: UUID, _ channels: [CachedChannelDTO], playlistIdentity: String?,
        batchSize: Int, onBatch: (@Sendable (Int) -> Void)?
    ) throws {
        if channels.contains(where: { $0.kind == .live }) {
            try normalizeLegacyProgrammeIDs(sourceID: sourceID)
        }
        // **B-708: VOR dem ersten Einfügen**, und diese Reihenfolge ist die ganze Mechanik. Nur
        // jetzt steht der bisherige Bestand noch vollständig da; eine Zeile später verglichen sich
        // die frischen Zeilen mit sich selbst, und kein Titel wäre je neu.
        let vorbestand = try firstSeenStamps(
            sourceID: sourceID, playlistIdentity: playlistIdentity,
            limit: Self.firstSeenStampLimit
        )
        let jetzt = Date.now
        let stempel = vorbestand.map { FirstSeenStamping(stamps: $0, now: jetzt) }
        // B-726: derselbe Augenblick, dieselbe Begründung — nur auf dem Serien-Verzeichnis statt
        // auf den Episodennamen. Der eigene Weg ist nötig, weil der Titel-Stempel oben bei beiden
        // Testquellen über seinem Deckel liegt und dort nie greift (Begründung ausführlich in
        // `ChannelCacheRepository+SeriesFirstSeen.swift`). **Ein** Zeitpunkt für beide Stempel:
        // Zwei getrennte `.now` wären zwei minimal verschiedene Wahrheiten über denselben Import.
        let serienVorbestand = try seriesFirstSeenStamps(
            sourceID: sourceID, playlistIdentity: playlistIdentity,
            limit: Self.seriesFirstSeenStampLimit
        )
        let serienStempel = serienVorbestand.map {
            SeriesFirstSeenStamping(stamps: $0, now: jetzt)
        }
        // B-726 PR2, Schritt E: außerhalb der Transaktion, VOR dem Staging — dieselbe Begründung
        // wie beim Waisen-Räumen in Phase ① des Umschwenks. Nur die abgelaufenen Zeilen; ein
        // Playlist-Wechsel räumt seit 2026-08-23 nicht mehr sofort (Begründung an
        // `pruneExpiredSeriesEpisodeMemory`). Nur der ungescopte (M3U-)Pfad kennt Episoden-
        // Erinnerung; die kind-gescopte Xtream-Überladung bleibt unangetastet.
        try pruneExpiredSeriesEpisodeMemory(sourceID: sourceID, now: jetzt)
        // B-612 PR 2: Kein Vorab-Löschen mehr. Der neue Bestand entsteht unsichtbar unter einer
        // Staging-Generation, und erst der Umschwenk am Ende macht ihn sichtbar — der bisherige
        // Katalog bleibt bis dahin vollständig da. Damit entfällt auch die B-609-Entwertung: Das
        // Fenster, in dem ein Verzeichnis ohne Episoden stehen konnte, existiert nicht mehr.
        // B-708: derselbe Umschwenk, zusätzlich mit dem Fingerabdruck der Playlist-Adresse. Er
        // wird im selben `save()` wie der Umschwenk geschrieben, damit Katalog und Abdruck nie
        // auseinanderlaufen können. Ausgelagert (T-007, SwiftLint `function_body_length`) nach
        // `ChannelCacheRepository+SeriesEpisodeMemory.swift`, weil der Umschwenk seit B-726 PR2
        // untrennbar mit der Episoden-Erinnerung verdrahtet ist.
        try swapCatalogGenerationWithEpisodeMemory(
            sourceID: sourceID, channels, playlistIdentity: playlistIdentity,
            inputs: CatalogSwapInputs(
                batchSize: batchSize, onBatch: onBatch, stempel: stempel, serienStempel: serienStempel,
                jetzt: jetzt
            )
        )
    }

    /// Kind-getrenntes Replace: löscht nur die vorhandenen Einträge der `sourceID` **dieses**
    /// `kind` und fügt `channels` neu ein — Einträge anderer Kinds derselben Quelle bleiben
    /// unangetastet. Aufrufer-Disziplin: `channels` müssen selbst schon `kind` gesetzt haben
    /// (wird hier nicht validiert) — gedacht für `SourceImporter`, der Live/VOD/Serien
    /// unabhängig voneinander erhält, wenn eine Stufe transient fehlschlägt. `batchSize` siehe
    /// Doc der ungescopten Überladung oben.
    /// `onBatch` siehe Doc der ungescopten Überladung oben.
    /// Läuft unter demselben Tor wie die ungescopte Überladung (B-617) — auch die kind-getrennten
    /// Stufen eines Xtream-Imports dürfen sich nicht mit einem zweiten Lauf verschränken.
    public func replaceChannels(
        sourceID: UUID, kind: ChannelKind, _ channels: [CachedChannelDTO], batchSize: Int = 2000,
        onBatch: (@Sendable (Int) -> Void)? = nil
    ) async throws {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                try requireSourceRow(sourceID)
                try replaceChannelsLocked(
                    sourceID: sourceID, kind: kind, channels, batchSize: batchSize, onBatch: onBatch
                )
            }
        }
    }

    /// Trägt mindestens ein Live-Sender dieser Lieferung eine Sendernummer? (B-893 PR 3)
    static func containsLiveChannelNumbers(_ channels: [CachedChannelDTO]) -> Bool {
        channels.contains { $0.kind == .live && $0.channelNumber != nil }
    }

    private func replaceChannelsLocked(
        sourceID: UUID, kind: ChannelKind, _ channels: [CachedChannelDTO], batchSize: Int,
        onBatch: (@Sendable (Int) -> Void)?
    ) throws {
        if kind == .live {
            try normalizeLegacyProgrammeIDs(sourceID: sourceID)
        }
        // B-612 PR 2, kind-gescopt: Erst dieser Umbau macht die dokumentierte Zusage dieser
        // Überladung — „eine vorübergehend scheiternde Stufe verliert die anderen nicht" — auch
        // INNERHALB einer Stufe wahr. Bisher war der alte Bestand dieser Art beim Scheitern
        // bereits gelöscht.
        // B-893 PR 3: Nur der Live-Umschwenk berührt die Nummern-Flagge (auch zurück auf `false`).
        let hasChannelNumbers = kind == .live && Self.containsLiveChannelNumbers(channels)
        try withCatalogGenerationSwap(
            sourceID: sourceID, scopedKind: kind,
            metaUpdate: kind == .live ? { $0.liveHasChannelNumbers = hasChannelNumbers } : nil
        ) { generation in
            try insertChannels(
                channels, sourceID: sourceID, generation: generation,
                batchSize: batchSize, onBatch: onBatch
            )
            // Kind-gescopt: nur die Gruppen-Zeilen DIESES `kind` — Gruppen anderer Kinds derselben
            // Quelle bleiben unangetastet (analog zum Kanal-Replace).
            try replaceChannelGroups(
                sourceID: sourceID, scopedKind: kind, channels: channels, generation: generation
            )
            // B-425: greift nur bei `.series`-Replace, andere Kinds lassen das Verzeichnis stehen.
            // **Ohne Erst-Sichtungs-Stempel, und das ist kein Versehen** (B-726): Diese Überladung
            // bedient ausschließlich den Xtream-Weg (`SourceImporter+Xtream`), und Xtream-Serien
            // sind eine Zeile pro Serie — sie erzeugen gar keine Verzeichnis-Zeilen und tragen ein
            // echtes Anbieterdatum. Ihr fehlt zudem der Playlist-Fingerabdruck, ohne den ein
            // Vergleich mit dem Vorbestand nichts belegen könnte.
            try replaceSeriesDirectory(
                sourceID: sourceID, scopedKind: kind, channels: channels, generation: generation
            )
        }
    }

    /// Quellenweiter Zähler — seit B-612 die **Summe der drei kind-getrennten Zähler**.
    ///
    /// Der frühere eine Fetch über alle Arten ist nicht mehr möglich: Jede Art trägt ihren eigenen
    /// Sichtbarkeits-Marker (die Stufen eines Imports schwenken einzeln um), und ein Prädikat kann
    /// nur einen Generationswert binden. Drei Zähler statt einem sind hier unkritisch — jeder läuft
    /// über denselben Index, nur mit engerem Präfix.
    public func channelCount(sourceID: UUID) throws -> Int {
        try ChannelKind.allCases.reduce(0) { total, kind in
            try total + channelCount(sourceID: sourceID, kind: kind)
        }
    }

    /// Kind-getrennter Kanal-Zähler: zählt nur die SICHTBAREN Kanäle der `sourceID` mit exakt
    /// diesem `kind`. Ohne den Generationsfilter zählte er während eines Imports alten und neuen
    /// Bestand zusammen.
    public func channelCount(sourceID: UUID, kind: ChannelKind) throws -> Int {
        try ChannelFetch.readConsistently(
            sourceID: sourceID, kind: kind, in: modelContext
        ) { activeGeneration in
            try modelContext.fetchCount(ChannelFetch.visible(
                scope: ChannelFetch.Scope(
                    sourceID: sourceID, kind: kind, activeGeneration: activeGeneration
                )
            ))
        }
    }

    /// Räumt bei einer Quellen-Löschung den GESAMTEN lokalen Cache dieser Quelle — Kanäle UND
    /// Programme (EPG). Ohne diese Methode blieben nach `SourceRepository.delete(id:)` verwaiste
    /// `CachedChannel`/`CachedProgramme`-Zeilen liegen (nur lose über `sourceID` verknüpft, kein
    /// `@Relationship`/Cascade) — Home/Grids/Live zeigten weiter Geister-Einträge der gelöschten
    /// Quelle. Muster: bestehende `deleteExisting…(sourceID:)`-Pfade + abschließendes `save()`.
    /// Anders als `deleteExistingProgrammes(sourceID:)` (Import-Replace-Pfad) werden HIER keine
    /// `sourceID == nil`-Altzeilen mitgeräumt — das ist ein anderer, quellen-übergreifender
    /// Aufräum-Zweck (siehe dortiger Kommentar) und gehört nicht in eine gezielte Quellen-Löschung.
    /// Räumt zusätzlich den lokalen „zuletzt aktualisiert"-Zeitstempel (B-409, `CachedSourceMeta`)
    /// — siehe `ChannelCacheRepository+SourceMeta.swift`.
    /// Läuft unter demselben Tor wie die EPG-Schreibwege: Sonst könnte diese
    /// Löschung die Staging-Zeilen eines laufenden Imports wegräumen, und der Import schwenkte danach
    /// auf eine unvollständig gewordene Generation um. Landet sie hinter einem laufenden Import in der
    /// Schlange, räumt sie anschließend auch dessen frische Generation mit ab — die richtige
    /// Endordnung, ohne Zusatzcode.
    ///
    /// **Der frühere Vorbehalt ist mit B-616 erledigt:** Bis dahin konnte die EPG-Stufe nach einer
    /// Löschung während der Kanal-Stufe das freie Tor betreten und eine Generation für eine
    /// gelöschte Quelle schreiben — unsichtbar, aber nie heilend, weil der nächste Import dieser
    /// `sourceID` nicht mehr kommt. Seither prüft **jeder** Schreibweg unter dem Tor die Existenz
    /// der Quelle (`requireSourceRow`); die Prüfung sitzt an der Mutation und nicht am Auslöser.
    ///
    /// **B-906 PR A (Plan 9b, Zeile 19):** Mit `proceed` wird die Freigabe **im Tor nach dem Warten** und
    /// unmittelbar vor der Mutation gefragt; verweigert wirft `ParentalSensitiveRefusal`, nichts wird
    /// geräumt.
    ///
    /// Rückgabe (Zeile 24): `true` nur, wenn vor der Räumung nachweislich Zeilen der Quelle vorhanden
    /// waren und die Räumung gelang; `false` ist ein Nicht-Ereignis und nie ein verbindlicher Beginn.
    @discardableResult
    public func removeAll(sourceID: UUID, proceed: SourceWriteProceed? = nil) async throws -> Bool {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                if let proceed, await !proceed() { throw ParentalSensitiveRefusal(area: .sourceManagement) }
                let hadRows = try holdsRows(sourceID: sourceID)
                try removeAllLocked(sourceID: sourceID)
                return hadRows
            }
        }
    }

    /// Ob irgendeine von `removeAllLocked` geräumte Tabelle Zeilen dieser Quelle hält. Ein übersehener
    /// Fall wäre ungefährlich (nur eine erneute Freigabeprüfung), ein erfundener nicht — deshalb zählt
    /// hier nur, was gezählt wurde.
    private func holdsRows(sourceID: UUID) throws -> Bool {
        let counts = [
            try modelContext.fetchCount(FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.sourceID == sourceID })),
            try modelContext.fetchCount(FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == sourceID })),
            try modelContext.fetchCount(FetchDescriptor<CachedEPGChannelName>(predicate: #Predicate { $0.sourceID == sourceID })),
            try modelContext.fetchCount(FetchDescriptor<CachedEPGChannelIcon>(predicate: #Predicate { $0.sourceID == sourceID })),
            try modelContext.fetchCount(FetchDescriptor<CachedEPGChannelList>(predicate: #Predicate { $0.sourceID == sourceID })),
            try modelContext.fetchCount(FetchDescriptor<CachedChannelGroup>(predicate: #Predicate { $0.sourceID == sourceID })),
            try modelContext.fetchCount(FetchDescriptor<CachedSeries>(predicate: #Predicate { $0.sourceID == sourceID })),
            try modelContext.fetchCount(FetchDescriptor<CachedSeriesDerivation>(predicate: #Predicate { $0.sourceID == sourceID })),
            try modelContext.fetchCount(FetchDescriptor<CachedSeriesEpisodeMemory>(predicate: #Predicate { $0.sourceID == sourceID })),
            try modelContext.fetchCount(FetchDescriptor<CachedProviderDetail>(predicate: #Predicate { $0.sourceID == sourceID })),
            try modelContext.fetchCount(FetchDescriptor<CachedSeriesEpisodeList>(predicate: #Predicate { $0.sourceID == sourceID })),
            try modelContext.fetchCount(FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })),
            try modelContext.fetchCount(FetchDescriptor<TitleVersionChoice>(predicate: #Predicate { $0.sourceID == sourceID }))
        ]
        return counts.contains { $0 > 0 }
    }

    /// Schritte der Quellen-Löschung — nur für die Beobachtung im Test (`removalObserverForTest`).
    enum RemovalPhase: Sendable { case markersInvalidated, rowsDeleted, groupsDeleted }

    /// Test-Seam (B-908 A1): wird nach jeder Phase von `removeAllLocked` gerufen, damit ein Test
    /// zwischen den Phasen aus einem zweiten Kontext lesen kann. Produktiv `nil`.
    var removalObserverForTest: (@Sendable (RemovalPhase) -> Void)?

    func setRemovalObserverForTest(_ observer: (@Sendable (RemovalPhase) -> Void)?) {
        removalObserverForTest = observer
    }

    /// Setzt die drei Katalog-Marker aller Meta-Zeilen der Quelle auf `nil` und speichert sofort
    /// (B-908 A1). Danach liefert jede Lesung nur noch Zeilen ohne Generation.
    func invalidateCatalogMarkers(sourceID: UUID) throws {
        let rows = try modelContext.fetch(FetchDescriptor<CachedSourceMeta>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        var changed = false
        for meta in rows {
            for kind in ChannelKind.allCases where meta.activeChannelGeneration(for: kind) != nil {
                meta.setActiveChannelGeneration(nil, for: kind)
                changed = true
            }
        }
        if changed { try modelContext.saveUnlessResetting() }
    }

    func removeAllLocked(sourceID: UUID) throws {
        // **Reihenfolge ist Schutz, nicht Kosmetik (B-908 A1).** Die Löschung läuft auf Store-Ebene und
        // wirkt je Schritt sofort; ein Leser auf einem anderen Kontext kann zwischen zwei Schritten
        // lesen. Gruppenzeilen vor Kanälen oder Serien zu löschen ließe die Erwachsenen-Erkennung
        // stumm offen, während die Zeilen noch sichtbar sind.
        // 1. **Marker zuerst unwirksam:** Mit `nil` fragt jede Lesung nur noch Zeilen ohne Generation
        //    ab — alles Gestempelte ist sofort unsichtbar. Die Meta-Zeile selbst bleibt bis zuletzt
        //    stehen: Sie ist der Quellen-Index der Waisen-Räumung (`removeCachesForDeletedSources`);
        //    bräche diese Löschung nach einer gelöschten Meta-Zeile ab, fände niemand die Reste.
        try invalidateCatalogMarkers(sourceID: sourceID)
        removalObserverForTest?(.markersInvalidated)
        // 2. **Zeilen vor Gruppen:** Auch ungestempelte Altbestände (Generation `nil`) bleiben ohne
        //    Marker sichtbar; sie verschwinden, bevor ihre Gruppenzeilen es tun.
        try deleteExistingChannels(sourceID: sourceID)
        // B-425: Serien-Verzeichnis mit abräumen — sonst blieben Geister-Serien-Karten stehen.
        try deleteExistingSeries(sourceID: sourceID)
        removalObserverForTest?(.rowsDeleted)
        // 3. Gruppen: erst jetzt, wenn keine Zeile mehr zu beurteilen ist.
        try deleteExistingChannelGroups(sourceID: sourceID)
        removalObserverForTest?(.groupsDeleted)
        try modelContext.delete(model: CachedProgramme.self, where: #Predicate { $0.sourceID == sourceID })
        try deleteEPGChannelNames(sourceID: sourceID)
        // B-904 Weg 6: Senderlogos der Quelle.
        try deleteEPGChannelIcons(sourceID: sourceID)
        // B-905 Stufe 2: Kennungslisten der Quelle.
        try deleteEPGChannelLists(sourceID: sourceID)
        // B-503: Ableitungs-Stempel mit räumen — eine später neu angelegte Quelle erbt sonst
        // fälschlich einen aktuellen Stempel für ihren noch ungeheilten Bestand.
        try removeDerivationVersion(sourceID: sourceID)
        // B-726 PR 1: Episoden-Erinnerung mit räumen — sonst wirkt ein alter Erinnerungsrest nach
        // einer Quellen-Neuanlage in einen anderen Katalog hinein (siehe Typ-Doku).
        try removeSeriesEpisodeMemory(sourceID: sourceID)
        // B-822 PR 4: Anbieter-Beschreibungen der Quelle mit räumen — Store-Bulk-Delete wie alle
        // Nachbarn (materialisiert nichts, also ohne Seitenschnitt gedeckelt).
        try modelContext.delete(model: CachedProviderDetail.self, where: #Predicate { $0.sourceID == sourceID })
        // B-823: gespeicherte Folgenlisten der Quelle mit räumen.
        try removeSeriesEpisodeLists(sourceID: sourceID)
        // B-905 PR 5a: gemerkte Kopf-Adresse der Playlist (Geheimnis, Schlüsselbund) mit räumen. Läuft unter
        // dem Quellen-Tor, in dem auch der Kopf-Abgleich schreibt (`beginM3UEPGStage`).
        forgetHeaderAddress(sourceID: sourceID)
        // B-908 P3: gemerkte Fassungen der Quelle mit räumen — sonst zeigte der Anker einer neu
        // angelegten Quelle mit gleicher Kennung auf eine fremde Fassung.
        try modelContext.delete(model: TitleVersionChoice.self, where: #Predicate { $0.sourceID == sourceID })
        try removeSourceMeta(sourceID: sourceID)
        try modelContext.saveUnlessResetting()
        // B-904 Nachtrag A1: erst nach dem erfolgreichen `save()` — Abnehmer mit gemerkten
        // Senderlogos dieser Quelle verwerfen sie.
        ProgrammeGenerationEvents.post(sourceID: sourceID)
    }

    /// Sendable-Snapshots aller SICHTBAREN Kanäle einer Quelle — für Aufrufer außerhalb der UI
    /// (z.B. Tests). Wie beim Zähler drei kind-gescopte Lesungen statt einer über alle Arten
    /// (B-612, Begründung an `ChannelFetch.visible`); dieselbe Politik wie `programmes(sourceID:)`.
    ///
    /// **Die Reihenfolge ist damit nach Art gruppiert** statt in Store-Ordnung. Zugesichert war sie
    /// nie — die frühere Ordnung war die der Datenbank, nicht die eines Vertrags.
    public func channels(sourceID: UUID) throws -> [CachedChannelSnapshot] {
        try ChannelKind.allCases.flatMap { kind in
            try ChannelFetch.readConsistently(
                sourceID: sourceID, kind: kind, in: modelContext
            ) { activeGeneration in
                try modelContext.fetch(ChannelFetch.visible(
                    scope: ChannelFetch.Scope(
                        sourceID: sourceID, kind: kind, activeGeneration: activeGeneration
                    )
                )).map { CachedChannelSnapshot(copying: $0) }
            }
        }
    }

    /// Sendable-Snapshots aller Sendungen einer Quelle — für Aufrufer außerhalb der UI (z.B. Tests).
    public func programmes(sourceID: UUID) throws -> [CachedProgrammeSnapshot] {
        // B-600: nur die SICHTBARE Generation — ein Snapshot, der Reste abgebrochener Läufe
        // mitliefert, wäre für Aufrufer und Tests gleichermaßen irreführend. Die Nachprüfung schützt
        // gegen einen Umschwenk zwischen Marker- und Zeilen-Abfrage; dieselbe Politik wie in
        // `ProgrammeStore` (dort begründet).
        try ProgrammeFetch.readConsistently(sourceID: sourceID, in: modelContext) { activeGeneration in
            try modelContext.fetch(
                ProgrammeFetch.allVisible(sourceID: sourceID, activeGeneration: activeGeneration)
            ).map {
                CachedProgrammeSnapshot(
                    channelTvgID: $0.channelTvgID,
                    title: $0.title,
                    desc: $0.desc,
                    start: $0.start,
                    stop: $0.stop,
                    sourceID: $0.sourceID
                )
            }
        }
    }

    /// Bulk-Delete auf Store-Ebene — materialisiert die zu löschenden Datensätze NICHT (bei
    /// hunderttausenden EPG-Einträgen würde ein fetch+Einzel-delete den konstanten Speicher des
    /// Streaming-Imports zunichtemachen).
    private func deleteExistingChannels(sourceID: UUID) throws {
        try modelContext.delete(model: CachedChannel.self, where: #Predicate { $0.sourceID == sourceID })
    }

    /// `#Predicate` kann keine Enums vergleichen (siehe `SourceRepository.existingDuplicateID`) —
    /// `kindRaw` wird deshalb VOR dem Predicate an eine lokale String-Konstante gebunden.
    private func deleteExistingChannels(sourceID: UUID, kind: ChannelKind) throws {
        let kindRaw = kind.rawValue
        try modelContext.delete(
            model: CachedChannel.self,
            where: #Predicate { $0.sourceID == sourceID && $0.kindRawValue == kindRaw }
        )
    }
}

// MARK: - Einzel-Lookup fuer Deep Links (B-747 PR 1)

extension ChannelCacheRepository {
    /// Gezielter Einzeltreffer für die Deep-Link-Auflösung von der tvOS-Bühne: dieselbe
    /// Sichtbarkeits-Politik wie `channels(sourceID:)` (nur die aktive Generation), aber
    /// indexgestützt mit `fetchLimit = 1` statt einer materialisierten Volliste — Regel 7
    /// verbietet es, für einen einzelnen Klick fünfzigtausend Zeilen zu laden.
    ///
    /// `nil` heißt für den Aufrufer „verwerfen": Der Link zeigt auf etwas, das der lokale
    /// Katalog (dieser Quelle, dieser Art, dieser Generation) nicht kennt.
    public func channelSnapshot(
        sourceID: UUID, streamID: String, kind: ChannelKind
    ) throws -> CachedChannelSnapshot? {
        try ChannelFetch.readConsistently(
            sourceID: sourceID, kind: kind, in: modelContext
        ) { activeGeneration in
            let kindRaw = kind.rawValue
            let generation: UUID? = activeGeneration
            var descriptor = FetchDescriptor<CachedChannel>(
                predicate: #Predicate<CachedChannel> {
                    $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                        && $0.generation == generation && $0.streamID == streamID
                }
            )
            descriptor.fetchLimit = 1
            return try modelContext.fetch(descriptor).first.map { CachedChannelSnapshot(copying: $0) }
        }
    }
}
