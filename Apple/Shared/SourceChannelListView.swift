// Nur iPhone/iPad: Die Seite hängt an `SettingsSourcesPage` (iOS-Ziel); Apple TV zeigt die Quellen über
// `TVSettingsSplitView`. Der Compiler belegt die Unerreichbarkeit auf tvOS (R12 PR B).
#if os(iOS)
import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// Gruppen-Übersicht einer Quelle (B-410 Teil 2 — vorher eine EINZIGE `@Query<CachedChannel>`
/// über den GESAMTEN Bestand der Quelle, gruppiert nach `groupTitle`: bei realen Playlists bis zu
/// 138k Zeilen, derselbe AttributeGraph-„exhausted data space"-Crash wie im LiveTV-Tab
/// (`LiveListScreen`). Zeigt jetzt drei Kind-Sektionen (Live/Filme/Serien), jede eine gedeckelte
/// Gruppen-Liste (`ChannelCacheRepository.groups(sourceIDs:kind:)`) — Tap auf eine Gruppe pusht
/// `ChannelGroupScreen` mit der paginierten Kanal-Liste. Die „Favoriten"-Sektion bleibt erhalten
/// (Punktabfragen statt eines Bestands-`@Query`, siehe `SourceChannelGroupsContent`).
struct SourceChannelListView: View {
    let sourceID: UUID
    let sourceName: String

    var body: some View {
        SourceChannelGroupsContent(sourceID: sourceID, sourceName: sourceName)
    }
}

/// Eine Gruppen-Zeile innerhalb einer Kind-Sektion.
struct GroupRow: Identifiable {
    let groupTitle: String?
    let channelCount: Int
    /// B-876: gesperrt, aber die Sitzung ist offen — Schloss-Symbol und „gesperrt" für VoiceOver.
    var isLocked = false
    /// B-906 PR C: erkannte Erwachsenen-Kategorie laut Gruppenabfrage (`ChannelGroupSummary.isRecognized`).
    var isRecognized = false
    var id: String { groupTitle ?? "" }

    /// Der einzige Weg von der Gruppenabfrage in die Zeile.
    init(summary: ChannelGroupSummary) {
        groupTitle = summary.groupTitle
        channelCount = summary.channelCount
        isLocked = summary.isLocked
        isRecognized = summary.isRecognized
    }

    func lockSubject(sourceID: UUID, kind: ChannelKind) -> GroupLockSubject {
        GroupLockSubject(
            key: HiddenGroupKey(sourceID: sourceID, kind: kind, groupTitle: groupTitle), isRecognized: isRecognized
        )
    }
}

/// Wert-Ziel des Gruppen-Push (B-426): Art + Titel — die Quelle steht am Screen fest.
private struct KindGroupTarget: Identifiable, Hashable {
    let kind: ChannelKind
    let groupTitle: String?
    var id: String { "\(kind.rawValue)|\(groupTitle ?? "")" }
}

private struct SourceChannelGroupsContent: View {
    let sourceID: UUID
    let sourceName: String

    /// Für den Player-/Routing-Aufruf braucht es mehr als `sourceID`/`sourceName` (Credential-
    /// Referenz, `SourceKind`) — statt den Initializer zu ändern, wird die volle `Source` hier per
    /// `@Query` nachgeladen (Bestand-Muster).
    @Query private var matchingSources: [Source]
    /// Schreiben läuft über `FavoriteRepository` (IPTVSync); die UI liest hier via `@Query`
    /// (Hausregel) — bewusst klein (Nutzer-Auswahl), NICHT der volle Kanal-Bestand der Quelle.
    @Query private var favorites: [FavoriteChannel]

