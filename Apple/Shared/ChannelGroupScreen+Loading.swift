import SwiftUI
import os
import SwiftData
import IPTVModels
import IPTVSync
import IPTVPlayerSession
import IPTVDesignSystem

/// Gedeckelter, paginierter Ladepfad von `ChannelGroupScreen` — ausgelagert (B-607, T-007-Muster):
/// Die Promo-Filterung samt Roh-Offset-Übersetzung hätte die Ursprungsdatei über die
/// `file_length`- und `type_body_length`-Grenze geschoben. Reine Verschiebung bis auf die im
/// Code benannten B-607-Ergänzungen.
extension ChannelGroupScreen {

    /// B-876: Die gelesenen Senderzeilen gelten nur für die Epoche, unter der sie gelesen wurden —
    /// beim Wieder-Sperren und nach einem Import ist das **synchron** falsch. Ohne greifende Sperre
    /// immer wahr (die Epoche ist dann konstant).
    var isDataPermitted: Bool { parentalControl.lockEpoch.permitsData(builtFor: loadedLockEpoch) }

    func loadInitial() async {
        loadEpoch += 1
        // B-903: Die Ordnung gehört zur Epoche — derselbe synchrone Schritt, s. `loadedLiveSort`.
        loadedLiveSort = LiveChannelSortOrder(storedValue: liveSortRaw)
        let epoch = loadEpoch
        let lockEpoch = parentalControl.lockEpoch
        isLoadingInitial = true
        // Ein zu diesem Zeitpunkt noch laufender `loadMore()` gehört zu einer ÄLTEREN Epoche —
        // sein `fetchPage` wird die neuen Zustände unten nicht mehr anfassen (Epochen-Guard dort),
        // würde `isLoadingMore` aber ohne diesen Reset auf `true` hängen lassen (der stale Aufruf
        // überspringt sein eigenes `isLoadingMore = false` ja gerade deswegen).
        isLoadingMore = false
        channels = []
        channelRawOffsets = []
        offset = 0
        reachedEnd = false
        lastLoadFailed = false
        if kind == .live {
            await loadLiveGroupChannelCountIfNeeded(epoch: epoch)
            // B-903: Ein inzwischen ersetzter Lauf darf `fetchPage` nicht mehr
            // erreichen — dort löscht er `lastLoadFailed` der neuen Liste vor jeder Epochen-Prüfung.
            guard isCurrentLoad(epoch) else { return }
        }
        await fetchPage(epoch: epoch)
        guard isCurrentLoad(epoch) else { return }
        // Schwenkte die Epoche während des Lesens um, gilt das Gelesene nicht; die Aufgaben-Kennung hat
        // den Neuaufbau ohnehin angestoßen.
        if lockEpoch == parentalControl.lockEpoch { loadedLockEpoch = lockEpoch }
        isLoadingInitial = false
    }

    /// B-533④ Task 6: Gesamtzahl DIESER Live-Gruppe für den Zap-Kontext — ein billiger Read über
    /// die vorberechnete Gruppen-Tabelle (Spec 9a „ein billiger Read"), kein Channel-Scan.
    /// Epochen-Guard wie `fetchPage`, falls ein Import währenddessen endet.
    func loadLiveGroupChannelCountIfNeeded(epoch: Int) async {
        let cache = await ChannelCacheRepository.makeBackground(modelContainer: modelContext.container)
        // B-876: Nur die Zahl der EIGENEN Gruppe; die Ansicht steht hinter dem Tor, die Gruppe ist
        // erlaubt. `.off` verbirgt hier nichts Fremdes — gelesen wird allein diese eine Zeile.
        let summaries = (try? await cache.groups(sourceIDs: [sourceID], kind: .live, locks: .off)) ?? []
        guard isCurrentLoad(epoch) else { return }
        liveGroupChannelCount = summaries.first { $0.groupTitle == groupTitle }?.channelCount
    }

