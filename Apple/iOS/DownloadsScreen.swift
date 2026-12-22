import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import SwiftData
import SwiftUI
import IPTVDownloads

/// Die Liste der Downloads (B-624, PR 5).
///
/// **Der einzige Ort, an dem alle Downloads sichtbar sind** — und der einzige Einstieg in die
/// Offline-Wiedergabe ohne Detailseite. Er erreicht die Zeilen über `@Query`, nicht über den
/// Coordinator: Die Liste soll sich von selbst aktualisieren, während im Hintergrund geladen
/// wird, und dafür ist SwiftData die vorgesehene Verbindung.
struct DownloadsScreen: View {
    @Environment(\.downloadUIController) private var controller
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.modelContext) private var modelContext
    @Environment(ArtworkLoaderProvider.self) private var artworkLoaderProvider
    @Environment(ParentalControlModel.self) private var parentalControl
    // Neueste zuerst: Was gerade lädt, ist das, wonach man sucht.
    @Query(sort: \OfflineDownload.createdAt, order: .reverse) private var rows: [OfflineDownload]
    @State private var networkClass: DownloadNetworkClass?
    /// B-860: Quelle → Name des anderen Geräts, das ihren Zugang gerade belegt (Laufzeit, nie gespeichert).
    @State private var remoteBlocks: [UUID: String] = [:]
    @State private var playbackItem: PlayableItem?
    @State private var downloadPrompt = DownloadPromptState()
    /// B-677: Anzeige-Cache für TMDB-Treffer, wie in jeder anderen Liste. Der Loader dahinter ist
    /// app-weit geteilt (`ArtworkLoaderProvider`) — dieselbe Drossel, dieselbe Fehltreffer-Memoisierung.
    @State private var artworkStore: RailArtworkStore?
    /// Katalog-Eintrag je Downloads-Zeile — als **Wert**, nicht als SwiftData-Objekt: Ein
    /// gehaltenes Modellobjekt überlebte das Löschen seiner Zeile nicht sauber, und gebraucht
    /// werden ohnehin nur Name, Logo und Art.
    @State private var channelsByRowID: [UUID: CachedChannelSnapshot] = [:]
    /// B-677 Teil B: die lokal gespeicherten Vorschaubilder — leer, solange keins abgelegt wurde.
    @State private var localArtworkByRowID: [UUID: URL] = [:]
    /// B-972: das gezeigte Plakat je Zeile; es wechselt nicht, solange die Liste offen ist.
    @State private var heldPosters: [UUID: String] = [:]
    /// B-876 PR 8: die Urteile des Jugendschutzes über die Zeilen, gebunden an die Lese-Epoche, für die
    /// sie gelesen wurden (`DownloadLockVerdicts`). Ohne greifende Sperre bleibt das `nil`, und es gibt
    /// keine zusätzliche Abfrage.
    @State private var lockVerdicts: DownloadLockVerdicts?
    /// B-919: die PIN-Eingabe aus „Gesperrte Inhalte anzeigen" am Listenende.
    @State private var pinSheetMode: ParentalPINMode?
    /// B-919: Die Sitzung wurde von hier aus geöffnet. Solange sie offen bleibt, bietet die Liste
    /// „Wieder sperren" an — auch wenn der letzte gesperrte Download inzwischen gelöscht ist.
    @State private var unlockedHere = DownloadRelockOffer()
    /// B-898 R10a-5: gemessene Fensterbreite; Rand und Titel rechnen nach ihr, nie nach der Size Class.
    @State private var windowWidth: CGFloat = 0

    /// Die Zeilen, die der Jugendschutz zeigt (B-876 PR 8): alle, solange nichts verbirgt; sonst nur die mit
    /// Urteil dieser Lese-Epoche. Ein Download folgt der Sperre seiner Kategorie (Katalogzeile, beim
    /// Einreihen festgehaltener Gruppentitel, bei Folgen die Serie); ein **alter Download ohne
    /// Zuordnung bleibt sichtbar** (Nutzerentscheid 5).
    private var visibleSnapshots: [DownloadSnapshot] {
        DownloadLockVisibility.visible(
            DownloadSnapshot.liveSnapshots(from: rows), epoch: parentalControl.lockEpoch, verdicts: lockVerdicts
        )
    }

    private var visibleRowIDs: Set<UUID> { Set(visibleSnapshots.map(\.id)) }

    var body: some View {
        // B-919: EIN gebündelter Satz lebender Zeilen je Aufbau — Sichtbarkeit, Fußzeile und
        // Schlösser lesen alle denselben. Eine im Registry-Kontext gerade gelöschte Zeile, die `@Query` noch
        // führt, zählt so nirgends mehr mit.
        let live = DownloadSnapshot.liveSnapshots(from: rows)
        let liveIDs = Set(live.map(\.id))
        let visible = DownloadLockVisibility.visible(live, epoch: parentalControl.lockEpoch, verdicts: lockVerdicts)
        let footer = listFooter(liveIDs: liveIDs)
        List {
            // Eigener Abschnitt: Sonst gehört der Titel zur ersten Kartengruppe, und deren obere Ecken bleiben eckig.
            Section { titleRow }
            if rows.isEmpty {
                emptyState
            } else if DownloadLockVisibility.isAwaitingVerdict(epoch: parentalControl.lockEpoch, verdicts: lockVerdicts) {
                // Unter greifender Sperre zeigt die Liste nichts, bis das Urteil dieser Epoche da ist.
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .listRowBackground(Color.clear)
            } else if visible.isEmpty {
                // B-919: Ist alles verborgen, steht nur der Weg zur PIN da — „Keine Downloads" wäre falsch.
                if footer == nil { emptyState }
            } else {
                // Einmal je Auswertung gebündelt (höchstens zwei Fetches, nicht zwei je Zeile);
                // danach arbeitet die Liste nur noch mit Werten. Eine Zeile, die der Speicher nicht
                // mehr kennt, fehlt hier einfach.
                let marked = markedLockedIDs(liveIDs: liveIDs)
                ForEach(visible, id: \.id) { snapshot in
                    downloadRow(snapshot, isLocked: marked.contains(snapshot.id))
                    // B-647: derselbe Weg wie bei den Nachbarbildschirmen statt eines eigenen
                    // `listRowBackground` — inhaltlich identisch, aber die Zeile ändert sich mit,
                    // falls die Flächenregel je angepasst wird.
                        .leinwandListRowBackground(colorScheme)
                }
            }
            if let footer {
                downloadsFooterRow(footer)
            }
        }
        // **B-647: Die Seite lag als einzige auf der grauen Systemfläche.** Sie ist über
        // *Mehr → Downloads* erreichbar und steht damit unmittelbar neben Bildschirmen, die warm
        // hinterlegt sind — beim Wechsel dorthin brach das Bild sichtbar. `leinwandFormBackground`
        // blendet den System-Hintergrund der `List` aus und legt die CINÉ-Fläche darunter; genau
        // so lösen es Favoriten, Kanalgruppen, Katalograster und der Mehr-Hub.
        .leinwandFormBackground(colorScheme)
        .leinwandScrollContentMargins(GridMetrics(windowWidth: effectiveWindowWidth).margin)
        .background(DesignTokens.background(for: colorScheme))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        // B-677 / B-954: Kehraus getrennt von der Sichtbarkeit — hängt allein an der vollständigen
        // Zeilenmenge, damit lokale Bilder verborgener Downloads geschützt bleiben und Epochenwechsel
        // keinen unnötigen Dateisystem-Kehraus auslösen.
        .task(id: rows.map(\.id)) {
            await controller.sweepArtwork(Set(rows.map(\.id)))
        }
        // B-677 / B-954: EIN gebündelter Bild- und Katalog-Lauf je Änderung der sichtbaren Zeilen
        // oder der Lese-Epoche — nie bei Fortschritts-Ticks. Ändert sich die Sperr-Epoche (z. B.
        // Sperren), bricht SwiftUI einen laufenden Abruf sofort ab; trifft das Urteil einer Epoche
        // ein oder wird entsperrt, startet der Lauf für die sichtbaren Zeilen.
        .restartingTask(id: artworkTaskKey) { await resolveArtwork() }
        // B-876 PR 8: Das Urteil je Zeile fällt im Resolver (Klammer des Katalogs) und gilt nur für die
        // Epoche, unter der es gelesen wurde. Ohne greifende Sperre läuft hier nichts.
        .restartingTask(id: LockVerdictKey(epoch: parentalControl.lockEpoch, rowIDs: rows.map(\.id))) {
            await refreshLockVerdicts()
        }
        .leinwandPageBar("Downloads", showsTitle: true)
        .downloadNetworkClassUpdates(controller, networkClass: $networkClass)
        .downloadRemoteBlockUpdates(controller, blocks: $remoteBlocks)
        .fullScreenCover(item: $playbackItem) { item in
            PlayerScreen(item: item, source: nil)
        }
        .downloadPrompt(downloadPrompt)
        .parentalUnlockPresentation(item: $pinSheetMode)
        .onChange(of: parentalControl.isSessionOpen) { _, isOpen in
            unlockedHere.sessionChanged(isOpen: isOpen)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Keine Downloads", systemImage: "arrow.down.circle")
        } description: {
            Text("Filme und Folgen, die du herunterlädst, erscheinen hier und lassen sich ohne Netz abspielen.")
        }
        .listRowBackground(Color.clear)
    }

    /// Nur fertige Zeilen sind Abspiel-Buttons. Alle anderen bleiben normale Zeilen, damit ihre
    /// Wischaktionen nicht durch einen deaktivierten Eltern-Button mitgesperrt werden.
    @ViewBuilder
    private func downloadRow(_ snapshot: DownloadSnapshot, isLocked: Bool) -> some View {
        switch DownloadRowInteractionPlan.mode(for: snapshot.status) {
        case .playable:
            Button { open(snapshot) } label: { rowContent(snapshot, isLocked: isLocked) }
                .buttonStyle(.plain)
        case .actionsOnly:
            rowContent(snapshot, isLocked: isLocked)
        }
    }

    private func rowContent(_ snapshot: DownloadSnapshot, isLocked: Bool) -> some View {
        DownloadsRowView(
            snapshot: snapshot, networkClass: networkClass,
            // **Die lokale Datei gewinnt** (B-677 Teil B): Sie ist offline da, sie ist schon auf
            // die gebrauchte Größe gebracht, und sie erspart einen Netzweg. Nur wenn es sie noch
            // nicht gibt, zählt die Adresse aus dem Netz.
            // B-972: gezeigt wird der festgehaltene Wert (`holdPosters`).
            posterURL: heldPosters[snapshot.id],
            onPosterUnavailable: { posterFailed($0, kind: $1, for: snapshot) },
            blockingDevice: snapshot.sourceID.flatMap { remoteBlocks[$0] },
            isLocked: isLocked,
            action: { perform($0, on: snapshot) }
        )
    }

    private struct LockVerdictKey: Equatable {
        let epoch: ContentLockEpoch
        let rowIDs: [UUID]
    }

    /// Fällt das Urteil über alle Zeilen. Antworten einer überholten Epoche werden verworfen
    /// (`epoch` wird vor und nach dem Warten verglichen); ein Lesefehler im Resolver sperrt die Zeile.
    ///
    /// B-919: In offener Sitzung mit Markierungsliste läuft dieselbe Prüfung für die Schlösser; ohne
    /// Jugendschutz bleibt es bei keiner Abfrage.
    private func refreshLockVerdicts() async {
        let epoch = parentalControl.lockEpoch
        guard epoch.snapshot.isEnforcing || epoch.scope.marking != nil else {
            lockVerdicts = nil
            return
        }
        let resolver = await ContentLockResolver.makeBackground(modelContainer: modelContext.container)
        let verdicts = await resolver.downloadLockVerdicts(
            DownloadSnapshot.liveSnapshots(from: rows), epoch: epoch
        )
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun, epoch == parentalControl.lockEpoch else { return }
        lockVerdicts = verdicts
    }

    /// Quelle + Art bilden zusammen den Bereich, in dem eine Stream-Kennung eindeutig ist.
    private struct Scope: Hashable {
        let sourceID: UUID
        let kind: ChannelKind
    }

    private func open(_ snapshot: DownloadSnapshot) {
        guard snapshot.status == .completed else { return }
        // **Ohne Quelle** (PR 4): Für einen Offline-Titel wird keine erfunden. Fehlt die Datei
        // wider Erwarten, sagt der Player das — statt online zu streamen, was hier niemand
        // erwartet hat.
        playbackItem = PlayableItem(download: snapshot)
    }

    private func perform(_ action: DownloadAction, on snapshot: DownloadSnapshot) {
        Task {
            switch action {
            case .start:
                break
            case .cancel:
                _ = await controller.cancelDownload(snapshot.id)
            case .retry:
                guard let preparation = await controller.prepareRetry(for: snapshot) else { return }
                downloadPrompt.handle(preparation.prompt) { allowsCellular in
                    Task {
                        await controller.confirmRetry(preparation, allowsCellular: allowsCellular)
                    }
                } onDismiss: {
                    Task { await controller.dismissRetry(preparation) }
                }
            case .remove:
                let outcome = await controller.removeDownload(snapshot.id)
                // Die Ablehnung ist kein Fehler, sondern Schutz: Die Datei unter dem laufenden
                // Player wegzuziehen sähe für die Wiedergabe wie ein defekter Film aus.
                if outcome == .rejectedPlaybackActive {
                    downloadPrompt.showRemovalRejected()
                }
            }
        }
    }
}

