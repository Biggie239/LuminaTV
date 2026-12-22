import Foundation
import SwiftData
import IPTVModels

/// Gruppen-Summe für die LiveTV-Gruppen-Navigation (B-415 — Datenschicht; die Gruppen-UI selbst
/// baut auf dieser API auf). `groupTitle == nil` ist der „Ohne Gruppe"-Sammel-
/// Bucket.
public struct ChannelGroupSummary: Sendable, Equatable, Identifiable {
    /// Stabile Identität einer Kategorie-Zeile (B-849): Quelle + Titel. Eindeutig, weil
    /// `ChannelGroupDirectory.groups(sourceIDs:kind:)` je Quelle nach Titel zusammenfasst und
    /// leere Titel auf `nil` faltet. Anders als die Listenposition bleibt sie über Filter-,
    /// Sortier- und Nachladevorgänge hinweg dieselbe.
    public struct GroupID: Hashable, Sendable {
        public let sourceID: UUID
        public let groupTitle: String?
    }

    public var id: GroupID { GroupID(sourceID: sourceID, groupTitle: groupTitle) }

    public let sourceID: UUID
    public let groupTitle: String?
    public let channelCount: Int
    /// Siehe `CachedChannelGroup.adultChannelCount` — 0 heißt „unbekannt", nicht „jugendfrei".
    public let adultChannelCount: Int
    /// B-834: Die Kategorie trägt einen Stern. `groups(sourceIDs:kind:)` setzt das Flag, ändert
    /// aber NICHT die alphabetische Reihenfolge — die Kategorie-Übersichten ziehen Favoriten
    /// selbst nach vorn (`ChannelCacheRepository.favoritesFirst`), alle anderen Aufrufer
    /// (Zapper, Entdecken, Hero) behalten ihre Ordnung.
    public let isFavorite: Bool
    /// B-876: Die Kategorie ist gesperrt, die Sitzung aber offen — sie erscheint dann mit
    /// Schloss-Symbol („gesperrt"). Nur `groups(…locks:)` setzt das Flag; sonst immer `false`.
    public let isLocked: Bool
    /// B-906 PR C: Die Kategorie gilt als **Erwachsenen-Kategorie erkannt** — die Entscheidung der
    /// Gruppenabfrage über den gefalteten Schlüssel (alle Gruppenzeilen, auch verworfene Duplikate;
    /// `nil` und `""` sind derselbe Eimer), dieselbe Menge, nach der Lesefilter und Übersicht urteilen.
    /// Unabhängig von einer Freigabe (die „Schloss schließen" anhand der Erkennung zurücknimmt).
    /// Ist die Erkennung im Sperrstand aus (`needsAdultDetection == false`), wird nichts erkannt und es
    /// bleibt `false`. Nur `groupListing(…)` setzt es; sonst immer `false`.
    public let isRecognized: Bool

    public init(
        sourceID: UUID, groupTitle: String?, channelCount: Int, adultChannelCount: Int = 0,
        isFavorite: Bool = false, isLocked: Bool = false, isRecognized: Bool = false
    ) {
        self.isRecognized = isRecognized
        self.sourceID = sourceID
        self.groupTitle = groupTitle
        self.channelCount = channelCount
        self.adultChannelCount = adultChannelCount
        self.isFavorite = isFavorite
        self.isLocked = isLocked
    }
}

/// Gedeckelte Lese-API auf dem `.live`-Kanal-Bestand — Wurzel-Fix für B-410 (AttributeGraph-
/// Crash): reale Playlists liefern bis zu 138k `.live`-Einträge; der LiveTV-Tab darf sie nie
/// ungedeckelt in eine einzige Liste ziehen. `liveGroups` liefert die Übersicht (eine Zeile pro
/// Gruppe), `liveChannels` liefert je Gruppe ein paginiertes Fenster.
///
/// **Architektur-Entscheid (B-415, nach gemessenem Fehlschlag der Read-Time-Variante):** ein
/// Read-Time-Scan über den vollen `.live`-Bestand (auch mit `propertiesToFetch`-Spalten-
/// Beschränkung) blieb bei 50k Zeilen im 2-10s-Bereich — weit über dem 1s-Budget. Die Gruppen-
/// Summen werden deshalb beim SCHREIBEN vorberechnet (`ChannelCacheRepository.replaceChannels`
/// pflegt `CachedChannelGroup` aus den ohnehin im Speicher liegenden DTOs mit, kein Extra-Scan)
/// und hier nur noch gelesen — die Gruppen-Tabelle ist O(Gruppen), nicht O(Kanäle).
extension ChannelCacheRepository {
    /// Dünner `.live`-Wrapper um `groups(sourceIDs:kind:)` — Ursprungs-API von B-415 (der
    /// LiveTV-Tab-Crash war der Auslöser), bleibt für Bestands-Aufrufer/-Tests unverändert.
    public func liveGroups(sourceIDs: [UUID], locks: ContentLockScope) async throws -> [ChannelGroupSummary] {
        try await groups(sourceIDs: sourceIDs, kind: .live, locks: locks)
    }