    /// Nicht mehr `private` (B-533 ②, Task 5): `+TVLayout.swift`s HD-Nachlade-Schleife
    /// (`tvLoadMoreForFilter`) ruft dieselbe Pagination wie die iOS-Senderliste auf.
    func loadMore() async {
        // B-903: Während `loadInitial()` liest, gehört Seite 0 ihm. Ein Nachladen der NEUEN Epoche
        // (etwa eine noch laufende tvOS-HD-Schleife nach dem Umsortieren) läse sonst denselben Versatz
        // ein zweites Mal und hängte jede Zeile doppelt an — der Epochen-Wächter in `fetchPage` hält
        // das nicht auf, weil beide Läufe dieselbe Epoche tragen.
        guard !isLoadingInitial, !isLoadingMore, !reachedEnd else { return }
        let epoch = loadEpoch
        isLoadingMore = true
        await fetchPage(epoch: epoch)
        guard isCurrentLoad(epoch) else { return }
        isLoadingMore = false
    }

    /// Holt so lange Seiten, bis der Aufrufer etwas davon hat.
    ///
    /// **Nachbedingung — und das ist der Kern (B-607):** Diese Funktion
    /// kehrt nur zurück, wenn mindestens EINE sichtbare Zeile dazugekommen ist, ODER das
    /// Katalogende erreicht wurde, ODER **eine Abfrage fehlgeschlagen ist** (B-618), ODER die
    /// Ladung veraltet ist, ODER abgebrochen wurde.
    ///
    /// Der Fehlerausgang ist seit B-618 ein EIGENER, vierter Ausgang und ausdrücklich kein
    /// Katalogende: `lastLoadFailed` beendet die Schleife, `reachedEnd` bleibt der unvollen Seite
    /// vorbehalten. Das Flag wird zu Beginn jedes Laufs gelöscht — ein Fehlschlag kostet damit
    /// genau einen Versuch pro Auslöser, blockiert die Liste aber nicht dauerhaft.
    ///
    /// Warum das eine Schleife braucht: Der Nachlade-Auslöser hängt an der letzten SICHTBAREN
    /// Zeile. Besteht eine ganze Seite nur aus Promo-Platzhaltern, entsteht keine neue letzte
    /// Zeile — und die Pagination bliebe ohne diese Schleife stehen.
    ///
    /// **Warum ohne Rundendeckel.** Zwei Anläufe mit Deckel sind an ihrem eigenen Grenzfall
    /// gescheitert: Der Deckel selbst wurde zur Sackgasse, und der Versuch, ihn mit einem
    /// Fortsetzungs-Merkmal zu heilen, hing an einem `.task(id:)`, dessen ID die ausgelöste Arbeit
    /// selbst veränderte — SwiftUI cancelte damit die Task, die gerade lief. Jede Konstruktion,
    /// in der ein Fortsetzungs-Auslöser von einem Wert abhängt, den die ausgelöste Arbeit
    /// verändert, hat dieses Problem strukturell. Die Lehre: Ein fehlendes Fortschritts-Versprechen
    /// gehört in die Nachbedingung der Funktion, nicht in Koordinationszustand daneben.
    ///
    /// Die Schleife terminiert beweisbar: `offset` wächst je Runde um `page.count`, der Katalog
    /// ist endlich, und eine unvolle Seite setzt `reachedEnd`. Regel 7 bleibt gewahrt — jede
    /// EINZELNE Abfrage bleibt indexgestützt und auf `pageSize` gedeckelt, und im Speicher landen
    /// nur die sichtbaren Zeilen. Eine Schleife über gedeckelte Seiten IST Pagination.
    ///
    /// `Task.isCancelled` vor jeder Folgerunde: Der pathologische Fall (eine Gruppe ausschließlich
    /// aus Promo-Einträgen) darf nicht weiterlaufen, wenn der Nutzer den Screen längst verlassen hat.
    func fetchPage(epoch: Int) async {
        var scannedPages = 0
        var scannedRawRows = 0
        // Vor dem ersten `await` und damit auf demselben MainActor-Lauf wie der Epochen-Wechsel:
        // Jeder neue Lauf startet ohne Alt-Fehler, sonst bräche ein einmaliger Fehlschlag alle
        // folgenden Läufe sofort ab (B-618).
        lastLoadFailed = false
        while true {
            let before = offset
            let appended = await fetchSinglePage(epoch: epoch)
            guard isCurrentLoad(epoch) else { return }
            scannedPages += 1
            scannedRawRows += offset - before
            if appended > 0 || reachedEnd || lastLoadFailed { break }
            if Task.isCancelled || !RestartingTaskRun.isCurrentRun { return }
        }
        if scannedPages > 1 {
            // ADR 0002: nur Zahlen — kein Titel, keine Adresse. Ein Lauf über mehrere Seiten ist
            // ungewöhnlich; ohne diese Zeile wäre eine spürbare Verzögerung unerklärlich.
            Self.paginationLogger.info(
                "promo-scan pages=\(scannedPages, privacy: .public) rawRows=\(scannedRawRows, privacy: .public)"
            )
        }
    }