// MARK: - Bild je Zeile (B-677, B-954)

private extension DownloadsScreen {
    /// Identität des gebündelten Bild- und Katalog-Laufs (B-677, B-954): bindet den Lauf an die
    /// Lese-Epoche und die aktuell sichtbaren Zeilen. Der Fortschritt einer Zeile gehört bewusst
    /// NICHT hinein — ein Fortschrittsbalken darf keinen Datenbank- oder Netzzugriff auslösen.
    struct ArtworkTaskKey: Equatable {
        let epoch: ContentLockEpoch
        let visibleIDs: [UUID]
        let catalogLookupKeys: [String]
    }

    var artworkTaskKey: ArtworkTaskKey {
        ArtworkTaskKey(
            epoch: parentalControl.lockEpoch,
            visibleIDs: visibleSnapshots.map(\.id),
            catalogLookupKeys: artworkLookupKey
        )
    }

    /// Thread-sichere Freigabe für ausgehende Bild- und Anreicherungs-Aufträge (B-954): prüft am
    /// aktuellen `snapshotBox`-Stand, ob die beim Start geprüfte Sperr-Revision noch steht.
    /// Ein Sperrwechsel (offen → gesperrt oder verschärfte Sperrliste) widerruft die Freigabe
    /// synchron bis in den Plakat- und TMDB-Speicher.
    func makeArtworkAllowance() -> @Sendable () -> Bool {
        let snapshotBox = parentalControl.snapshotBox
        let captured = snapshotBox.reading
        return {
            let current = snapshotBox.reading
            if !current.snapshot.isEnforcing { return true }
            return captured.snapshot.isEnforcing && current.revision == captured.revision
        }
    }