    @Environment(\.modelContext) private var modelContext
    @Environment(ImportFlowController.self) private var importController
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// B-876: Sperrstand — verbirgt Kategorien und Favoriten (Schicht B), markiert in offener Sitzung.
    @Environment(ParentalControlModel.self) private var parentalControl
    /// B-876: In irgendeiner der drei Listen wurde Gesperrtes verborgen.
    @State private var hasLockedContent = false
    /// B-876: Favoriten dieser Quelle als Snapshots; das Sperr-Urteil fiel in der Klammer ihrer Zeilen
    /// (`lockedFavoriteChannels`). Sie tragen **ihre eigene** Lese-Epoche — sie laden getrennt von den
    /// Listen (`SourceChannelLoadIDs`) und gelten nur unter der Epoche, für die sie gelesen wurden.
    @State private var favoriteList = EpochBoundList<CachedChannelSnapshot>()
    /// B-876: Für welche Lese-Epoche (Sperrstand plus Katalog-Zähler) Listen und Favoriten gelesen
    /// wurden (`isDataPermitted`).
    @State private var loadedLockEpoch: ContentLockEpoch?
    /// Gruppen-Summen je Kind, `ChannelKind.rawValue`-Schlüssel — `ChannelKind` selbst ist NICHT
    /// verlässlich `Hashable` (siehe `ChannelGroupCountKey`-Kommentar in `ChannelGroupDirectory
    /// .swift`), daher hier wie dort die String-Umleitung statt eines `[ChannelKind: …]`-Dicts.
    @State private var groupRowsByKindRaw: [String: [GroupRow]] = [:]
    /// Wert-Ziel des Gruppen-Push (B-426, Button-Zeilen).
    @State private var groupTarget: KindGroupTarget?
    @State private var isLoading = true
    /// Lade-Generation (B-211-Klasse, Muster `CatalogGridScreen`/`ChannelGroupScreen`): Import-
    /// `.task(id:)`, HiddenGroup-Nachlauf und `hideGroup` starten `loadGroups()` nebenläufig —
    /// nur der zuletzt gestartete Lauf darf schreiben.
    @State private var loadEpoch = 0
    @State private var selectedChannel: CachedChannelSnapshot?
    /// Lädt/cacht Now/Next für die Favoriten-Sektion — wird einmalig beim ersten Erscheinen aus
    /// dem SwiftData-Container gebaut (der Container ist zu diesem Zeitpunkt über die Environment
    /// noch nicht sicher verfügbar, deshalb Aufbau im `.task` statt im Initializer).
    @State private var nowNextStore: NowNextViewStore?
    /// B-898 R10a-3: gemessene Fensterbreite; Rand und Titel rechnen nach ihr, nie nach der Size Class.
    @State private var windowWidth: CGFloat = 0