    /// Dünner `.live`-Wrapper um `channels(sourceID:kind:groupTitle:limit:offset:)` — siehe
    /// `liveGroups`-Doc.
    public func liveChannels(
        sourceID: UUID, groupTitle: String?, limit: Int, offset: Int = 0
    ) throws -> [CachedChannelSnapshot] {
        try channels(sourceID: sourceID, kind: .live, groupTitle: groupTitle, limit: limit, offset: offset)
    }

    /// Anzahl Kanäle EINES `kind` je (sourceID, groupTitle) über die übergebenen Quellen —
    /// alphabetisch nach `groupTitle` sortiert (`nil`/„Ohne Gruppe" zuerst). Liest NUR die
    /// vorberechnete `CachedChannelGroup`-Tabelle (trivial schnell) — mit einer Ausnahme: siehe
    /// Selbstheilung. Kind-generalisierte Fassung von B-415s ursprünglich `.live`-only benannter
    /// API (B-410 Teil 2): `SourceChannelListView` braucht dieselbe Deckelung auch für VOD/Serien
    /// einer Quelle — `liveGroups` deckte absichtlich nur den LiveTV-Tab ab (Ursprungsscope).
    ///
    /// **Selbstheilung für Bestands-Installationen:** Quellen, die VOR der Einführung von
    /// `CachedChannelGroup` importiert wurden, tragen Kanäle ohne passende Gruppen-Zeilen. Für
    /// jede angefragte `sourceID` OHNE vorhandene Gruppen-Zeile dieses `kind` wird einmalig
    /// `heal(sourceID:kind:)` gefahren (voller Scan dieser EINEN Quelle/dieses `kind`, gruppiert,
    /// als `CachedChannelGroup` persistiert) — jeder Folgeaufruf trifft danach den schnellen Pfad.
    ///
    /// **Jugendschutz (B-876, Schicht B):** `locks` hat bewusst **keinen Vorgabewert** — der Compiler
    /// zwingt jede Aufrufstelle zur Entscheidung. Gesperrte Kategorien (gesperrt + erkannt −
    /// freigegeben) fehlen in der Rückgabe; im Zustand „alles gesperrt" ist sie leer. Das Erkennen
    /// läuft auf denselben Gruppenzeilen derselben Generation, die ohnehin gelesen werden — keine
    /// zusätzliche Abfrage, und mit `.off` auch kein zusätzlicher Rechenschritt.
    public func groups(
        sourceIDs: [UUID], kind: ChannelKind, locks: ContentLockScope
    ) async throws -> [ChannelGroupSummary] {
        try await groupListing(sourceIDs: sourceIDs, kind: kind, locks: locks).summaries
    }