    static let paginationLogger = Log.channelPagination

    /// - Returns: Zahl der angehängten SICHTBAREN Zeilen (0 = die Seite bestand nur aus
    ///   Promo-Platzhaltern oder war leer).
    @discardableResult
    func fetchSinglePage(epoch: Int) async -> Int {
        let cache = await ChannelCacheRepository.makeBackground(modelContainer: modelContext.container)
        let sourceID = sourceID
        let kind = kind
        let groupTitle = groupTitle
        let offset = offset
        let pageSize = pageSize
        // B-903: vor dem `await` gelesen — die Ordnung der Epoche, die diese Seite angefordert hat.
        let liveSort = loadedLiveSort
        let page: [CachedChannelSnapshot]
        do {
            if kind == .live {
                page = try await cache.liveChannelPage(
                    sourceID: sourceID, groupTitle: groupTitle, order: liveSort, limit: pageSize, offset: offset
                )
            } else {
                page = try await cache.channels(
                    sourceID: sourceID, kind: kind, groupTitle: groupTitle, limit: pageSize, offset: offset
                )
            }
        } catch {
            // Kein eigener `CancellationError`-Zweig: `ChannelGroupDirectory.channels(…)` ist
            // `throws`, nicht `async` — das `await` oben ist ein reiner Aktor-Hop, und der wirft
            // bei Task-Abbruch nicht. Ein solcher Zweig wäre heute toter Code (dieselbe Klasse wie
            // B-613). Abbruch ist hier über zwei bestehende Wege abgedeckt: den Epochen-Guard
            // gleich unten und `Task.isCancelled` in der Schleife von `fetchPage`.
            //
            // B-618: Ein Abfragefehler ist NICHT das Katalogende. Früher stand hier
            // `reachedEnd = true`, womit ein vorübergehender Fehlschlag die Liste dauerhaft an
            // dieser Stelle abschnitt. Jetzt bricht nur die Nachlade-Schleife ab; der nächste
            // Ladeauslöser versucht es erneut.
            //
            // Epochen-Guard wie unten: Eine bereits verworfene Ladung darf die frische Epoche
            // nicht als gescheitert markieren.
            guard isCurrentLoad(epoch) else { return 0 }
            lastLoadFailed = true
            // ADR 0002: nur Zahlen. Insbesondere KEINE `localizedDescription` — die kann
            // Store-Dateipfade enthalten.
            Self.paginationLogger.error(
                "page load failed offset=\(offset, privacy: .public) pageSize=\(pageSize, privacy: .public)"
            )
            return 0
        }
        // Epochen-Guard NACH dem `await`, VOR jeder Zustands-Mutation: ist inzwischen ein
        // `loadInitial()` (Refresh nach Import-Ende) dazwischengekommen, gehört dieses Ergebnis
        // zu einer bereits verworfenen Ladung — anwenden würde die frisch resetteten `channels`
        // mit einer Vor-Refresh-Seite vermischen/verdoppeln.
        guard isCurrentLoad(epoch) else { return 0 }
        // B-607: Promo-Platzhalter (`#### … ####`) sind keine Sender und gehören nicht in die
        // Liste. Gefiltert wird HIER und nicht im Repository: Das Kriterium („mindestens vier
        // `#` irgendwo im Titel") lässt sich in einem `#Predicate` nicht ausdrücken, und eine
        // Filterung hinter der Abfrage machte die Seitengröße unbestimmt — womit der
        // Offset-Vertrag aller Aufrufer bräche (Regel 7).
        //
        // Entscheidend: `offset` und `reachedEnd` laufen weiter über die ROHE Seitenlänge. Sonst
        // würde jede gefilterte Zeile den Cursor verkürzen und beim Nachladen Sender
        // überspringen — und eine Seite aus lauter Promo-Einträgen würde als „Ende" gelesen.
        //
        // B-876 (Schicht B): Dieselbe Mengenprüfung entfernt einzeln gesperrte Sender — Liste und
        // EPG-Raster speisen sich aus `channels`, also gilt es für beide. Die Zählung bleibt roh
        // (`offset += page.count`), `rawCatalogOffset` bleibt gültig; kein neues Prädikat, kein Index.
        let visible = ChannelTitleFilter.visiblePage(
            page, pageOffset: offset,
            isVisible: PlayerZapController.visibility(contentLock: parentalControl.snapshotBox)
        )
        channels.append(contentsOf: visible.elements)
        channelRawOffsets.append(contentsOf: visible.rawOffsets)
        self.offset += page.count
        if page.count < pageSize {
            reachedEnd = true
        }
        // Now/Next bleibt strikt sichtbarkeitsbasiert: Die Zeilen selbst fragen EPG beim
        // Erscheinen ab. Ein Vorlauf über die komplette 200er-Seite führte bei großen Quellen
        // (und bei Quellen ohne EPG) zu hunderten unnötigen SwiftData-Lesevorgängen und machte
        // die Navigation nach dem ersten LiveTV-Besuch auf iOS und tvOS spürbar träge (B-547).
        return visible.elements.count
    }
}