    // B-440 „Quelle = Space": kein quellübergreifendes Profil-Aggregat mehr — `sourceID` (bereits
    // das explizite Scope-Argument dieses Screens) reicht als Filter.
    init(sourceID: UUID, sourceName: String) {
        self.sourceID = sourceID
        self.sourceName = sourceName
        _matchingSources = Query(filter: #Predicate<Source> { $0.id == sourceID })
        _favorites = Query(
            filter: #Predicate<FavoriteChannel> { $0.sourceID == sourceID },
            sort: [SortDescriptor(\FavoriteChannel.addedAt, order: .reverse)]
        )
    }

    private var source: Source? { matchingSources.first }

    private var untitledGroupKey: String { String(localized: "Ohne Gruppe") }

    private var isEmpty: Bool {
        favoriteSnapshots.isEmpty && groupRowsByKindRaw.values.allSatisfy(\.isEmpty)
    }

    var body: some View {
        Group {
            if isLoading || !isDataPermitted {
                titledState { ProgressView() }
            } else if isEmpty && listFooter == nil {
                titledState {
                    ContentUnavailableView {
                        Label("Keine Kanäle", systemImage: "tv.slash")
                    } description: {
                        Text("Aktualisiere die Quelle, um Kanäle zu laden.")
                    }
                }
            } else {
                list
            }
        }
        // R8a-1: Logofeldklasse aus der gemessenen Breite, für die Favoriten-Zeilen.
        .measuredLogoFieldClass()
        // CINÉ-Redesign (B-460 Phase 7): warme Neutrale statt kaltem System-Listenhintergrund —
        // reiner Farbtausch, native Zeilen/Liste unverändert.
        .leinwandFormBackground(colorScheme)
        // B-898 R10a-3: Die Leiste zeichnet keinen Titel; der Quellenname steht als erste Zeile des Inhalts. Der
        // Name vom Anbieter steht (sichtbar wie als Leistenname und im Zurück-Menü) nur, solange die Daten zur
        // Sperre passen (`shownTitle`). Die Liste tauscht nur den Wert; Lade- und Leerzustand zeigen
        // den Titel nur innerhalb der Freigabe (`titledState`).
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .leinwandPageBar(verbatim: shownTitle)
        // B-426: Wert-Navigation der Button-Gruppen-Zeilen.
        .navigationDestination(item: $groupTarget) { target in
            ChannelGroupScreen(sourceID: sourceID, groupTitle: target.groupTitle, kind: target.kind)
        }
        // Direct-Play + Quelle-nicht-gefunden-Fallback NUR für die Favoriten-Sektion (Gruppen-
        // Zeilen selbst navigieren zu `ChannelGroupScreen`, das seinen eigenen Presenter trägt).
        .channelPlayerPresenter(selectedChannel: $selectedChannel, source: { _ in source })
        // Muster `SourceRow` (`SourceManagementSection.swift`): lädt beim ersten Erscheinen (Start-
        // wert `false`) und erneut, sobald ein Import-Lauf endet (`isPresented` → false). Kein
        // erneutes `isLoading = true` bei einem Reload (siehe `loadGroups`) — nur der Erstlauf
        // zeigt den Lade-Spinner, ein Refresh nach einem Import tauscht den Inhalt still aus.
        .restartingTask(id: loadIDs.groups) {
            guard !importController.isPresented else { return }
            if nowNextStore == nil {
                nowNextStore = NowNextViewStore(container: modelContext.container, sourceID: sourceID)
            }
            await loadGroups()
        }
        // Favoriten laden getrennt: ein Stern-Wechsel liest nur sie neu, nicht die Kategorien.
        .restartingTask(id: loadIDs.favorites) {
            guard !importController.isPresented else { return }
            await loadFavorites()
        }
        // „Einblenden" in den Einstellungen (oder ein CloudKit-Sync der
        // Ausblende-Liste) erreicht die @State-Gruppen dieser Ansicht sonst nicht — Nachlauf
        // auf HiddenGroup-Saves, Muster `SearchScreen`. Der kleine Schlaf koalesziert
        // Sync-Batches; das Import-Overlay speichert keine HiddenGroup-Zeilen.
        .task {
            for await _ in ModelSaveTicks.stream(touching: ["HiddenGroup"]) {
                try? await Task.sleep(for: .milliseconds(300))
                await loadGroups()
            }
        }
    }

    // MARK: - Laden (gedeckelt, DB-seitig gefiltert — siehe Datei-Doc)

    private func loadGroups() async {
        loadEpoch += 1
        // B-876: Nicht mehr zulässige Daten samt Ausschlussmenge werden vor dem ersten `await` verworfen.
        discardDataUnlessPermitted()
        let epoch = loadEpoch
        let cache = ChannelCacheRepository.make(modelContainer: modelContext.container)
        var result: [String: [GroupRow]] = [:]
        var lockedSomewhere = false
        // B-876: Die Lese-Epoche wird auf dem Hauptakteur gelesen, bevor die Abfragen abseits laufen.
        let lockEpoch = parentalControl.lockEpoch
        let scope = lockEpoch.scope
        for kind in ChannelKind.allCases {
            let listing = try? await cache.groupListing(sourceIDs: [sourceID], kind: kind, locks: scope)
            lockedSomewhere = lockedSomewhere || (listing?.hasLockedContent ?? false)
            result[kind.rawValue] = (listing?.summaries ?? []).map {
                GroupRow(summary: $0)
            }
        }
        // Epochen-Guard NACH den awaits, VOR der Mutation: der
        // HiddenGroup-Nachlauf (oder `hideGroup`) kann einen zweiten `loadGroups()` starten,
        // während dieser hier noch über die Arten iteriert. Kehrt der ältere Lauf zuletzt zurück,
        // schriebe er ohne diesen Guard sein VOR-dem-Ausblenden berechnetes Ergebnis zurück —
        // die eben ausgeblendete Kategorie käme wieder.
        // Das Ergebnis gilt nur, wenn die Epoche beim Übernehmen noch dieselbe ist.
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun, epoch == loadEpoch, lockEpoch == parentalControl.lockEpoch else { return }
        loadedLockEpoch = lockEpoch
        groupRowsByKindRaw = result
        hasLockedContent = lockedSomewhere
        isLoading = false
    }

    // MARK: - Inhalt

    private var list: some View {
        List {
            // B-898 R10a-3: Der Quellenname ist die erste Zeile der Liste. Die Liste trägt den Rand selbst
            // (`contentMargins` unten): Der Titel steht auf dessen Kante (`appliesHorizontalMargin: false`).
            LeinwandPageTitle(
                verbatim: shownTitle, metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth, kind: .pushed),
                appliesHorizontalMargin: false
            )
            .leinwandTitleRow()
            if !favoriteSnapshots.isEmpty {
                Section("Favoriten") {
                    ForEach(favoriteSnapshots) { channel in
                        favoriteChannelRow(for: channel)
                    }
                }
                // B-493 Fix (b): an der Section, nicht am List — sonst wirkungslos.
                .leinwandListRowBackground(colorScheme)
            }
            ForEach(ChannelKind.allCases, id: \.rawValue) { kind in
                if let rows = groupRowsByKindRaw[kind.rawValue], !rows.isEmpty {
                    Section(kindSectionTitle(kind)) {
                        ForEach(rows) { row in
                            // Button-Zeile + Wert-Navigation (B-426): an NavigationLink-Zeilen
                            // feuert `.contextMenu` nicht (empirisch) — Muster `CatalogGridScreen`.
                            Button {
                                groupTarget = KindGroupTarget(kind: kind, groupTitle: row.groupTitle)
                            } label: {
                                groupRowLabel(row)
                                    .contentShape(Rectangle())
                            }
                            .groupRowButtonStyle()
                            .contextMenu {
                                ParentalGroupLockMenuItem(subject: row.lockSubject(sourceID: sourceID, kind: kind))
                                Button("Kategorie ausblenden", systemImage: "eye.slash") {
                                    hideGroup(row, kind: kind)
                                }
                            }
                            // Muster `CatalogGridScreen`: Kontextmenü + Swipe.
                            .swipeActions(edge: .trailing) {
                                Button("Ausblenden", systemImage: "eye.slash") {
                                    hideGroup(row, kind: kind)
                                }
                            }
                        }
                    }
                    // B-493 Fix (b): an der Section, nicht am List — sonst wirkungslos.
                    .leinwandListRowBackground(colorScheme)
                }
            }
            if let listFooter {
                // B-898 R10a-3: Die Liste trägt den Rand selbst (`contentMargins`); die Fußzeile steht auf dieser
                // Randlinie, ohne zweiten Einzug.
                ParentalListFooterRow(footer: listFooter, horizontalInset: 0)
            }
        }
        .leinwandScrollContentMargins(GridMetrics(windowWidth: effectiveWindowWidth).margin)
    }