    /// Wie `groups(sourceIDs:kind:locks:)`, dazu die Auskunft, ob der Sperrstand etwas verborgen
    /// hat (`ChannelGroupListing.hasLockedContent`) — ohne Namen oder Zahlen des Verborgenen.
    public func groupListing(
        sourceIDs: [UUID], kind: ChannelKind, locks: ContentLockScope
    ) async throws -> ChannelGroupListing {
        // „Alles gesperrt": nichts wird gelesen, nichts geheilt. Die Antwort steht fest.
        if case .lockEverything = locks.snapshot {
            return ChannelGroupListing(summaries: [], hasLockedContent: true)
        }
        guard !sourceIDs.isEmpty else { return ChannelGroupListing(summaries: [], hasLockedContent: false) }
        var seen = Set<UUID>()
        let uniqueSourceIDs = sourceIDs.filter { seen.insert($0).inserted }
        let visible = Set(uniqueSourceIDs)

        let detectsAdult = locks.needsAdultDetection
        let (existingRaw, readAdultKeys) = try Self.readGroupRows(
            in: modelContext, sourceIDs: uniqueSourceIDs, kind: kind, detectsAdult: detectsAdult
        )
        var adultKeys = readAdultKeys
        // Defensive Deduplizierung: zwei parallele `groups()`-
        // Aufrufe auf FRISCHEN `ChannelCacheRepository`-Instanzen (je ein eigener `ModelContext`
        // desselben Containers, z.B. `LiveListScreen` + `SourceChannelListView` beim App-Start)
        // können denselben unversorgten Bestand beide als „noch nicht geheilt" lesen und parallel
        // heilen — trotz des idempotenten Schreib-Fixes in `heal(sourceID:kind:)` bleibt ein enges
        // Zeitfenster für doppelte `CachedChannelGroup`-Zeilen (siehe dortiger Kommentar). Der
        // Lesepfad fasst deshalb defensiv NACH `groupTitle` zusammen, statt blind jede Zeile als
        // eigene Summe zu zählen — verhindert doppelte `ForEach`-IDs in der UI, auch wenn die
        // Tabelle (aus welchem Grund auch immer) doppelte Zeilen enthält.
        let existing = Self.deduplicated(existingRaw)

        let coveredSourceIDs = Set(existing.map(\.sourceID))
        var summaries = existing
        for sourceID in uniqueSourceIDs where !coveredSourceIDs.contains(sourceID) {
            let healed = try await heal(sourceID: sourceID, kind: kind)
            if detectsAdult { adultKeys.formUnion(AdultGroupKeys.adultKeys(from: healed, kind: kind)) }
            summaries.append(contentsOf: healed)
        }

        // B-563: Anbieter können Kategorien mit `###` markieren. Sie bleiben für einen späteren
        // Refresh im Cache, sind aber an diesem gemeinsamen Einstiegspunkt für jede Oberfläche
        // unsichtbar (Tab-Gruppenlisten, Quellen-Kanalliste, Home-Entdecken, Zähler).
        summaries.removeAll { !ChannelGroupVisibility.isVisibleGroupTitle($0.groupTitle) }

        // B-426: manuell ausgeblendete Kategorien ebenfalls vor der Rückgabe filtern.
        // Der Aktor-Kontext sieht das volle Schema (synced + local teilen den Container).
        let hidden = try hiddenGroupKeys(kind: kind, visibleSourceIDs: visible)
        if !hidden.isEmpty {
            summaries.removeAll {
                hidden.contains(HiddenGroupKey(sourceID: $0.sourceID, kind: kind, groupTitle: $0.groupTitle))
            }
        }

        // B-834: Stern-Flag NACH dem Hidden-Filter — Ausblenden gewinnt, eine versteckte
        // Favoritin erscheint nicht (und kehrt nach `unhide` mit Stern zurück). Die Ordnung
        // bleibt rein alphabetisch.
        let favorites = try favoriteGroupKeys(kind: kind, visibleSourceIDs: visible)
        if !favorites.isEmpty {
            summaries = summaries.map { summary in
                guard favorites.contains(FavoriteGroupKey(
                    sourceID: summary.sourceID, kind: kind, groupTitle: summary.groupTitle
                )) else { return summary }
                return ChannelGroupSummary(
                    sourceID: summary.sourceID, groupTitle: summary.groupTitle,
                    channelCount: summary.channelCount, adultChannelCount: summary.adultChannelCount,
                    isFavorite: true
                )
            }
        }

        // B-876: Sperre NACH dem Ausblenden — Ausblenden gewinnt (die Sperre bleibt gespeichert,
        // eine ausgeblendete gesperrte Kategorie erzeugt kein „Gesperrte Inhalte anzeigen").
        // Mit `.off` ist das ein einziger Vergleich ohne Rechenschritt.
        let listing = ChannelGroupLockFilter.apply(
            to: summaries, kind: kind, adultKeys: adultKeys, scope: locks
        )
        return ChannelGroupListing(
            summaries: listing.summaries.recognized(kind: kind, adultKeys: detectsAdult ? adultKeys : [])
                .sorted(by: Self.groupSummaryIsOrderedBefore),
            hasLockedContent: listing.hasLockedContent
        )
    }

    /// Liest die Gruppenzeilen je Quelle — und, wenn der Sperrstand die Erkennung braucht, bildet
    /// daraus **in derselben Abfrage** (also derselben Generation) die Erwachsenen-Schlüssel.
    ///
    /// Seit B-906 statisch und modulintern, damit auch `HiddenGroupRepository` (Sammel-Schreiben)
    /// dieselbe Lesung mit dem Kontext seines eigenen Aktors nutzt. Das Verhalten ist unverändert.
    static func readGroupRows(
        in modelContext: ModelContext, sourceIDs: [UUID], kind: ChannelKind, detectsAdult: Bool
    ) throws -> ([ChannelGroupSummary], Set<HiddenGroupKey>) {
        // **Eine Abfrage je Quelle statt einer über alle (B-612).** Jede Quelle trägt ihren
        // eigenen Marker; ein Prädikat kann aber nur EINEN Generationswert binden. Der frühere
        // Sammel-Fetch mit anschließendem Swift-Filter ist damit nicht mehr möglich. Die
        // Mehrkosten sind vernachlässigbar — einstellig viele Quellen, und diese Tabelle hält
        // eine Zeile je Gruppe statt je Kanal.
        //
        // Die Nachprüfung ist hier kein Luxus: Käme durch einen Umschwenk mitten im Lesen eine
        // leere Antwort zurück, hielte der Abgleich unten die Quelle für „unversorgt" und stieße
        // eine überflüssige Heilung an — einen vollen Kanal-Scan, ausgerechnet während eines
        // laufenden Imports.
        var existingRaw: [ChannelGroupSummary] = []
        var adultKeys = Set<HiddenGroupKey>()
        for sourceID in sourceIDs {
            let rows = try ChannelFetch.readConsistently(
                sourceID: sourceID, kind: kind, in: modelContext
            ) { activeGeneration in
                try modelContext.fetch(ChannelGroupFetch.ofSource(
                    sourceID: sourceID, kind: kind, generation: activeGeneration
                ))
            }
            if detectsAdult {
                adultKeys.formUnion(AdultGroupKeys.adultKeys(from: rows, sourceID: sourceID, kind: kind))
            }
            existingRaw += rows.map {
                ChannelGroupSummary(
                    sourceID: sourceID, groupTitle: $0.groupTitle, channelCount: $0.channelCount,
                    adultChannelCount: $0.adultChannelCount
                )
            }
        }
        return (existingRaw, adultKeys)
    }