// MARK: - Ansicht der Live-Kategorie (B-878, B-898 R8b-2): zwei unabhängige Werte, drei Zweige

extension ChannelGroupScreen {
    /// Die gespeicherte Wahl: Ansicht und „Programm anzeigen“ als zwei Werte (`LiveCategoryChoice`). Ein Altwert „EPG aus“
    /// (`plain`) liest sich als Liste ohne Programm.
    var liveChoice: LiveCategoryChoice {
        LiveCategoryChoice(storedView: liveLayoutRaw, storedProgramme: liveProgrammeRaw)
    }

    /// Der Zweig der Kategorie: reine Funktion von Wahl und Quellsignal (`LiveCategoryChoice.layout(signal:)`).
    var liveLayout: LiveCategoryLayout {
        liveChoice.layout(signal: sourceSignal)
    }

    /// Das grobe Quellsignal für Raster und Umschalter: `nil` = noch nicht gelesen, `false` bei „kein Programm“ **und**
    /// bei einem Lesefehler (im Zweifel kein Raster). Die Zeilenhöhe liest stattdessen `rowLayoutMode`.
    var sourceHasProgrammes: Bool? { sourceSignal.hasProgrammes }

    /// R8a-2 (N7, Fassung 2 F3): **der eine Layoutmodus dieser Liste**, aus dem jede Zeile ihre Höhe
    /// bezieht. Er folgt derselben Bedingung, nach der der Jetzt/Gleich-Speicher läuft (`applyProgrammeLoading`): Lädt
    /// der Speicher — Liste mit Programm, Quelle mit Programm, **unbekannt oder nicht lesbar** —, reserviert jede Zeile
    /// den vollen Block. Kompakt nur bei „Programm anzeigen“ aus und nachweislich fehlendem Programm; dort zeichnen die
    /// Zeilen kein Programm, auch wenn doch Daten eintreffen. Der Ladeweg bleibt, wie er war.
    func rowLayoutMode(showsProgramme: Bool) -> ChannelRowLayoutMode {
        ChannelRowLayoutMode.resolve(showsProgramme: showsProgramme, signal: sourceSignal)
    }

    /// Die Ansichten, die der Umschalter „Liste · Raster“ für diese Quelle anbietet. Leer = der Umschalter entfällt.
    var offeredLiveViews: [LiveCategoryView] {
        LiveCategoryChoice.offeredViews(signal: sourceSignal)
    }

    /// Ob die Senderzeilen Programmdaten (Jetzt/Gleich, Balken) zeigen und anmelden. „Programm anzeigen“ aus gilt nur für
    /// die Senderliste der Live-Kategorien; Film- und Serienlisten bleiben unberührt.
    var showsProgramme: Bool {
        kind != .live || liveLayout == .list
    }