    /// Muster `CatalogGridScreen.hideGroup` — frischer Aktor pro Aufruf, danach Reload.
    private func hideGroup(_ row: GroupRow, kind: ChannelKind) {
        let container = modelContext.container
        let sourceID = sourceID
        Task {
            do {
                try await HiddenGroupRepository.make(modelContainer: container).hide(
                    sourceID: sourceID, kind: kind, groupTitle: row.groupTitle
                )
            } catch {
                logQuietFailure(error, "SourceChannelListView.hideGroup")
            }
            await loadGroups()
        }
    }

    private func kindSectionTitle(_ kind: ChannelKind) -> LocalizedStringKey {
        switch kind {
        case .live: "Live-Kanäle"
        case .vod: "Filme"
        case .series: "Serien"
        }
    }

    private func groupRowLabel(_ row: GroupRow) -> some View {
        HStack {
            if row.isLocked {
                Image(systemName: "lock.fill").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            Text(row.groupTitle ?? untitledGroupKey)
                .foregroundStyle(titleStyle)
            Spacer()
            countChip(row.channelCount)
            chevron
        }
        .favoriteGroupAccessibility(
            false, title: row.groupTitle ?? untitledGroupKey, count: row.channelCount, isLocked: row.isLocked
        )
    }

    // MARK: - Favoriten (Snapshots über `ChannelCacheRepository` — NIE ein `@Query<CachedChannel>` über die gesamte Quelle)

    /// Favoriten-Identität = streamID UND kind: Xtream vergibt Live-/VOD-/
    /// Serien-IDs in getrennten Nummernkreisen — ohne kind würde ein Favorit auf Kanal 42 auch
    /// Film/Serie 42 bestirnen.
    private struct FavoriteKey: Hashable {
        let streamID: String
        let kindRawValue: String
    }

    private var favoriteKeys: Set<FavoriteKey> {
        Set(favorites.map { FavoriteKey(streamID: $0.channelStreamID, kindRawValue: $0.kindRawValue) })
    }

    /// Eine Favoriten-Zeile inkl. Routing (Serie → Staffel-/Episoden-Detail, Xtream-VOD → Film-
    /// Detail, sonst Direkt-Play) + Kontextmenü/iOS-Swipe für den Favoriten-Toggle (Muster ehemals
    /// `SourceChannelListView.channelRow`, hier auf die Favoriten-Sektion verengt).
    @ViewBuilder
    private func favoriteChannelRow(for channel: CachedChannelSnapshot) -> some View {
        let isFavorite = favoriteKeys.contains(FavoriteKey(streamID: channel.streamID, kindRawValue: channel.kind.rawValue))
        Group {
            routedChannelRow(snapshot: channel, source: source, selectedChannel: $selectedChannel) { onTap in
                // Inhaltsart und damit Höhe und Punkt entscheidet die Zeile selbst (`ChannelRow.effectiveMode`).
                ChannelRow(channel: channel, nowNextStore: nowNextStore, isFavorite: isFavorite, onTap: onTap)
            }
        }
        .contextMenu {
            favoriteToggleButton(for: channel, isFavorite: isFavorite)
        }
        .swipeActions(edge: .trailing) {
            favoriteToggleButton(for: channel, isFavorite: isFavorite)
        }
    }

    @ViewBuilder
    private func favoriteToggleButton(for channel: CachedChannelSnapshot, isFavorite: Bool) -> some View {
        Button(
            isFavorite ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen",
            systemImage: isFavorite ? "star.slash" : "star"
        ) {
            toggleFavorite(channel)
        }
    }

    /// Schreiben ist selten (Nutzer-Interaktion, kein Hot Path) — statt eines gecachten
    /// Store-Objekts reicht hier pro Aufruf ein frischer `FavoriteRepository`. B-440: kein
    /// `profileID` mehr — das Profil-Konzept wird abgelöst (`toggle` hat einen `nil`-Default).
    private func toggleFavorite(_ channel: CachedChannelSnapshot) {
        let container = modelContext.container
        let streamID = channel.streamID
        let kind = channel.kind
        let sourceID = sourceID
        let lockBox = parentalControl.snapshotBox
        Task {
            do {
                try await FavoriteRepository.make(modelContainer: container).toggle(
                    channelStreamID: streamID, sourceID: sourceID, kind: kind, lockBox: lockBox
                )
            } catch {
                // Favoriten-Schreiben ist Komfort, kein Kernfeature — ein Fehler bedeutet nur,
                // dass der Stern nicht umschaltet. Kein Retry-UI nötig.
            }
        }
    }
}

// `ChannelRowDisplayable`/`ChannelRow` leben seit B-410 Teil 2 in einer eigenen Datei
// (`ChannelRow.swift`, Muster `NowNextViewStore.swift`) — rein organisatorisch, um diese Datei
// unter 400 Zeilen zu halten (SwiftLint `file_length`), kein Verhaltensunterschied.

// B-876: Lese-Epoche der Liste — als Erweiterung, damit der Struct unter der Längengrenze bleibt.
private extension SourceChannelGroupsContent {
    func discardDataUnlessPermitted() {
        guard !isDataPermitted else { return }
        groupRowsByKindRaw = [:]
        hasLockedContent = false
        loadedLockEpoch = nil
    }