    /// Identität des Katalog-Nachschlags: die Menge der Zeilen, für die überhaupt ein Eintrag in
    /// Frage kommt. Der Zustand einer Zeile gehört bewusst NICHT hinein — ein Fortschrittsbalken,
    /// der sekündlich springt, darf keinen Datenbankzugriff auslösen.
    var artworkLookupKey: [String] {
        rows.compactMap { row in
            guard needsCatalogLookup(row), let sourceID = row.sourceID else { return nil }
            return "\(sourceID.uuidString)|\(row.kind.rawValue)|\(row.streamID)"
        }
    }

    /// **Die eine Bedingung für den Katalog-Nachschlag** (B-695) — bewusst an genau einer Stelle.
    /// Zwei getrennt gepflegte Prädikate wären die nächste Fundquelle: Der Nachschlag und die
    /// Identität dessen, was nachgeschlagen wird, müssen dieselbe Antwort geben.
    ///
    /// Gefragt wird nur noch für Zeilen **ohne** eigenes Anbieterbild. Neue Downloads bringen es
    /// seit B-695 selbst mit; Bestandszeilen und Anbieter ohne Bild fallen weiter auf den Katalog
    /// zurück. Der Nachschlag verschwindet deshalb nicht — er wird nur seltener gebraucht.
    func needsCatalogLookup(_ row: OfflineDownload) -> Bool {
        storedArtworkURL(row.providerArtworkURL) == nil && hasCatalogIdentity(row)
    }