    /// Gleicht Now/Next- und Raster-Speicher an die Ansicht an: Nur die Liste liest Now/Next, nur
    /// das Raster liest Fenster. Beide Speicher bleiben bestehen — so sind die Einträge beim
    /// Zurückschalten sofort wieder da. Idempotent.
    func applyProgrammeLoading() {
        if showsProgramme {
            nowNextStore?.resume()
        } else {
            nowNextStore?.suspend()
        }
        if kind == .live, liveLayout == .grid {
            epgGridStore?.resume()
        } else {
            epgGridStore?.suspend()
        }
    }

    /// **Die eine Schreibstelle der Wahl** (Umschalter, Menü, Apple-TV-Chips). Der Now/Next-Speicher wird vor dem Schreiben
    /// umgestellt, damit er beim Entstehen der neuen Zeilen schon im richtigen Zustand ist. Notwendig ist das nicht
    /// mehr für die Korrektheit: `rowAppeared` verbucht die Sichtbarkeit auch bei pausiertem Store,
    /// und `resume()` lädt alles Verbuchte nach — eine Änderung von außen (zweites Fenster) geht
    /// deshalb über `onChange` → `applyProgrammeLoading()` und verliert keine Anmeldung.
    ///
    /// Beide Rohwerte werden **zusammen** geschrieben, auch wenn nur einer sich ändert: Damit löst die erste Änderung den
    /// Altwert „EPG aus“ (`plain`) ab, ohne dass „Programm aus“ verloren geht.
    func writeLiveChoice(_ new: LiveCategoryChoice) {
        if new.layout(signal: sourceSignal) == .list {
            nowNextStore?.resume()
        } else {
            nowNextStore?.suspend()
        }
        liveProgrammeRaw = new.storedProgramme
        liveLayoutRaw = new.storedView
    }

    /// Auswahl des Umschalters „Liste · Raster“: die **gewählte** Ansicht.
    var liveViewSelection: Binding<LiveCategoryView> {
        Binding(
            get: { liveChoice.view },
            set: { newValue in
                var choice = liveChoice
                choice.view = newValue
                writeLiveChoice(choice)
            }
        )
    }

    /// Schalter „Programm anzeigen“ (Menü der Leiste, Chip auf dem Apple TV).
    var liveProgrammeSelection: Binding<Bool> {
        Binding(
            get: { liveChoice.showsProgramme },
            set: { newValue in
                var choice = liveChoice
                choice.showsProgramme = newValue
                writeLiveChoice(choice)
            }
        )
    }

    /// Ob „Programm anzeigen“ etwas bewirkt: nicht im Raster, nicht bei einer Quelle ohne Programmdaten (dann im Menü
    /// ausgegraut; der Wert bleibt stehen).
    var programmeSwitchAppliesNow: Bool {
        liveLayout != .grid && LiveCategoryChoice.programmeSwitchApplies(signal: sourceSignal)
    }

    /// Die Live-Senderliste der Plattform. `showsProgramme == false` baut dieselben Zeilen mit
    /// `nowNextStore: nil` — Name und Favoriten-Stern, ohne `TimelineView` und ohne Anmeldung.
    @ViewBuilder
    func liveListBranch(showsProgramme: Bool, title: String) -> some View {
        #if os(tvOS)
        tvLiveChannelList(showsProgramme: showsProgramme)
        #else
        liveChannelList(showsProgramme: showsProgramme, title: title)
        #endif
    }
}

extension LiveCategoryView {
    /// Beschriftung im Umschalter.
    var localizedTitle: String {
        switch self {
        case .list: String(localized: "Liste")
        case .grid: String(localized: "Raster")
        }
    }
}