    /// Stabile Partition für die Kategorie-Übersichten (B-834): Favoriten zuerst, beide Teile in
    /// ihrer bisherigen (alphabetischen) Reihenfolge. Die „Favoriten"-Pseudo-Zeile steht in der
    /// UI davor und gehört nicht zu dieser Liste.
    public static func favoritesFirst(_ summaries: [ChannelGroupSummary]) -> [ChannelGroupSummary] {
        summaries.filter(\.isFavorite) + summaries.filter { !$0.isFavorite }
    }

    /// Favoriten-Kategorien EINES Kinds über die sichtbaren Quellen (B-834) — Spiegel von
    /// `hiddenGroupRecordIDs`: die Zeilen-IDs dienen der UI als Änderungskennung (`@Query`-
    /// Spiegel in den Lade-Task-IDs).
    public func favoriteGroupRecordIDs(kind: ChannelKind, sourceIDs: [UUID]) throws -> [UUID] {
        guard !sourceIDs.isEmpty else { return [] }
        let kindRaw = kind.rawValue
        var descriptor = FetchDescriptor<FavoriteGroup>(
            predicate: #Predicate<FavoriteGroup> { $0.kindRawValue == kindRaw }
        )
        descriptor.includePendingChanges = false
        let visible = Set(sourceIDs)
        return try modelContext.fetch(descriptor).compactMap { row in
            guard let sourceID = row.sourceID, visible.contains(sourceID) else { return nil }
            return row.id
        }
    }

    private func favoriteGroupKeys(kind: ChannelKind, visibleSourceIDs: Set<UUID>) throws -> Set<FavoriteGroupKey> {
        let kindRaw = kind.rawValue
        var descriptor = FetchDescriptor<FavoriteGroup>(
            predicate: #Predicate<FavoriteGroup> { $0.kindRawValue == kindRaw }
        )
        descriptor.includePendingChanges = false
        let rows = try modelContext.fetch(descriptor)
        return Set(rows.compactMap { row in
            guard let sourceID = row.sourceID, visibleSourceIDs.contains(sourceID) else { return nil }
            return FavoriteGroupKey(sourceID: sourceID, kind: kind, groupTitle: row.groupTitle)
        })
    }

    /// Ausblende-Menge EINES Kinds über die sichtbaren Quellen (B-426) — bewusst hier im
    /// Aktor gelesen statt über einen zweiten Repository-Hop (ein Fetch, kleine Tabelle).
    public func hiddenGroupRecordIDs(kind: ChannelKind, sourceIDs: [UUID]) throws -> [UUID] {
        guard !sourceIDs.isEmpty else { return [] }
        let kindRaw = kind.rawValue
        var descriptor = FetchDescriptor<HiddenGroup>(
            predicate: #Predicate<HiddenGroup> { $0.kindRawValue == kindRaw }
        )
        descriptor.includePendingChanges = false
        let visible = Set(sourceIDs)
        return try modelContext.fetch(descriptor).compactMap { row in
            guard let sourceID = row.sourceID, visible.contains(sourceID) else { return nil }
            return row.id
        }
    }

    func hiddenGroupKeys(kind: ChannelKind, visibleSourceIDs: Set<UUID>) throws -> Set<HiddenGroupKey> {
        let kindRaw = kind.rawValue
        var descriptor = FetchDescriptor<HiddenGroup>(
            predicate: #Predicate<HiddenGroup> { $0.kindRawValue == kindRaw }
        )
        descriptor.includePendingChanges = false
        let rows = try modelContext.fetch(descriptor)
        return Set(rows.compactMap { row in
            guard let sourceID = row.sourceID, visibleSourceIDs.contains(sourceID) else { return nil }
            return HiddenGroupKey(sourceID: sourceID, kind: kind, groupTitle: row.groupTitle)
        })
    }