    /// Eine leere Zeichenkette ist keine Adresse — dieselbe Regel wie in `DownloadArtworkPlan`.
    func storedArtworkURL(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return value
    }

    /// Ob die Kennung dieser Zeile im Katalog überhaupt **dasselbe Ding** bezeichnet.
    ///
    /// **Bei einer Xtream-Folge tut sie das nicht.** Die Zeile trägt die Kennung der *Folge* und
    /// die Art `.series` — im Katalog stehen unter `.series` aber die *Serien*, geschlüsselt nach
    /// Serien-Kennung (`ImportMapping.xtreamSeries`). Der Nachschlag fragt also in einem fremden
    /// Nummernraum. Meist geht er ins Leere, und das wäre harmlos; treffen sich beide Räume aber
    /// zufällig in einer Zahl — beides sind fortlaufende Anbieter-Nummern —, liefert er eine
    /// **völlig andere Serie**, und deren Cover landete an dieser Zeile. Ein falsches Bild ist
    /// schlimmer als gar keins.
    ///
    /// **Bei einer M3U-Folge stimmt die Kennung dagegen**, weil dort die Katalogzeile selbst die
    /// Folge ist. Unterscheidbar sind die beiden am tokenstabilen Resolver-Schlüssel: Ihn trägt
    /// nur der M3U-Weg (`PlayableItem.init(downloadEpisode:)`, beide Fassungen).
    ///
    /// Filme sind nicht betroffen — deren Kennung ist in beiden Welten dieselbe.
    func hasCatalogIdentity(_ row: OfflineDownload) -> Bool {
        row.episodeSeriesTitle == nil || row.normalizedStreamKey != nil
    }