#if !os(tvOS)
/// B-787 PR 2: iOS/iPadOS-Live-Liste, hier statt in `ChannelGroupScreen.swift` untergebracht,
/// weil sie den Struct-Rumpf dort über die SwiftLint-`type_body_length`-Schwelle (250 Zeilen)
/// geschoben hätte — reine Platzierung, kein Zusammenhang mit dem Ladepfad oben. Auf `internal`
/// statt `private` angehoben, was von hier aus gebraucht wird, ist an den jeweiligen
/// Deklarationen in `ChannelGroupScreen.swift` dokumentiert.
extension ChannelGroupScreen {
    /// Live-Senderliste. **Bewusst kein** `channelRow(for:)`/`routedChannelRow`
    /// (B-787): deren
    /// `selectedChannelBinding`-Setter baut `rawCatalogOffset: nil`, nur
    /// `selectChannel(_:windowIndex:)` übersetzt über `channelRawOffsets` in den rohen
    /// Katalog-Index. Live-Zeilen routen nie auf eine Detailseite — ein direkter `onTap` reicht.
    ///
    /// `showsProgramme == false` ist „Programm anzeigen“ aus (B-878): dieselben Zeilen ohne Store.
    func liveChannelList(showsProgramme: Bool, title: String) -> some View {
        List {
            // R8a-2 (N6): Titel- und Umschalter-Zeile sind die ersten Zeilen der Liste und scrollen mit. Der feste
            // Kopf samt deckender Fläche entfällt; beide Zeilen tragen weder Einrückung noch Trenner noch Fläche.
            liveHeaderRows(title: title)
            ForEach(liveIndexedChannels) { indexed in
                liveChannelRow(for: indexed, showsProgramme: showsProgramme)
                    // Ein-Schuss-Nachladen: Muster `ChannelGroupScreen.list`. `loadMore()` trägt
                    // den `!isLoadingMore`-Guard bereits selbst (oben in dieser Datei).
                    .task {
                        guard indexed.index == channels.count - 1 else { return }
                        await loadMore()
                    }
            }
            // B-798: randlose Senderliste sitzt auf dem Boden wie der angepinnte Titel.
            // `leinwandListRowBackground` wäre die erhöhte Karte — hier liest sie sich als Kante.
            .leinwandFloorListRowBackground(colorScheme)
            if isLoadingMore {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .leinwandFloorListRowBackground(colorScheme)
                .accessibilityLabel(Text("Weitere Sender werden geladen"))
            }
        }
        .listStyle(.plain)
        // **Titel und Umschalter liegen in Liste und Raster an derselben Stelle (N6):** Die Systemmindesthöhe einer
        // Listenzeile (rund 52 pt) zentrierte den Umschalter (rund 40 pt hoch) in seiner Zeile, im Raster stünde er rund
        // 6 pt höher. Ohne Mindesthöhe hat die Zeile die Höhe ihres Inhalts, wie der Umschalter über dem Raster. Alle
        // übrigen Zeilen sind höher als jede Systemmindesthöhe (`ChannelRowMetrics.minimumHeight`).
        .environment(\.defaultMinListRowHeight, 0)
    }

    /// Nutzt `ChannelGroupIndexedRow` aus `ChannelGroupScreen.swift` —
    /// dieselbe Zeilen-Identität wie die uebrige Gruppenliste, keine eigene Kopie der Regel.
    private var liveIndexedChannels: [ChannelGroupIndexedRow] {
        channels.enumerated().map { ChannelGroupIndexedRow(index: $0.offset, channel: $0.element) }
    }

    /// Eigene Live-Zeile statt `channelRow(for:)` (Begründung s. `liveChannelList`).
    ///
    /// **`.equatable()`-Beweis** (Beweisliste in `ChannelRow.swift:74–80` ergänzt): Die
    /// `onTap`-Closure fängt `channel` UND `indexed.index`; `ChannelGroupIndexedRow.id` ist
    /// `"\(index)|\(channel.id)"`. Ein Platzwechsel (z. B. nach `loadInitial()`-Reset) erzeugt
    /// damit eine neue `ForEach`-Identität und eine frische Zeile mit frischer Closure — die
    /// alte Closure überlebt einen Indexwechsel innerhalb derselben Identität nie, also bleibt
    /// eine als „gleich" übersprungene Zeile immer beim selben Sender.
    @ViewBuilder
    private func liveChannelRow(for indexed: ChannelGroupIndexedRow, showsProgramme: Bool) -> some View {
        let channel = indexed.channel
        let isFavorite = favoriteStreamIDs.contains(channel.streamID)
        ChannelRow(
            channel: channel,
            nowNextStore: showsProgramme ? nowNextStore : nil,
            isFavorite: isFavorite,
            isLocked: parentalControl.marksLocked(channel),
            layoutMode: rowLayoutMode(showsProgramme: showsProgramme),
            onTap: { selectChannel(channel, windowIndex: indexed.index) }
        )
        .equatable()
        .listRowInsets(liveListRowInsets)
        .contextMenu {
            favoriteToggleButton(for: channel, isFavorite: isFavorite)
            ParentalChannelLockMenuItem(channel: channel)
        }
        #if os(iOS)
        .swipeActions(edge: .trailing) {
            favoriteToggleButton(for: channel, isFavorite: isFavorite)
        }
        #endif
    }