    /// Gedeckeltes, nach Name sortiertes Fenster der Kanäle EINES `kind` einer (sourceID,
    /// groupTitle)-Kombination — DB-seitig gefiltert (`kindRawValue`/`sourceID`/`groupTitle` im
    /// Prädikat) und über `fetchLimit`/`fetchOffset` paginiert, damit die UI nie mehr als eine
    /// Bildschirmseite auf einmal materialisiert. `groupTitle: nil` trifft den „Ohne Gruppe"-Bucket.
    /// Kind-generalisierte Fassung von `liveChannels` (siehe `groups(sourceIDs:kind:)`-Doc).
    public func channels(
        sourceID: UUID, kind: ChannelKind, groupTitle: String?, limit: Int, offset: Int = 0,
        sort: CatalogSortOrder = .nameAsc
    ) throws -> [CachedChannelSnapshot] {
        guard limit > 0 else { return [] }
        // B-612: Marker und Zeilen sind zwei Abfragen; die Nachprüfung stellt sicher, dass zwischen
        // ihnen kein Umschalten lag. Ohne sie käme eine volle, aber leere Seite zurück — und die
        // liest die Pagination seit B-618 als Katalogende (Begründung in `readConsistently`).
        return try ChannelFetch.readConsistently(
            sourceID: sourceID, kind: kind, in: modelContext
        ) { activeGeneration in
            try channelPage(
                scope: ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: activeGeneration),
                groupTitle: groupTitle, page: ChannelFetch.Page(limit: limit, offset: offset), sort: sort
            )
        }
    }

    /// **Dasselbe Fenster mit Sperr-Urteil** (B-876 PR 7b, Startseite: Bühne und Entdecken). `locks`
    /// hat keinen Vorgabewert. Ohne greifende Sperre (`.off`, `.unlocked`) genau die Fassung oben —
    /// dieselbe Abfrage, kein Zusatz. Unter greifender Sperre fällt das Urteil in **derselben**
    /// Konsistenz-Klammer wie die Seite: Ist die Kategorie gesperrt (oder neu als Erwachsenen-
    /// Kategorie erkannt), kommt eine leere Seite zurück; einzeln gesperrte Sender fehlen. „Alles
    /// gesperrt" liest nichts. Ein Lesefehler wirft — der Aufrufer zeigt dann nichts.
    public func channels(
        sourceID: UUID, kind: ChannelKind, groupTitle: String?, limit: Int, offset: Int = 0,
        sort: CatalogSortOrder = .nameAsc, locks: ContentLockSnapshot
    ) throws -> [CachedChannelSnapshot] {
        guard limit > 0 else { return [] }
        guard locks.isEnforcing else {
            return try channels(
                sourceID: sourceID, kind: kind, groupTitle: groupTitle, limit: limit, offset: offset, sort: sort
            )
        }
        return try lockedChannelPage(
            read: LockedRead(sourceID: sourceID, kind: kind, locks: locks),
            groupTitle: groupTitle, limit: limit, offset: offset, sort: sort
        )
    }

    /// Mit der gesperrten Lesung als Wert (Testnaht der Marker-Lesung, s. `LockedRead`).
    func lockedChannelPage(
        read: LockedRead, groupTitle: String?, limit: Int, offset: Int, sort: CatalogSortOrder
    ) throws -> [CachedChannelSnapshot] {
        if case .lockEverything = read.locks { return [] }
        let (sourceID, kind) = (read.sourceID, read.kind)
        return try read.run(in: modelContext) { generation, filter in
            guard filter.allows(groupTitle: groupTitle) else { return [] }
            return try channelPage(
                scope: ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: generation),
                groupTitle: groupTitle, page: ChannelFetch.Page(limit: limit, offset: offset), sort: sort
            ).filter { filter.allows(streamID: $0.streamID, groupTitle: $0.groupTitle) }
        }
    }

    /// Die Seite selbst, **innerhalb einer offenen Klammer** (Generation vom Aufrufer).
    private func channelPage(
        scope: ChannelFetch.Scope, groupTitle: String?, page: ChannelFetch.Page, sort: CatalogSortOrder
    ) throws -> [CachedChannelSnapshot] {
        let (sourceID, kind) = (scope.sourceID, scope.kind)
        // B-708: Der Quellentyp entscheidet, WONACH „neueste zuerst" sortiert — Datum bei
        // Xtream, Playlist-Position sonst. Eine Punkt-Abfrage auf den Primärschlüssel; sie
        // ersetzt die frühere Richtungs-Abfrage an derselben Stelle, die Abfragezahl bleibt.
        let sourceKind = try ChannelFetch.sourceKind(sourceID: sourceID, in: modelContext)
        let (usesSortTitle, usesChannelNumbers) = try ChannelFetch.sortFlags(
            sourceID: sourceID, kind: kind, in: modelContext
        )
        let descriptor = ChannelFetch.groupPage(
            scope: scope, groupTitle: groupTitle, page: page, sort: sort,
            ordering: .init(
                sourceKind: sourceKind, usesSortTitle: usesSortTitle,
                usesChannelNumbers: usesChannelNumbers
            )
        )
        // B-724: Der Schlüssel, nach dem WIRKLICH sortiert wurde, reist mit — die
        // A–Z-Sprungleiste leitet ihre Buchstaben daraus ab.
        return try modelContext.fetch(descriptor).map {
            CachedChannelSnapshot(copying: $0, sortKey: usesSortTitle ? $0.sortTitle : $0.name)
        }
    }

    /// Sortier-Deskriptoren je `CatalogSortOrder` (B-439, B-640).
    ///
    /// **„Neueste zuerst" folgt bei Xtream seit B-640 dem echten Anbieterdatum**
    /// (`providerAddedAt`, Xtream `added`) und erst danach der Anbieterreihenfolge. Vorher entschied
    /// allein `importOrder`, und das trug die stillschweigende Annahme, Panels listeten
    /// chronologisch von alt nach neu. Ein Panel, das eine Kategorie neueste-zuerst ausliefert,
    /// drehte damit die Bedeutung BEIDER Richtungen um — genau der gemeldete Fall („Filme ab 2026").
    ///
    /// **Seit B-708 zwei getrennte Formen statt einer gemeinsamen.** Vorher baute diese Funktion
    /// für beide Quellentypen dieselben drei Schlüssel und ließ das leere Datumsfeld der
    /// M3U-Zeilen von selbst durchfallen. Das war bequem und ist die Falle dieses Umbaus: Die
    /// Richtung stand nur einmal da und steuerte beide Bedeutungen zusammen. Wer die
    /// Playlist-Regel dreht — und genau das verlangt B-708 —, drehte damit unbemerkt auch die
    /// Datumssortierung der Xtream-Quellen um.
    ///
    /// **Xtream:** Datum, dann `importOrder`, dann `name`. Unverändert gegenüber B-640. Das Datum
    /// entscheidet, `importOrder` löst Gleichstände auf (Panels tragen ganze Schübe mit
    /// identischem `added` ein — ohne zweiten Schlüssel wäre die Pagination nicht seitenstabil),
    /// `name` deckt den Alt-Bestand ab, in dem beide Werte fehlen. **Beide Positions-Schlüssel
    /// drehen dabei GEMEINSAM** — das ist keine Kosmetik: Der B-640-Index deckt die Sortierung nur,
    /// solange `providerAddedAt` und `importOrder` dieselbe Richtung tragen; gemischte Richtungen
    /// erzwängen je Seite eine volle Gruppensortierung und damit genau den ungedeckelten Lauf, den
    /// Regel 7 verbietet.
    ///
    /// **M3U:** nur `importOrder` und `name`. Das Datumsfeld ist dort ausnahmslos leer und trug
    /// nie etwas bei; es wegzulassen macht die Absicht sichtbar und trifft den schmaleren
    /// B-439/B-659-Index `[sourceID, kindRawValue, generation, groupTitle, importOrder]`.
    ///
    /// Der Quellentyp ist statisch bekannt und wird eine Ebene höher aus der `Source`-Zeile
    /// gelesen — bewusst nicht aus einer Stichprobe der geladenen Seite: Die wäre eine zusätzliche
    /// Abfrage und obendrein unzuverlässig, sobald ein Panel nur einen Teil seiner Titel datiert.
    /// **`usesSortTitle` entscheidet, WELCHER Titel alphabetisch ordnet** (B-724): der Kurztitel,
    /// sobald der Stempel der Art steht — sonst der Rohname; beide indexgedeckt. Der Tie-Break der
    /// Positions- und Datumssortierung bleibt der Rohname (dort ohnehin ungedeckt).
    ///
    /// **Sendernummern (B-893 PR 3, seit B-903 nicht mehr hier):** Die Nummern-Ordnung gehört zur
    /// Live-Liste und steht in `liveSortDescriptors`. Dieser Weg ist die Katalog-Ordnung; die
    /// Nummern-Flagge gilt ohnehin nur für `.live`.
    static func channelSortDescriptors(
        for sort: CatalogSortOrder, sourceKind: SourceKind, usesSortTitle: Bool
    ) -> [SortDescriptor<CachedChannel>] {
        switch sort {
        case .nameAsc:
            return usesSortTitle
                ? [SortDescriptor(\CachedChannel.sortTitle)]
                : [SortDescriptor(\CachedChannel.name)]
        case .nameDesc:
            return usesSortTitle
                ? [SortDescriptor(\CachedChannel.sortTitle, order: .reverse)]
                : [SortDescriptor(\CachedChannel.name, order: .reverse)]
        case .recentlyAdded, .oldestAdded:
            guard sourceKind == .xtream else {
                guard let direction = sort.playlistPositionDirection else { return [] }
                return [
                    SortDescriptor(\CachedChannel.importOrder, order: direction.descriptorOrder),
                    SortDescriptor(\CachedChannel.name)
                ]
            }
            guard let dateOrder = sort.dateOrder else { return [] }
            return [
                SortDescriptor(\CachedChannel.providerAddedAt, order: dateOrder),
                SortDescriptor(\CachedChannel.importOrder, order: dateOrder),
                SortDescriptor(\CachedChannel.name)
            ]
        }
    }

    /// Sortier-Regel für `liveGroups`: `nil`("Ohne Gruppe") zuerst, danach alphabetisch
    /// (`localizedStandardCompare`, Muster `CatalogSearcher`) — natürliche, case-insensitive
    /// Sortierung statt roher Byte-Vergleich.
    private static func groupSummaryIsOrderedBefore(_ lhs: ChannelGroupSummary, _ rhs: ChannelGroupSummary) -> Bool {
        switch (lhs.groupTitle, rhs.groupTitle) {
        case (nil, nil): return false
        case (nil, _): return true
        case (_, nil): return false
        case let (left?, right?): return left.localizedStandardCompare(right) == .orderedAscending
        }
    }

    /// Zusammenfassungs-Schlüssel für die defensive Lese-Dedup (siehe `groups(sourceIDs:kind:)`).
    private struct GroupKey: Hashable {
        let sourceID: UUID
        let groupTitle: String?
    }

    /// Erste Zeile je (sourceID, groupTitle) gewinnt — bei echten Duplikaten (Rennen, siehe
    /// `heal`-Kommentar) sind die Counts identisch, da beide aus demselben Kanal-Bestand berechnet
    /// wurden; ein Aufsummieren würde die Anzeige fälschlich verdoppeln.
    static func deduplicated(_ summaries: [ChannelGroupSummary]) -> [ChannelGroupSummary] {
        var seen = Set<GroupKey>()
        var result: [ChannelGroupSummary] = []
        for summary in summaries {
            let key = GroupKey(sourceID: summary.sourceID, groupTitle: summary.groupTitle)
            guard seen.insert(key).inserted else { continue }
            result.append(summary)
        }
        return result
    }

    /// Faltet einen LEEREN (exakt `""`, NICHT bloß whitespace-getrimmt — `#Predicate` kann nicht
    /// trimmen, siehe `channels(sourceID:kind:groupTitle:limit:offset:)`-Doku) Gruppentitel auf
    /// `nil` — Legacy-Absicherung beim Zählen für Bestände, die vor der Normalisierung an der
    /// Quelle (`ImportMapping.normalizedGroupTitle`) importiert wurden.
    /// Bewusst NUR `""`, nicht allgemeines Whitespace-Trimmen: der Lesepfad kann in `#Predicate`
    /// ausschließlich `nil`/`""` gezielt wiederfinden — würde diese Zählung mehr falten als der
    /// Lesepfad wiederfinden kann, liefe die Anzeige (Kanalzahl-Badge) der tatsächlich gefundenen
    /// Kanalliste auseinander.
    /// Intern statt private (B-609, Datei-Split): auch der ausgelagerte Heal-Scan
    /// (`ChannelGroupHeal.swift`) faltet Gruppentitel nach derselben Regel.
    static func foldEmptyGroupTitle(_ raw: String?) -> String? {
        raw.flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: - Schreib-seitige Pflege (aufgerufen aus `ChannelCacheRepository.replaceChannels`/`removeAll`)

    /// Pflegt den Aggregat-Cache `CachedChannelGroup` synchron zum Kanal-Replace — aus den bereits
    /// im Speicher liegenden `channels`-DTOs berechnet, KEIN Extra-Scan über den `CachedChannel`-
    /// Bestand. `scopedKind: nil` (ungescopte Überladung) ersetzt die Gruppen-Zeilen ALLER Kinds
    /// dieser Quelle (die DTOs können gemischte Kinds tragen, z.B. M3U-Import nach der
    /// B-415-Heuristik); `scopedKind: kind` (Xtream-Pfad) ersetzt nur die Zeilen dieses einen
    /// Kinds — Gruppen anderer Kinds derselben Quelle bleiben unangetastet, exakt wie beim
    /// zugehörigen `deleteExistingChannels`-Scope in `ChannelCacheRepository`.
    ///
    /// **Seit B-612 PR 2 wird hier nicht mehr vorab gelöscht.** Die Zeilen entstehen unter der
    /// Staging-Generation und werden mit demselben Marker-`save()` sichtbar wie die Kanäle — Zähler
    /// und Bestand kippen also gemeinsam. Der alte Zeilensatz verschwindet erst im Nachlauf.
    func replaceChannelGroups(
        sourceID: UUID, scopedKind: ChannelKind?, channels: [CachedChannelDTO], generation: UUID
    ) throws {
        var counts: [ChannelGroupCountKey: Int] = [:]
        // B-425: Serien-Gruppen zählen SERIEN statt Episoden — Identität `seriesKey ?? streamID`:
        // M3U-Episoden derselben Serie fallen zusammen, Xtream-Serien (seriesKey nil, 1 Zeile =
        // 1 Serie) bleiben automatisch Zeilen-Zählung.
        var seriesIdentities: [ChannelGroupCountKey: Set<String>] = [:]
        var adultCounts: [ChannelGroupCountKey: Int] = [:]
        for dto in channels {
            // `dto.groupTitle` ist seit `ImportMapping.normalizedGroupTitle`
            // für frische Importe bereits `nil` statt `""` — dieses Falten bleibt trotzdem als
            // zweite Absicherung stehen (Verteidigung in der Tiefe, Muster `heal` oben): schützt
            // vor künftigen DTO-Erzeugern, die die Normalisierung an der Quelle vergessen.
            let key = ChannelGroupCountKey(
                kindRawValue: dto.kind.rawValue, groupTitle: Self.foldEmptyGroupTitle(dto.groupTitle)
            )
            if dto.kind == .series {
                seriesIdentities[key, default: []].insert(dto.seriesKey ?? dto.streamID)
            } else {
                counts[key, default: 0] += 1
            }
            if dto.isAdult { adultCounts[key, default: 0] += 1 }
        }
        for (key, identities) in seriesIdentities {
            counts[key] = identities.count
        }
        for (key, count) in counts {
            let kind = ChannelKind(rawValue: key.kindRawValue) ?? .live
            modelContext.insert(CachedChannelGroup(
                sourceID: sourceID, kind: kind, groupTitle: key.groupTitle, channelCount: count,
                generation: generation, adultChannelCount: adultCounts[key] ?? 0
            ))
        }
        try modelContext.saveUnlessResetting()
    }

    /// Räumt ALLE Gruppen-Zeilen (jedes Kinds) einer Quelle — aufgerufen aus
    /// `ChannelCacheRepository.removeAll(sourceID:)`.
    func deleteExistingChannelGroups(sourceID: UUID) throws {
        try modelContext.delete(model: CachedChannelGroup.self, where: #Predicate { $0.sourceID == sourceID })
    }

    /// Räumt die Gruppen-Zeilen EINES Kinds über ALLE Generationen — seit B-612 PR 2 nur noch
    /// für `removeAll`. Die Heiler tauschen stattdessen über
    /// `replaceGroupRowsPending` aus; Begründung dort.
    func deleteExistingChannelGroups(sourceID: UUID, kind: ChannelKind) throws {
        let kindRaw = kind.rawValue
        try modelContext.delete(
            model: CachedChannelGroup.self,
            where: #Predicate { $0.sourceID == sourceID && $0.kindRawValue == kindRaw }
        )
    }

    /// Merkt die Verzeichnis-Zeilen EINER Generation zum Löschen vor — für den Serien-Heiler
    /// (B-612 PR 2). **Kein Store-Level-Delete**: Die Löschung wird erst mit
    /// dem gemeinsamen `save()` des Heilers wirksam, zusammen mit dem Neuaufbau, dem
    /// Gruppenaustausch und dem Stempel. Scheitert etwas davor, nimmt `rollback()` sie zurück —
    /// die alten Zeilen samt `firstSeenAt` bleiben stehen.
    func markSeriesForDeletion(sourceID: UUID, generation: UUID?) throws {
        var descriptor = Self.seriesDirectoryScope(sourceID: sourceID, generation: generation)
        descriptor.includePendingChanges = false
        for row in try modelContext.fetch(descriptor) {
            modelContext.delete(row)
        }
    }
}

/// Gruppierungs-Schlüssel für `replaceChannelGroups` — `kindRawValue` statt `ChannelKind` direkt,
/// damit die Dictionary-Gruppierung nicht von einer (nicht garantierten) `Hashable`-Konformanz des
/// Enums abhängt.
private struct ChannelGroupCountKey: Hashable {
    let kindRawValue: String
    let groupTitle: String?
}