    /// Die entschiedene Bildadresse — `nil` heißt Platzhalter.
    ///
    /// Gelesen wird hier im Body, damit ein TMDB-Treffer, der erst Sekunden später eintrifft, die
    /// Zeile von selbst nachzieht (`RailArtworkStore` ist `@Observable`). Das ist billig: Es sind
    /// Wörterbuch-Zugriffe, kein Netz und keine Datenbank.
    func posterURL(for snapshot: DownloadSnapshot) -> String? {
        let seriesTitle = snapshot.episodeSeriesTitle
        // B-695: Bringt die Zeile ihr eigenes Anbieterbild mit, ist der Katalog nicht gefragt —
        // weder für das Bild noch für den TMDB-Nachschlag über den Katalog-Eintrag. Letzterer
        // liefert bei vorhandenem Anbieterbild ohnehin nichts (dieselbe Sperre wie in jeder
        // anderen Liste), die Reihenfolge unten ändert sich dadurch also nicht.
        if let gespeichert = storedArtworkURL(snapshot.providerArtworkURL) {
            return DownloadArtworkPlan.posterURL(
                hasSeriesTitle: seriesTitle != nil,
                seriesPosterURL: seriesTitle.flatMap { artworkStore?.posterURL(seriesTitle: $0) },
                channelPosterURL: nil,
                channelLogoURL: gespeichert
            )
        }
        let channel = channelsByRowID[snapshot.id]
        return DownloadArtworkPlan.posterURL(
            hasSeriesTitle: seriesTitle != nil,
            // Ohne `providerPosterURL` — die B-584-Lehre: Das Logo einer M3U-Folge ist häufig ein
            // Standbild aus der Folge und verdrängte damit das richtige Serien-Cover.
            seriesPosterURL: seriesTitle.flatMap { artworkStore?.posterURL(seriesTitle: $0) },
            channelPosterURL: channel.flatMap { artworkStore?.posterURL(for: $0) },
            channelLogoURL: channel?.logoURL
        )
    }