    /// Rand der Zeilen aus der gemessenen Fensterbreite (`GridMetrics.margin`: 20 unter 520 pt, sonst 32), nie aus der
    /// Size Class (R8a-2, Plan 6.1). Derselbe Wert trägt Titel und Umschalter.
    private var liveListHorizontalInset: CGFloat {
        GridMetrics(windowWidth: effectiveWindowWidth).margin
    }

    private var liveListRowInsets: EdgeInsets {
        EdgeInsets(
            top: 0, leading: liveListHorizontalInset, bottom: 0, trailing: liveListHorizontalInset
        )
    }
}

#endif

/// B-876: Auch eine neue Lese-Epoche (Sperrstand, Katalog-Zähler) liest die Liste neu.
struct ChannelGroupLoadID: Equatable {
    let importPresented: Bool
    let lockEpoch: ContentLockEpoch
}

/// B-876 PR 7a: Eine **gehaltene Liste mit ihrer eigenen Lese-Epoche**.
///
/// Wer neben der Hauptlesung eine zweite Datenmenge hält (tvOS-★-Bestand, Quellen-Favoriten), darf
/// sie nicht als mitgültig ansehen, weil die Hauptlesung ihre Epoche trägt: Beide laden unabhängig.
/// Diese Hülle bindet die Daten an die Epoche, unter der sie gelesen wurden.
///
/// - `visible(for:)` ist die **synchrone Darstellung**: unter greifender Sperre und bei abweichender
///   Epoche leer, noch vor jedem `await` des Neuladens. Offene Stände zeigen immer.
/// - `load` übernimmt ein Ergebnis **nur bei unveränderter Epoche** und ohne Abbruch.
struct EpochBoundList<Element>: Equatable, Sendable where Element: Equatable & Sendable {
    private(set) var items: [Element] = []
    private(set) var epoch: ContentLockEpoch?

    init() {}

    /// Die Elemente, die unter `current` gezeigt werden dürfen.
    func visible(for current: ContentLockEpoch) -> [Element] {
        current.permitsData(builtFor: epoch) ? items : []
    }

    /// Liest unter der beim Start erfassten Epoche und liefert das Ergebnis nur zurück, wenn die
    /// Epoche beim Übernehmen noch dieselbe ist und die Aufgabe nicht abgebrochen wurde.
    @MainActor
    static func read(
        current: () -> ContentLockEpoch,
        _ lookup: (ContentLockSnapshot) async -> [Element]
    ) async -> EpochBoundList? {
        let started = current()
        let result = await lookup(started.snapshot)
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun, current() == started else { return nil }
        var list = EpochBoundList()
        list.items = result
        list.epoch = started
        return list
    }
}

// MARK: - B-903

extension ChannelGroupScreen {
    // MARK: - Live-Auswahl (aus `ChannelGroupScreen.swift` verschoben, B-903: Längengrenze)

    /// **Die Auswahl, die ein Tap auf eine LIVE-Zeile erzeugt** — als reine Funktion heraus-
    /// gezogen, damit die Invariante prüfbar ist statt nur im View-Code
    /// zu stehen.
    ///
    /// **Worum es geht:** Live-Zeilen dürfen NICHT über `routedChannelRow`/
    /// `selectedChannelBinding` gehen. Dessen Setter baut `rawCatalogOffset: nil`; die Liste
    /// spielte dann zwar den richtigen Sender, das Zappen im Player griffe aber daneben — ohne
    /// Compiler-Fehler, nur am Gerät sichtbar. Nur dieser Weg übersetzt die Fensterposition über
    /// `channelRawOffsets` in den rohen Katalog-Index.
    ///
    /// **Was der Test damit belegt und was nicht:** `ChannelGroupLiveZapHostedTests` prüft, dass
    /// dieser Weg den Offset trägt und der Router-Weg ihn verliert. Dass die Live-Zeile
    /// tatsächlich HIER hereinkommt, beweist er nicht — dafür bräuchte es einen UI-Test, der die
    /// Zeile antippt. Wer die Verdrahtung anfasst, prüft sie am Gerät.
    nonisolated static func liveSelection(
        channel: CachedChannelSnapshot,
        windowIndex: Int?,
        channelRawOffsets: [Int],
        liveSort: LiveChannelSortOrder
    ) -> ChannelPlaybackSelection {
        ChannelPlaybackSelection(
            channel: channel,
            rawCatalogOffset: LiveZapStartMapping.rawCatalogOffset(
                windowIndex: windowIndex,
                in: channelRawOffsets
            ),
            liveSort: liveSort
        )
    }

