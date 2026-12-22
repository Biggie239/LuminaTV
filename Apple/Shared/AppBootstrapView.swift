import SwiftUI
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVSync
import IPTVDownloads
import IPTVDesignSystem

/// Download-Port des Neuaufbaus (B-871): nur iOS hat Dateien (Staging, Files, Artwork); auf tvOS gibt
/// es keine Downloads. Außerhalb des generischen Views, weil dort keine statischen Properties gehen.
private let removeDownloadFilesForRebuild: @Sendable () throws -> Void = {
    #if os(iOS)
    try DownloadArtifactReset(root: DownloadService.downloadsRoot).removeAll()
    #endif
}

/// Lädt ModelContainer asynchron und zeigt Signing-/CloudKit-Fehler lesbar an.
struct AppBootstrapView<Content: View>: View {
    @ViewBuilder var content: () -> Content

    @State private var container: ModelContainer?
    @State private var artworkLoaderProvider: ArtworkLoaderProvider?
    /// B-709: Sitzungsspeicher der Detailseiten — ein Besitzer, wie beim Artwork-Speicher.
    @State private var detailMetadataStore: DetailMetadataStore?
    /// B-780 PR 3: app-weiter Trend-Reihen-Speicher (Loader, Resolver, `revision`) — derselbe
    /// Besitzer-Zuschnitt wie `detailMetadataStore`.
    @State private var trendingRailStore: TrendingRailStore?
    /// Besitzer-Zuschnitt wie `trendingRailStore` (B-782): Das Memo des Katalog-Kopfes muss den
    /// Quellenwechsel überleben — `CatalogGroupContent` wird dabei über `.id(…)` neu erzeugt.
    @State private var catalogHeroStore: CatalogHeroStore?
    /// B-909: Die **eine** MDBList-Anbindung der App (Plan 4) — über dem lokalen Container, an Einstellungen
    /// und (ab PR 3) Detailseiten gereicht. Kein Netzkontakt beim Start: Erst das Verbinden und das Öffnen
    /// einer Seite rufen MDBList.
    @State private var mdblistService: MDBListService?
    /// `true`, sobald `install` die Anbindung entschieden hat — auch wenn der Testmodus keinen Dienst liefern konnte
    /// (`mdblistService == nil`, „nicht verfügbar“). Ohne diese Marke bliebe der Baum dann beim Laden stehen.
    @State private var mdblistServiceIsInstalled = false
    /// B-907 PR 5b: Die **eine** Abschnitts-Anbindung (IntroDB) der App — neben `mdblistService`, aus demselben
    /// Grund. `nil` im Testmodus. Kein Netzkontakt beim Start: Erst der Start einer Serienfolge ruft IntroDB.
    @State private var episodeSegmentService: EpisodeSegmentService?
    /// B-907 PR 6 (E1): Der eine Koordinator für den Vorab-Abruf beim Anlegen eines Serien-Downloads (`nil` ohne
    /// Dienst). Widerrufen bei Hintergrund, Jugendschutz-Wechsel, Quellen-Löschung, Download-Abbruch und Reset.
    @State private var episodeSegmentDownloadPrefetch: EpisodeSegmentDownloadPrefetch?
    /// B-907 PR 6: Der Download-Controller für den Baum — trägt den gebundenen Vorab-Abruf, damit Abbrechen und
    /// Entfernen auf jeder Oberfläche laufende Vorab-Abrufe synchron widerrufen.
    @State private var downloadUIController = DownloadUIController.live(
        lockBox: ContentLockSnapshotBox(.lockEverything)
    )
    /// Das **eine Freigabefenster** des Dienstes (Netz, Phase, bestätigte Quellen unter einer Sperre). Je Bootstrap
    /// eine Instanz; `scenePhase` öffnet und schließt es, der Pfad-Monitor meldet das Netz, `AppRootView` bestätigt
    /// die Quellenliste, die Einstellungen schreiben den Schalter über dieselbe Sperre.
    @State private var episodeSegmentClearance = EpisodeSegmentClearance()
    /// Zähler für einen Wiederanlauf der Quellen-Naht, wenn das Lesen der Quellen beim Verlassen des Hintergrunds
    /// oder nach einer gescheiterten Löschung scheiterte bzw. überholt wurde —
    /// unveränderte Phase und Quellenliste starten die Naht sonst nicht neu.
    @State private var episodeSegmentSyncRetry = EpisodeSegmentSyncRetry()
    /// B-729: Kontostatus und beobachteter Abgleich — startet vor dem Container, damit
    /// die erste CloudKit-Meldung nicht verloren geht.
    @State private var cloudKitSyncStatus = CloudKitSyncStatusStore()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ParentalControlModel.self) private var parentalControl
    @AppStorage(SkipOfferSetting.key) private var showsSkipOffer = SkipOfferSetting.defaultValue
    #if os(iOS)
    @State private var downloadMigration = DownloadService.migrationPresentation
    #endif

    /// B-678: Auf iOS der prozessweite Fortschrittsspeicher des Download-Dienstes, auf tvOS `nil` —
    /// dort gibt es keine Downloads.
    private var liveProgress: DownloadLiveProgress? {
        #if os(iOS)
        return DownloadService.liveProgress
        #else
        return nil
        #endif
    }
    /// B-871: Gesetzt, solange der Containerstart gescheitert ist — trägt Fehlschlagzähler und Schuld.
    @State private var recovery: StoreLoadRecoveryState?
    /// Ein Lade- oder Neuaufbau-Lauf ist aktiv (sperrt Knöpfe und verhindert Doppelstarts).
    @State private var isLoading = false

    /// Die drei Wege, auf denen ein Container entsteht — sie teilen sich `perform(_:)`.
    private enum LoadAction { case initial, retry, rebuild }

    var body: some View {
        Group {
            if let container, let artworkLoaderProvider, let detailMetadataStore, let trendingRailStore,
               let catalogHeroStore, mdblistServiceIsInstalled {
                content()
                    .modelContainer(container)
                    .environment(artworkLoaderProvider)
                    .environment(detailMetadataStore)
                    .environment(trendingRailStore)
                    .environment(catalogHeroStore)
                    .environment(cloudKitSyncStatus)
                    .environment(SourceSwitchCoordinator.shared)
                    .environment(\.downloadUIController, downloadUIController)
                    .environment(\.downloadLiveProgress, liveProgress)
                    .environment(\.mdblistService, mdblistService)
                    .environment(\.episodeSegmentService, episodeSegmentService)
                    .environment(\.episodeSegmentClearance, episodeSegmentClearance)
                    .environment(\.episodeSegmentReopenRetry, episodeSegmentSyncRetry.count)
                    // B-860 PR 2b: Geräteabgleich über iCloud — Start nur im freigegebenen Baum.
                    .presenceBootstrap(container: container, status: cloudKitSyncStatus)
            } else if let recovery {
                StoreLoadFailureView(
                    state: recovery,
                    isBusy: isLoading,
                    onRetry: { Task { await perform(.retry) } },
                    onRebuild: { Task { await perform(.rebuild) } }
                )
            } else {
                ProgressView("Lade Datencontainer…")
            }
        }
        // B-729: Das Konto kann sich geändert haben, WÄHREND die App im Hintergrund lag —
        // auf der Apple TV ist der Ausflug in die System-Einstellungen der Normalweg. Ein
        // `.task` an einem Bildschirm fängt das nicht: Die View bleibt dabei am Leben und
        // erscheint beim Zurückkommen nicht neu. Der Store gehört dieser Ebene, also fragt
        // sie. Ob `CKAccountChanged` einen suspendierten Prozess erreicht, ist ungeprüft —
        // dieser Weg braucht die Meldung nicht.
        // B-907 PR 5b: Die Phase für IntroDB — `.background` schließt das Freigabefenster, `.inactive` nicht. Beim
        // Verlassen des Hintergrunds liest der Handler die Quellen **synchron** und öffnet im selben Schritt mit der
        // frischen Liste. `initial: true`, damit das Fenster auch beim ersten Aufbau stimmt. Scheitert das Lesen
        // (auch ohne geladenen Container), startet der Zähler die Quellen-Naht neu, selbst bei unveränderter Liste.
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .background { episodeSegmentDownloadPrefetch?.revokeAll() }
            let outcome = EpisodeSegmentSourceSync.phaseChanged(
                to: phase, clearance: episodeSegmentClearance,
                readLiveSourceIDs: {
                    guard let container else { throw CocoaError(.fileReadUnknown) }
                    return try EpisodeSegmentSourceSync.liveSourceIDs(in: container)
                }
            )
            if outcome == .readFailed { episodeSegmentSyncRetry.trigger() }
        }
        // B-907 PR 6: Sperrt der Nutzer den Jugendschutz erneut oder schaltet den Knopf aus, enden laufende und
        // wartende Download-Vorab-Abrufe sofort.
        .onChange(of: parentalControl.lockEpoch) { _, _ in
            episodeSegmentDownloadPrefetch?.revokeAll()
        }
        .onChange(of: showsSkipOffer) { _, isOn in
            if !isOn { episodeSegmentDownloadPrefetch?.revokeAll() }
        }
        .onDisappear {
            episodeSegmentDownloadPrefetch?.revokeAll()
            if SegmentDownloadPrefetchResetBridge.registered === episodeSegmentDownloadPrefetch {
                SegmentDownloadPrefetchResetBridge.registered = nil
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await cloudKitSyncStatus.refreshAccountStatus() }
            // B-909: Ein über iCloud eingetroffener oder verschwundener Schlüssel löst keine Meldung aus —
            // der Abgleich beim Wechsel in den Vordergrund holt ihn nach (Schlüsselbund lesen, kein Netz).
            // Auch auf dem Apple TV (ab B-909 PR 4): Dort liegt der Schlüssel gerätelokal und ändert sich nur durch
            // diese App selbst, ein iCloud-Zugang kommt nicht vor. Der Abgleich bleibt trotzdem sinnvoll und
            // billig (Schlüsselbund lesen, kein Netz): Er holt ein unterbrochenes Aufräumen der Wertungen nach
            // (Merker `mdblistPendingCleanup`).
            if let mdblistService { Task { await mdblistService.reconcile() } }
        }
        .task {
            // Beobachter zuerst, damit Setup und der erste Import nicht vor der Anmeldung
            // an der Meldung eintreffen. Ein späterer Erfolg trägt sich genauso ein.
            cloudKitSyncStatus.start()
            // B-728: Dieser Baum existiert erst nach der Reset-Freigabe (`AppEntryView`) — der
            // Downloads-Start liegt damit automatisch HINTER derselben Freigabe, ohne eigene
            // Verdrahtung. Vorher stand dieser Aufruf am App-Struct (`IPTVPlayeriOSApp`) und
            // feuerte unabhängig vom Reset-Zustand.
            #if os(iOS)
            DownloadService.shared.ensureStarted()
            #endif
            guard container == nil, recovery == nil, !isLoading else { return }
            await perform(.initial)
        }
        #if os(iOS)
        .alert(
            "Downloads wurden zurückgesetzt",
            isPresented: Binding(
                get: { downloadMigration.phase == .notice },
                set: { _ in }
            )
        ) {
            Button("OK") { DownloadService.shared.acknowledgeMigrationNotice() }
        } message: {
            Text(
                "Das Download-System wurde aktualisiert. Deine bisherigen Offline-Downloads wurden entfernt. Du kannst sie jederzeit erneut herunterladen."
            )
        }
        .alert(
            "Downloads konnten nicht aktualisiert werden",
            isPresented: Binding(
                get: { downloadMigration.phase.retryOperation != nil },
                set: { _ in }
            )
        ) {
            Button("Erneut versuchen") { DownloadService.shared.retryMigration() }
        } message: {
            Text(
                "Der Download-Bereich ist vorübergehend nicht verfügbar. Deine übrigen Daten sind nicht betroffen."
            )
        }
        #endif
    }

    /// Lädt den Container (erstmals, wiederholt oder nach dem Neuaufbau des lokalen Stores) und
    /// verdrahtet bei Erfolg die App — ein Weg für alle drei Fälle (B-871).
    private func perform(_ action: LoadAction) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            // B-471: Der Container-Aufbau (Store-Öffnung, CloudKit-Mirroring-Setup und — nach
            // einer Schema-Änderung — die Lightweight-Migration über u.U. 138k+ Zeilen inkl.
            // Index-Neubau) ist synchron und kann Sekunden dauern. Auf dem MainActor blockiert
            // er den Animations-Thread, hinter dem der Marken-Splash läuft (`AppEntryView`
            // legt ihn als Overlay über diesen Bootstrap), und lässt dessen Choreografie
            // stottern. `ModelContainerBootstrap` koalesziert den einmaligen Aufbau off-MainActor
            // und hält ihn am Leben, auch wenn dieses `.task` abbricht — nur das fertige
            // `Sendable`-`ModelContainer` kommt zurück auf den MainActor.
            // (B-471/B-472)
            let loadedContainer: ModelContainer
            switch action {
            case .initial, .retry:
                loadedContainer = try await ModelContainerBootstrap.shared.load()
            case .rebuild:
                loadedContainer = try await ModelContainerBootstrap.shared.rebuildLocalStoreAndLoad(
                    eraser: try LocalStoreEraser.forProductionStore(),
                    removeDownloadFiles: removeDownloadFilesForRebuild
                )
            }
            try Task.checkCancellation()
            install(loadedContainer)
            recovery = nil
            // B-871: Scheiterte der Container beim ersten Anlauf, endete die Download-Pipeline
            // ohne Transport (`startInitialPipeline` räumt sich dann ab). Nach jedem Erfolg
            // erneut sicherstellen — `ensureStarted` ist idempotent.
            #if os(iOS)
            DownloadService.shared.ensureStarted()
            #endif
        } catch is CancellationError {
            // `.task` abgebrochen (View weg) — keine Fehleranzeige; In-Flight läuft weiter.
        } catch {
            await recordFailure(error, after: action)
        }
    }

    /// B-667/B-871: Der Fehler selbst erreicht den Bildschirm nie (fremder Text aus
    /// SwiftData/CloudKit, ADR 0002). Die Probe ist blockierend und läuft deshalb off-MainActor;
    /// ins Protokoll gehen nur Codes und Enums.
    private func recordFailure(_ error: any Error, after action: LoadAction) async {
        let failure = await Task.detached(priority: .userInitiated) {
            StoreLoadFailure.diagnose(error: error)
        }.value
        var state = recovery ?? StoreLoadRecoveryState(initialFailure: failure)
        switch action {
        case .initial:
            break
        case .retry:
            state.recordFailedRetry(failure)
        case .rebuild:
            state.recordFailedRebuild(failure)
        }
        failure.log(
            attempt: state.attempts, syncEnabled: CloudKitSyncPreference.shared.activeSyncEnabled()
        )
        recovery = state
    }

    /// Verdrahtet einen geladenen Container mit allen app-weiten Speichern.
    private func install(_ loadedContainer: ModelContainer) {
        let artwork = ArtworkLoaderProvider(container: loadedContainer)
        artworkLoaderProvider = artwork
        detailMetadataStore = DetailMetadataStore()
        let trending = TrendingRailStore(container: loadedContainer)
        trendingRailStore = trending
        // Der App-Reset stellt auch den Beliebt-Abgleich ruhig (B-826).
        TrendingRailStore.registered = trending
        // **Derselbe Artwork-Speicher wie alle anderen Bildschirme** (B-660): Drossel,
        // Fehltreffer-Memo und bereits aufgelöste Bildadressen sind app-weit geteilt. Ein
        // zweiter Speicher nur für den Kopf würde denselben Titel ein zweites Mal suchen.
        catalogHeroStore = CatalogHeroStore(
            container: loadedContainer,
            artwork: artwork.sharedArtworkStore,
            trending: trending,
            // Der fertige Kopf liegt als Datei auf dem Gerät. Ist der Ordner nicht
            // auflösbar, gibt es nur keinen dauerhaften Kopf — der Speicher unter
            // einem unbeschreibbaren Pfad scheitert beim Schreiben folgenlos.
            fileStore: CatalogHeroFileStore(
                directoryURL: (try? CatalogHeroFileStore.productionDirectoryURL())
                    ?? FileManager.default.temporaryDirectory
                    .appending(path: CatalogHeroFileStore.directoryName, directoryHint: .isDirectory)
            )
        )
        // Der App-Reset stellt den Kopf ruhig (`AppResetController.makeParticipants`).
        CatalogHeroStore.registered = catalogHeroStore
        // Genau eine Instanz je geladenem Container (nach „Neu aufbauen“ ein neuer Container, ein neuer Dienst).
        // Im Testmodus (nur DEBUG) nie der echte Dienst, auch nicht bei einem Fehler: dann `nil`, und die Oberfläche
        // zeigt MDBList als nicht verfügbar.
        mdblistService = MDBListServiceFactory.make(modelContainer: loadedContainer)
        mdblistServiceIsInstalled = true
        // B-907 PR 5b: Der Abschnitts-Dienst (IntroDB). Im Testmodus `nil`. Mit dem Dienst wird der Pfad-Monitor
        // **ausdrücklich** gestartet und an den Netz-Pegel gebunden (G2): Er ist ein träge erzeugter Singleton und
        // liefe sonst erst mit einem fälligen Refresh — bis dahin gälte „offline“ und kein Knopf käme je.
        episodeSegmentDownloadPrefetch?.revokeAll()
        episodeSegmentService = EpisodeSegmentServiceFactory.make(
            modelContainer: loadedContainer, clearance: episodeSegmentClearance
        )
        let prefetch = episodeSegmentService.map {
            EpisodeSegmentDownloadPrefetch(provider: $0, isEnabled: { SkipOfferSetting.isEnabled() })
        }
        episodeSegmentDownloadPrefetch = prefetch
        // Der App-Reset stellt den Vorab-Abruf sofort bei Reset-Eintritt ruhig.
        SegmentDownloadPrefetchResetBridge.registered = prefetch
        downloadUIController = DownloadUIController.live(lockBox: parentalControl.snapshotBox).attaching(prefetch)
        if episodeSegmentService != nil {
            NetworkClassMonitor.shared.mirrorOnlineState(into: episodeSegmentClearance)
        }
        // K1: Der lokale Löschweg einer Quelle schließt sie vor dem Löschen; scheitert das
        // anschließende Bestätigen nach einer fehlgeschlagenen Löschung, stößt er denselben Wiederanlauf an.
        let syncRetry = episodeSegmentSyncRetry
        SourceWriteJobs.deletionObserver = EpisodeSegmentSourceSync.deletionObserver(
            clearance: episodeSegmentService == nil ? nil : episodeSegmentClearance,
            container: loadedContainer,
            prefetch: prefetch,
            onNeedsRetry: { syncRetry.trigger() }
        )
        // B-904: Senderlogos aus der Programmdatei — vor `container`, damit die erste Zeile den Leser
        // schon vorfindet.
        ChannelLogoIconWiring.shared.install(container: loadedContainer)
        container = loadedContainer
        purgeLegacyEnrichmentInBackground(container: loadedContainer)
    }

    /// Räumt die TMDB-Alt-Caches von Version 1.1 weg (B-822, PR 6) — einmalig, idempotent, in Seiten
    /// und nie auf dem Hauptthread (`LegacyEnrichmentPurge` ist ein `@ModelActor`).
    ///
    /// **Feuer und vergessen, mit Absicht:** Der Lauf blockiert weder Start noch Oberfläche. Scheitert er
    /// (ein App-Reset läuft gerade) oder greift sein Seitendeckel, räumt der nächste Start weiter.
    private func purgeLegacyEnrichmentInBackground(container: ModelContainer) {
        Task.detached(priority: .background) {
            do {
                let outcome = try await LegacyEnrichmentPurge(modelContainer: container).run()
                if outcome.deletedRows > 0 {
                    Log.legacyPurge.info(
                        "Alt-Cache geräumt: \(outcome.deletedRows, privacy: .public) Zeilen, Deckel erreicht: \(outcome.reachedPageLimit, privacy: .public)"
                    )
                }
            } catch {
                Log.legacyPurge.notice("Alt-Cache-Räumung abgebrochen, nächster Start macht weiter")
            }
        }
    }
}