    /// Schlägt die Katalog-Einträge der aktuellen Downloads nach und stößt die TMDB-Anreicherung an.
    ///
    /// **Warum gebündelt und nicht je Zeile:** Der Nachschlag läuft über die indexgestützte
    /// Dreifach-Form (Kennung + Quelle + Art) und fasst alle Zeilen einer Quelle zu einer Abfrage
    /// zusammen. Eine Downloads-Liste ist von Natur aus klein — jeder Eintrag ist eine Datei auf
    /// dem Gerät —, und die Abfrage teilt sich intern ohnehin in Blöcke.
    func resolveArtwork() async {
        if artworkStore == nil {
            artworkStore = artworkLoaderProvider.sharedArtworkStore
        }
        var resolved: [UUID: CachedChannelSnapshot] = [:]
        var idsByScope: [Scope: [String]] = [:]
        var rowsByScope: [Scope: [String: [UUID]]] = [:]
        // Verborgene Downloads bekommen weder Katalog-Nachschlag noch Anreicherung (B-876 PR 8).
        let shown = visibleRowIDs
        for row in rows where shown.contains(row.id) {
            // Kennungen aus einem fremden Nummernraum gar nicht erst fragen (s. `hasCatalogIdentity`).
            guard needsCatalogLookup(row), let sourceID = row.sourceID else { continue }
            let scope = Scope(sourceID: sourceID, kind: row.kind)
            idsByScope[scope, default: []].append(row.streamID)
            rowsByScope[scope, default: [:]][row.streamID, default: []].append(row.id)
        }
        for (scope, streamIDs) in idsByScope {
            // Downloads-Liste: Dekoration, kein Sperrort (B-876 PR 8). Ob eine Zeile erscheint, entscheidet
            // allein `DownloadLockVisibility` (Urteil des Resolvers); dieser Nachschlag dekoriert nur
            // Zeilen, die bereits sichtbar sind (`shown` oben), und darf deshalb ohne Sperr-Urteil lesen.
            let channels = (try? CachedChannelLookup.channels(
                in: modelContext, streamIDs: streamIDs, sourceID: scope.sourceID, kind: scope.kind,
                locks: .off,
                // **Auch anbieterseitig ausgeblendete Gruppen**. Die Invariante, die
                // das erlaubt: Ob diese Zeile erscheint, entscheidet allein die Downloads-Tabelle
                // — der Katalog-Nachschlag **dekoriert** eine bereits sichtbare Zeile und
                // entscheidet nie über ihr Erscheinen. Ihr Titel steht ohnehin aus dem Download
                // selbst da. Ohne dies verlöre ausgerechnet ein Film aus einer `##`-Gruppe sein
                // Bild, während eine Serienfolge daneben ihres behält — die holt es über den
                // Serientitel und geht an dieser Prüfung ohnehin vorbei. Das wäre eine
                // unbeabsichtigte Ungleichheit, kein Schutz.
                includingSourceHidden: true
            )) ?? []
            for channel in channels {
                // Erste Zeile gewinnt: M3U-Duplikate (derselbe Stream in mehreren Gruppen) liefern
                // mehrere Treffer, für die Anzeige eines Bildes ist jeder davon gleich gut.
                for rowID in rowsByScope[scope]?[channel.streamID] ?? [] where resolved[rowID] == nil {
                    resolved[rowID] = CachedChannelSnapshot(copying: channel)
                }
            }
        }
        channelsByRowID = resolved
        // **Die Reihenfolge ist die Aussage**: Zuerst zeigen, was schon auf dem Gerät
        // liegt — das ist reines Dateisystem und dauert nichts. Erst danach das Netz. Andersherum
        // hingen die vorhandenen Bilder hinter jeder einzelnen Anreicherungs-Anfrage, und
        // ausgerechnet ohne Netz — dem Fall, für den dieser ganze Teil gebaut ist — bliebe die
        // Liste bis zum letzten Zeitablauf auf Platzhaltern stehen.
        await loadStoredArtwork(for: shown)
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
        // B-972: Erst der lokale TMDB-Bestand, dann festhalten. Was danach aus dem Netz kommt, füllt nur leere Stellen.
        await artworkStore?.hydrateFromCache(visibleSnapshots.compactMap { artworkIdentity(of: $0, in: resolved) })
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
        holdPosters()
        await loadEnrichment(for: resolved)
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
        holdPosters()
        await healMissingArtwork()
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
        holdPosters()
    }

    private func artworkIdentity(
        of snapshot: DownloadSnapshot, in channels: [UUID: CachedChannelSnapshot]
    ) -> EnrichmentIdentity? {
        if let title = snapshot.episodeSeriesTitle { return EnrichmentIdentity(title: title, mediaType: .tv) }
        return channels[snapshot.id].flatMap { EnrichmentIdentity(channel: $0) }
    }

    /// Füllt die leeren Bildstellen der sichtbaren Zeilen mit dem jetzigen Stand; Gezeigtes bleibt (B-972).
    /// Die lokale Datei gewinnt (B-677 Teil B).
    func holdPosters() {
        for snapshot in visibleSnapshots where heldPosters[snapshot.id] == nil {
            heldPosters[snapshot.id] = currentPoster(for: snapshot)
        }
    }

    private func currentPoster(for snapshot: DownloadSnapshot) -> String? {
        DownloadArtworkPlan.firstUsable(
            local: localArtworkByRowID[snapshot.id]?.absoluteString, remote: posterURL(for: snapshot),
            isUnavailable: { artworkStore?.isPosterUnavailable($0) ?? false }
        )
    }