    // MARK: - Sortierung der Live-Senderliste (B-903)

    /// Neu lesen nach einem Sortierwechsel — nur in der Live-Liste und nur, wenn die Wahl von der
    /// gelesenen Ordnung abweicht (das Setzen derselben Option bleibt folgenlos). Während eines
    /// Imports liest der Abschluss-Auslöser (`.task(id:)`) ohnehin neu, mit der dann gültigen Wahl.
    func reloadAfterLiveSortChange() {
        guard kind == .live, !importController.isPresented,
              LiveChannelSortOrder(storedValue: liveSortRaw) != loadedLiveSort else { return }
        Task { await loadInitial() }
    }

    /// Menü der Leiste (A5, R8b-2): der Abschnitt „Sortieren“ nach dem Muster `CatalogGroupGridScreen.sortMenu` — Knopfzeilen
    /// mit Häkchen, bewusst kein `Picker` (B-416), das Häkchen zeigt den Wunsch (`liveSortRaw`) — und darunter der Schalter
    /// „Programm anzeigen“. Der Schalter ist im Raster und bei einer Quelle ohne Programmdaten ausgegraut (er bewirkt dort
    /// nichts); sein Wert bleibt stehen. Im Raster zeigt er dabei immer das Häkchen (B-982).
    var liveOptionsMenu: some View {
        let current = LiveChannelSortOrder(storedValue: liveSortRaw)
        return Menu {
            Section("Sortieren") {
                ForEach(LiveChannelSortOrder.allCases, id: \.self) { option in
                    Button {
                        liveSortRaw = option.rawValue
                    } label: {
                        if current == option {
                            Label(Self.liveSortLabel(option), systemImage: "checkmark")
                        } else {
                            Text(Self.liveSortLabel(option))
                        }
                    }
                }
            }
            Section {
                Toggle("Programm anzeigen", isOn: liveProgrammeMenuSelection)
                    .disabled(!programmeSwitchAppliesNow)
            }
        } label: {
            Label("Optionen", systemImage: "ellipsis.circle")
        }
        #if !os(tvOS)
        // DES-0011: Toolbar-Symbole monochrom (s. `CatalogGroupGridScreen.sortMenu`).
        .tint(.primary)
        #endif
    }

    static func liveSortLabel(_ order: LiveChannelSortOrder) -> LocalizedStringKey {
        switch order {
        case .playlist: "Anbieter-Reihenfolge"
        case .nameAsc: "A–Z"
        case .nameDesc: "Z–A"
        }
    }
}

/// **Besitz eines Laufs je Lade-Epoche** (B-903). Ein Lauf einer ersetzten Liste darf
/// den der neuen weder aussperren noch dessen Besitz freigeben — sonst bliebe die neue Liste ohne
/// Nachladen stehen. Reiner Wert, damit die Regel ohne Ansicht prüfbar ist.
struct LoadEpochClaim: Equatable {
    private(set) var owner: Int?

    /// Übernimmt den Besitz für `epoch`. Abgelehnt nur, wenn dieselbe Epoche schon läuft; ein
    /// Besitz einer älteren Epoche wird übernommen.
    mutating func claim(_ epoch: Int) -> Bool {
        guard owner != epoch else { return false }
        owner = epoch
        return true
    }

    /// Gibt frei — nur, wenn `epoch` noch der Besitzer ist.
    mutating func release(_ epoch: Int) {
        if owner == epoch { owner = nil }
    }

    /// Ein gehaltener Bestand gilt nur für die Epoche, unter der er gelesen wurde.
    static func current<Element>(_ items: [Element], loadedFor: Int?, now: Int) -> [Element] {
        loadedFor == now ? items : []
    }
}