    // MARK: - Rollenfarben und Maße der Gruppenzeile

    /// Zeilentitel: Rolle „Text primär“.
    var titleStyle: AnyShapeStyle {
        AnyShapeStyle(DesignTokens.primaryText(for: colorScheme))
    }

    /// Zähler der Gruppe als Chip: Rollenfarben und Abstände von der Skala (B-898 R10a-3).
    func countChip(_ count: Int) -> some View {
        Text(count.formatted())
            .font(.caption)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s8)
            .padding(.vertical, Spacing.s4)
            // Fläche 2: `chipFill` ist dieselbe Rolle wie die Zeilenfläche und bliebe auf ihr unsichtbar.
            .background(Capsule().fill(DesignTokens.surface2(for: colorScheme)))
    }

    /// Pfeil am Zeilenende: Rolle „Text tertiär“.
    var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(DesignTokens.tertiaryText(for: colorScheme))
            .accessibilityHidden(true)
    }

    /// B-898 R10a-3: Der Name der Quelle (vom Anbieter) gilt — sichtbar, als Leistenname für VoiceOver und im
    /// Zurück-Menü — nur, solange die Daten zur Sperre passen. Das Tor sitzt um `SettingsSourcesPage`; diese
    /// Ansicht hält den Namen zusätzlich selbst zurück, solange ein Wieder-Sperren noch nicht verarbeitet ist.
    var shownTitle: String { isDataPermitted ? sourceName : "" }

    /// Breite, nach der Rand und Titel rechnen: die gemessene Fensterbreite, vor der ersten Messung die Size Class.
    var effectiveWindowWidth: CGFloat {
        GridMetrics.resolvedWindowWidth(measured: windowWidth, isRegularSizeClass: horizontalSizeClass == .regular)
    }

    /// Lade- und Leerzustand zeigen **denselben Titel an derselben Stelle** wie die Liste (Plan 4, Zustände) —
    /// nur innerhalb der Freigabe; sonst steht der Zustand ohne Namen da.
    @ViewBuilder
    func titledState<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if isDataPermitted {
            CategoryTitledState(verbatimTitle: shownTitle, windowWidth: effectiveWindowWidth) { content() }
        } else {
            content()
        }
    }

    /// B-876: Die veröffentlichten Daten (Listen **und Favoriten**) gelten nur für die Epoche, unter der
    /// sie gelesen wurden — beim Wieder-Sperren und nach einem Import synchron falsch.
    var isDataPermitted: Bool { parentalControl.lockEpoch.permitsData(builtFor: loadedLockEpoch) }

    /// B-876: „Gesperrte Inhalte anzeigen" / „Wieder sperren" am Ende der Listen (nur wenn nötig).
    var listFooter: ParentalListFooter? {
        ParentalListFooter.resolve(
            hasLockedContent: hasLockedContent,
            hasMarkedLocked: groupRowsByKindRaw.values.contains { $0.contains(where: \.isLocked) },
            model: parentalControl
        )
    }

    var loadIDs: SourceChannelLoadIDs {
        SourceChannelLoadIDs(
            importPresented: importController.isPresented, lockEpoch: parentalControl.lockEpoch,
            favoriteIDs: favorites.map(\.id)
        )
    }

    /// Die Favoriten, soweit sie unter der aktuellen Epoche gelesen wurden — sonst synchron leer.
    var favoriteSnapshots: [CachedChannelSnapshot] { favoriteList.visible(for: parentalControl.lockEpoch) }

    /// Liest die Favoriten unter der beim Start erfassten Epoche und übernimmt nur bei unveränderter
    /// Epoche. Ein Lesefehler heißt „keine Favoriten".
    func loadFavorites() async {
        let model = parentalControl
        guard let loaded = await EpochBoundList<CachedChannelSnapshot>.read(current: { model.lockEpoch }, { locks in
            await readFavorites(cache: ChannelCacheRepository.make(modelContainer: modelContext.container), locks: locks)
        }) else { return }
        favoriteList = loaded
    }

    /// Favoriten dieser Quelle über alle Arten, in Hinzufüge-Reihenfolge („zuletzt favorisiert zuerst",
    /// wie die `@Query`). Ohne greifende Sperre der bisherige Lesepfad; unter greifender Sperre fiel
    /// das Urteil je Art in der Klammer der Zeilen.
    func readFavorites(cache: ChannelCacheRepository, locks: ContentLockSnapshot) async -> [CachedChannelSnapshot] {
        var snapshots: [CachedChannelSnapshot] = []
        let kinds = SourceChannelLoadIDs.kindsToRead(favoriteKinds: favorites.map(\.kind))
        for kind in kinds {
            snapshots += (try? await cache.favoriteChannelSnapshots(
                kind: kind, sourceIDs: [sourceID], locks: locks
            )) ?? []
        }
        var order: [FavoriteKey: Int] = [:]
        for (index, favorite) in favorites.enumerated() {
            let key = FavoriteKey(streamID: favorite.channelStreamID, kindRawValue: favorite.kindRawValue)
            if order[key] == nil { order[key] = index }
        }
        func position(_ snapshot: CachedChannelSnapshot) -> Int {
            order[FavoriteKey(streamID: snapshot.streamID, kindRawValue: snapshot.kind.rawValue)] ?? .max
        }
        return snapshots.sorted { position($0) < position($1) }
    }
}