/// **Verdrahtung der Senderlogos aus der Programmdatei** (B-904 PR 3).
///
/// Ein eigener, nicht generischer Halter, weil `AppBootstrapView` mehrfach entsteht (Retry,
/// Neuaufbau, nach dem App-Reset) und `install(_:)` deshalb mehrfach läuft:
/// - **Genau ein Abo** auf `ProgrammeGenerationEvents`: Jede Änderung am Programmführer einer
///   Quelle leert die Logo-Merker dieser Quelle (`nil` = alle). Die Anmeldung geschieht synchron im
///   Aufruf, kein Ereignis geht verloren. Die Schleife hält nur den Logo-Speicher, nie den Halter.
/// - **Ein Leser je Container:** Bei gleichem Container passiert nichts; ein neuer Container
///   (Neuaufbau, Reset) bekommt einen neuen Leser, und `setIconReader` leert alle Merker.
/// - Ein Quellenwechsel braucht nichts zusätzlich: Der Schlüssel trägt die Quelle, Datenänderungen
///   meldet das Ereignis, und `clearRememberedFailures` (Quellenwechsel) leert beide Fehlermerker.
@MainActor
final class ChannelLogoIconWiring {
    static let shared = ChannelLogoIconWiring(store: .shared)

    private let store: ChannelLogoStore
    private let consumerGuard: EPGConsumerGuard
    private(set) var reader: EPGIconBatchReader?
    private var containerID: ObjectIdentifier?
    private var events: Task<Void, Never>?