    /// Das gezeigte Bild liefert nichts (B-753): melden und einmal auf den jetzigen Stand umstellen.
    func posterFailed(_ url: String, kind: PosterFailureKind, for snapshot: DownloadSnapshot) {
        artworkStore?.markPosterUnavailable(url, kind: kind)
        guard heldPosters[snapshot.id] == url else { return }
        heldPosters[snapshot.id] = currentPoster(for: snapshot)
    }

    /// Zeigt für die aktuell sichtbaren Zeilen, was schon lokal auf dem Gerät liegt. **Ohne Netz.**
    func loadStoredArtwork(for shownIDs: Set<UUID>) async {
        var vorhanden: [UUID: URL] = [:]
        for row in rows where shownIDs.contains(row.id) {
            guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
            guard DownloadLockVisibility.permitsArtworkHealing(
                downloadID: row.id, epoch: parentalControl.lockEpoch, verdicts: lockVerdicts
            ) else { continue }
            if let url = await controller.artworkURL(row.id) { vorhanden[row.id] = url }
        }
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
        localArtworkByRowID = vorhanden
    }

    /// **Die Offline-Heilung** (B-677 Teil B): Was fehlt und eine Adresse hat, wird nachgeholt.
    ///
    /// **Seit B-695 ist das der Wiederholungsweg, nicht der Hauptweg:** Das Einreihen sichert das
    /// Bild bereits selbst, mit derselben Regel. Hier landet noch, was dort nicht ging — eine
    /// Bestandszeile ohne festgehaltene Adresse, ein Titel, dessen Anreicherung beim Einreihen
    /// noch nicht geladen war, oder ein Ladefehler.
    ///
    /// **Jugendschutz (B-954):** Nur Zeilen, die unter dem Urteil der aktuellen Lese-Epoche sichtbar
    /// sind, laden fehlende Plakate nach. Die Freigabe (`makeArtworkAllowance()`) wird bis an den
    /// Transport- und Schreibpunkt in `DownloadArtworkStore.storeIfMissing` durchgereicht und
    /// zusätzlich vor jeder Übernahme in `localArtworkByRowID` geprüft.
    ///
    /// **Die Semantik der Ablage ist dabei „erste Entscheidung friert ein":** Was einmal
    /// geschrieben ist, wird nie ersetzt. Schlägt die Anreicherung hier vorübergehend fehl, brennt
    /// sich das Anbieterbild ein — bewusst hingenommen, weil die Alternative eine Rangordnung über
    /// Bildherkünfte wäre, also Maschinerie für einen seltenen Fall.
    func healMissingArtwork() async {
        let candidates = DownloadLockVisibility.artworkHealingCandidates(
            DownloadSnapshot.liveSnapshots(from: rows),
            epoch: parentalControl.lockEpoch,
            verdicts: lockVerdicts
        )
        for snapshot in candidates where localArtworkByRowID[snapshot.id] == nil {
            guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
            guard DownloadLockVisibility.permitsArtworkHealing(
                downloadID: snapshot.id, epoch: parentalControl.lockEpoch, verdicts: lockVerdicts
            ) else { continue }
            guard let adresse = posterURL(for: snapshot),
                  let remote = URL(string: adresse) else { continue }
            let isStillAllowed = makeArtworkAllowance()
            await controller.storeArtwork(snapshot.id, remote, isStillAllowed: isStillAllowed)
            guard !Task.isCancelled, RestartingTaskRun.isCurrentRun,
                  DownloadLockVisibility.permitsArtworkHealing(
                      downloadID: snapshot.id, epoch: parentalControl.lockEpoch, verdicts: lockVerdicts
                  ) else { return }
            // Jede geheilte Zeile wird sofort sichtbar, statt am Ende gesammelt: Bei zehn Titeln
            // ohne Bild sähe der Nutzer sonst minutenlang gar nichts, obwohl das erste längst da ist.
            if let url = await controller.artworkURL(snapshot.id) {
                guard !Task.isCancelled, RestartingTaskRun.isCurrentRun,
                      DownloadLockVisibility.permitsArtworkHealing(
                          downloadID: snapshot.id, epoch: parentalControl.lockEpoch, verdicts: lockVerdicts
                      ) else { return }
                localArtworkByRowID[snapshot.id] = url
            }
        }
    }