/// B-876 PR 7a (A2): Ladeidentitäten und Lesegrenzen der Quellen-Kanalliste.
///
/// **Kategorien und Favoriten laden getrennt.** Ein bloßer Favoriten-Wechsel (Stern setzen oder
/// entfernen) liest nur die Favoriten neu, nicht alle drei Kategorielisten samt HiddenGroup- und
/// FavoriteGroup-Lesungen.
struct SourceChannelLoadIDs: Equatable {
    /// Kategorielisten: Import und Lese-Epoche.
    struct Groups: Equatable {
        let importPresented: Bool
        let lockEpoch: ContentLockEpoch
    }

    /// Favoriten: zusätzlich ihre Auswahl.
    struct Favorites: Equatable {
        let importPresented: Bool
        let lockEpoch: ContentLockEpoch
        let favoriteIDs: [UUID]
    }

    let groups: Groups
    let favorites: Favorites

    init(importPresented: Bool, lockEpoch: ContentLockEpoch, favoriteIDs: [UUID]) {
        groups = Groups(importPresented: importPresented, lockEpoch: lockEpoch)
        favorites = Favorites(importPresented: importPresented, lockEpoch: lockEpoch, favoriteIDs: favoriteIDs)
    }

    /// Die Arten, für die überhaupt gelesen wird: nur Arten mit mindestens einem Favoriten in der
    /// ohnehin vorhandenen `@Query`. Eine leere Auswahl kostet **keinen** Abruf (ohne PIN kostenneutral).
    static func kindsToRead(favoriteKinds: [ChannelKind]) -> [ChannelKind] {
        ChannelKind.allCases.filter { favoriteKinds.contains($0) }
    }
}
#endif