    init(store: ChannelLogoStore, consumerGuard: EPGConsumerGuard = .current) {
        self.store = store
        self.consumerGuard = consumerGuard
    }

    /// Welche Merker ein Ereignis räumt (V4): Bei offenem Schalter immer alle Quellen (`nil`) — ein externer
    /// Bestand ändert die Lesereihenfolge jeder Playlist, und ein Ereignis nennt nur seinen eigenen Bestand.
    /// Geschlossen räumt es nur die genannte Quelle wie auf `release/2.0`.
    static func invalidationTarget(forEventSource sourceID: UUID?, consumerGuard: EPGConsumerGuard) -> UUID? {
        consumerGuard.isEnforced ? nil : sourceID
    }

    func install(container: ModelContainer) {
        if events == nil {
            let stream = ProgrammeGenerationEvents.events()
            let store = store
            let consumerGuard = consumerGuard
            events = Task { @MainActor in
                for await event in stream {
                    store.invalidate(sourceID: Self.invalidationTarget(forEventSource: event.sourceID, consumerGuard: consumerGuard))
                }
            }
        }
        let id = ObjectIdentifier(container)
        guard id != containerID else { return }
        containerID = id
        let reader = EPGIconBatchReader.reading(from: container)
        self.reader = reader
        // Die Veröffentlichungsepoche steigt schon beim Senden des Ereignisses, nicht erst bei dessen Zustellung
        // (B-905 PR 5d); geschlossen liefert sie immer 0.
        let consumerGuard = consumerGuard
        store.setPublicationEpoch({ consumerGuard.epoch }, enforced: consumerGuard.isEnforced)
        store.setIconReader { key in await reader.answer(for: key) }
    }

    /// Nur für Tests: beendet das Abo (der Strom meldet sich dabei ab) und löst den Leser.
    func stop() {
        events?.cancel()
        events = nil
        containerID = nil
        reader = nil
        store.setIconReader(nil)
    }
}