    /// Fordert die TMDB-Treffer an, die die Zeilen gleich lesen. Für eine Folge zählt der
    /// Serientitel, für einen Film der Katalog-Eintrag — dieselbe Weiche wie in
    /// `DownloadArtworkPlan`. Ist die Anreicherung abgeschaltet, verweigert der Store beides von
    /// selbst; hier steht dafür keine eigene Abfrage.
    func loadEnrichment(for channels: [UUID: CachedChannelSnapshot]) async {
        guard let artworkStore else { return }
        let candidates = DownloadLockVisibility.artworkHealingCandidates(
            DownloadSnapshot.liveSnapshots(from: rows),
            epoch: parentalControl.lockEpoch,
            verdicts: lockVerdicts
        )
        for snapshot in candidates {
            guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
            guard DownloadLockVisibility.permitsArtworkHealing(
                downloadID: snapshot.id, epoch: parentalControl.lockEpoch, verdicts: lockVerdicts
            ) else { continue }
            let isStillAllowed = makeArtworkAllowance()
            if let seriesTitle = snapshot.episodeSeriesTitle {
                await artworkStore.loadIfNeeded(seriesTitle: seriesTitle, isStillAllowed: isStillAllowed)
            } else if let channel = channels[snapshot.id] {
                await artworkStore.loadIfNeeded(for: channel, isStillAllowed: isStillAllowed)
            }
        }
    }
}

// MARK: - Gesperrte Inhalte anzeigen (B-919)

extension DownloadsScreen {
    fileprivate var effectiveWindowWidth: CGFloat {
        GridMetrics.resolvedWindowWidth(measured: windowWidth, isRegularSizeClass: horizontalSizeClass == .regular)
    }

    /// Titel als erste Zeile der Liste (Bauart B): fester Text, nie ein Name aus der Quelle.
    fileprivate var titleRow: some View {
        LeinwandPageTitle(
            Text("Downloads"), metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth, kind: .pushed),
            appliesHorizontalMargin: false
        )
        .leinwandTitleRow()
    }

    /// B-919: In offener Sitzung die Zeilen mit Schloss — dasselbe Muster wie bei den Kategorien. Einmal je
    /// Aufbau berechnet (nicht je Zeile), aus dem lebenden Zeilensatz des Aufbaus.
    fileprivate func markedLockedIDs(liveIDs: Set<UUID>) -> Set<UUID> {
        DownloadLockVisibility.markedLockedIDs(
            currentIDs: liveIDs, epoch: parentalControl.lockEpoch, verdicts: lockVerdicts
        )
    }

    /// B-919: „Gesperrte Inhalte anzeigen" / „Wieder sperren" am Listenende — wie in den Kategorielisten.
    /// Die Zeile nennt weder Namen noch Zahlen und erscheint nur, wenn hier wirklich etwas gesperrt ist.
    fileprivate func listFooter(liveIDs: Set<UUID>) -> ParentalListFooter? {
        ParentalListFooter.resolve(
            hasLockedContent: DownloadLockVisibility.hasHiddenLocked(
                currentIDs: liveIDs, epoch: parentalControl.lockEpoch, verdicts: lockVerdicts
            ),
            hasMarkedLocked: unlockedHere.offersRelock || !markedLockedIDs(liveIDs: liveIDs).isEmpty,
            model: parentalControl
        )
    }

    /// Dieselbe Aktion wie `ParentalListFooterRow`, aber mit der Zeilenfläche dieser Liste. Die PIN-Ebene
    /// hängt am Bildschirm, nicht an der Zeile: Die Zeile verschwindet nach der PIN (sie wird zu
    /// „Wieder sperren"), und eine Ebene an ihr ginge mit.
    fileprivate func downloadsFooterRow(_ footer: ParentalListFooter) -> some View {
        Button {
            if footer == .showLocked { unlockedHere.unlockRequested() }
            footer.perform(model: parentalControl) { pinSheetMode = $0 }
        } label: {
            Label(footer.title, systemImage: footer.systemImage)
                .font(.headline)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .frame(maxWidth: .infinity, minHeight: SettingsRowMetrics.minimumHeight, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(footer.accessibilityHint)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        // B-898 R10a-5: ohne zweiten Einzug auf der Randlinie, wie der Titel (den Rand trägt `contentMargins`).
        .listRowInsets(EdgeInsets())
        .id(ParentalListFooter.stableID)
    }
}
