import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
#if os(tvOS)
import IPTVTopShelf
#endif

/// Die Tab-Stacks stehen in `AppRootView+Stacks.swift`, damit diese Datei unter der
/// SwiftLint-Zeilengrenze bleibt. Die dort gelesenen Member sind deshalb intern (SE-0169).
struct AppRootView: View {
    @Environment(\.modelContext) var modelContext
    /// B-709: Der Sitzungsspeicher der Detailseiten wird beim Quellenwechsel geleert.
    @Environment(DetailMetadataStore.self) private var detailMetadataStore
    @Environment(CatalogHeroStore.self) private var catalogHeroStore
    @Environment(TrendingRailStore.self) private var trendingRailStore
    @Environment(SourceSwitchCoordinator.self) var sourceSwitchCoordinator
    @Environment(ParentalControlModel.self) private var parentalControl
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    /// `false`, solange `AppEntryView` diesen Baum unter Startbild, Onboarding oder Reset-Vollbild
    /// sperrt. Nicht `private` — `AppRootView+AutoRefresh.swift` liest ihn.
    @Environment(\.isEnabled) var isTreeEnabled
    @AppStorage(ActiveSourceStore.defaultsKey) private var activeSourceIDRaw: String = ""
    /// Nicht `private`: Die Wiederaufnahme in `AppRootView+PlaylistResume` liest die Liste,
    /// und eine Erweiterung in einer anderen Datei erreicht `private` nicht.
    @Query(sort: [SortDescriptor(\Source.createdAt)]) var allSources: [Source]
    @State private var router = AppRouter()
    /// B-953: Identität des Mehr-Stapels (`moreStack`); steigt, wenn das Tor einer offenen Einstellungsseite sperrt.
    /// Nicht `private` — `AppRootView+Stacks.swift` liest ihn.
    @State var moreStackGeneration = 0
    /// B-877: Steigt bei jeder Änderung der Bereichs-Sichtbarkeit — die Tab-Leiste und die
    /// Auswahl ziehen daran nach. Gleiches Muster wie `homeSectionVisibilityRevision`.
    @AppStorage(ContentSectionVisibility.revisionKey) var contentSectionVisibilityRevision = 0
    /// Ein Controller pro `AppRootView`-Lebenszyklus (Hub-Umbau, B-403): geteilt über
    /// `.environment(...)` mit `SourceManagementSection`/`SourceEditView` (Settings-Hub, beide
    /// Plattformen) UND dem Overlay unten. Der Controller überlebt auch iOS-Push-Navigation und
    /// hält den Import unabhängig vom sichtbaren Settings-Unterpfad stabil.
    /// Nicht `private` — siehe `allSources`.
    #if os(iOS)
    /// B-894: Auf iPhone und iPad trägt `ImportBackgroundRuntime` den Import in den Hintergrund.
    @State var importFlowController = ImportFlowController(runObserver: ImportBackgroundRuntime.shared)
    #else
    @State var importFlowController = ImportFlowController()
    #endif
    /// App-weiter Halter für PiP-Überleben (B-205, ADR 0003): AVKit-Sessions, deren
    /// `PlayerScreen` bei laufendem PiP geschlossen wurde, docken hier an, bis PiP real endet
    /// oder ein Restore reinkommt (siehe `PiPPlaybackHolder`-Doku).
    @State var pipHolder = PiPPlaybackHolder()
    /// Engine-Erzeugung (T-005, aus B-210 vertagt) — siehe `AppPlaybackEngineFactory`-Doku.
    @State private var engineFactory = AppPlaybackEngineFactory()
    @State private var heroSessionSeedStore = HeroSessionSeedStore()
    @State private var liveGroupPreheater = LiveGroupPreheater()
    /// **B-743:** Sieht nach, ob auf einem anderen Gerät zurückgesetzt wurde. Er lebt hier und
    /// nicht am App-Einstieg, weil er den geladenen Store braucht — Details in
    /// `AppRootView+ResetSignals.swift`.
    @State var resetSignalMonitor: ResetSignalMonitor?
    @Environment(AppResetController.self) var resetControllerFromEntry
    @Environment(CloudKitSyncStatusStore.self) var cloudKitSyncStatus
    @AppStorage(OnboardingGate.completedKey) var hasCompletedOnboardingForBaseline = false
    @State var sourceSwitchWindowID = UUID()
    @State private var sourceSwitchImportSceneID = UUID()

    var body: some View {
        @Bindable var pipHolder = pipHolder

        ZStack {
            #if os(tvOS)
            // B-527: Persistenter CINÉ-Hintergrund als UNTERSTE Ebene (unter TabView + Overlays).
            // B-515 deckt je Tab-Wurzel den STATISCHEN Fall ab; bei Screen-/Tab-Übergängen blitzt
            // aber kurz das Fenster-Backing (tvOS-26-System-Default rosa/blau) durch, BEVOR die neue
            // Screen-Wurzel ihren eigenen `leinwandScreenBackground` malt. Dieser Root-Hintergrund füllt
            // die Transition-Frames — statisch von den (gleichfarbigen) Tab-Hintergründen verdeckt,
            // keine Sichtänderung. Nur tvOS: iOS hat diesen System-Default nicht.
            DesignTokens.background(for: colorScheme)
                .ignoresSafeArea()
            #endif
            // Moderne `Tab`-Builder-API (iOS 18+) statt `.tabItem`/`.tag`. Titel + Systembild
            // sind gesetzt — Voraussetzung für vertikale Tab-Bars (iPhone Duo / regular).
            // iOS/iPadOS bleiben durch B-507 bewusst bei fünf Einträgen und erzeugen deshalb
            // keinen System-Overflow; tvOS behält Suche und Einstellungen als direkte Tabs.
            // Reihenfolge der vier Katalog-Einstiege bleibt auf allen Plattformen unverändert.
            TabView(selection: $router.selectedTab) {
                contentTabs

                #if os(tvOS)
                Tab(AppTab.search.title, systemImage: AppTab.search.systemImage, value: AppTab.search) {
                    searchStack
                }

                Tab(AppTab.settings.title, systemImage: AppTab.settings.systemImage, value: AppTab.settings) {
                    settingsStack
                }
                #else
                // B-507: Fünfter, eigener CINÉ-Hub statt System-Overflow „Mehr". Suche und
                // Einstellungen werden dort als normale Push-Ziele angeboten.
                Tab(AppTab.more.title, systemImage: AppTab.more.systemImage, value: AppTab.more) {
                    moreStack
                }
                #endif
            }
            // B-925: dynamische Tint-Farbe statt eines mit `colorScheme` festgeschriebenen Werts —
            // UIKit-gestützte Bedienelemente (Menü-Picker) lösen sie je Trait selbst auf.
            .tint(DesignTokens.adaptiveAccent)
            // B-916: Tab-Leiste klappt auf dem iPhone beim Scrollen ein (Systemverhalten).
            .tabBarMinimizesOnScroll()
            // Nutzerentscheid 2026-11-18: Apples automatischer „Scroll Edge Effect" (weicher
            // Schleier, wo Inhalt unter Tab- und Navigationsleiste läuft) ist appweit aus — oben
            // und unten, auf allen Plattformen. Der Modifier wirkt über die Umgebung auf jede
            // ScrollView/List darunter, Sheets eingeschlossen.
            .scrollEdgeEffectHidden(true, for: .all)
            // B-953: Diese Ebene ist immer sichtbar und wird deshalb beim Sperren aktualisiert, anders als die verdeckten Einstellungen.
            .onChange(of: Self.openSensitiveAreas(parentalControl)) { _, open in resetMoreStackIfLocked(open, router: router) }
            // Die Vollbilder machen den kompletten darunterliegenden Baum inert (B-431/B-710).
            .inert(under: isBlockingOverlayPresented)

            if importFlowController.isPresented {
                ImportProgressScreen(controller: importFlowController)
                    // B-970: Austritt nur Ausblenden (ohne Skalierung), Eintritt wie bisher; bei
                    // „Bewegung reduzieren“ beides als Überblendung statt hartem Schnitt.
                    #if os(iOS)
                    .transition(.asymmetric(
                        insertion: reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)),
                        removal: Self.overlayRemoval
                    ))
                    #else
                    .transition(.asymmetric(insertion: .opacity, removal: Self.overlayRemoval))
                    #endif
            } else if sourceSwitchCoordinator.isPresented {
                SourceSwitchProgressScreen(coordinator: sourceSwitchCoordinator)
                    // B-710: Eintritt ohne Einblendung — sonst scheint der Tabwechsel aus den
                    // Einstellungen durch. Austritt weich ausblenden (B-970, auch bei „Bewegung reduzieren“).
                    .transition(.asymmetric(insertion: .identity, removal: Self.overlayRemoval))
            }
        }
        #if os(iOS)
        .animation(reduceMotion ? Motion.fadeAnimation : .easeInOut(duration: 0.32), value: isBlockingOverlayPresented)
        #else
        .animation(reduceMotion ? Motion.fadeAnimation : .default, value: isBlockingOverlayPresented)
        #endif
        // Display-Sperre nur während echter Import- oder Quellenwechsel-Arbeit; alle Ausgänge
        // setzen sie zurück. Auf tvOS bleibt `IdleTimerGuard` wirkungslos (B-414/B-710).
        .onChange(of: isBlockingWorkActive, initial: true) { _, isActive in
            IdleTimerGuard.setDisabled(isActive)
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            sourceSwitchCoordinator.updateWindowProfile(
                id: sourceSwitchWindowID, width: size.width, height: size.height,
                displayScale: displayScale
            )
        }
        // B-898 R3b: Fensterform, Angebot und Vorgabe von „Automatisch“ — einmal je Fenster, hier oberhalb von
        // Navigation und Sheets, damit Startseite, Detailseiten und Einstellungen dieselbe Antwort lesen.
        .windowArtworkContext()
        .onDisappear {
            sourceSwitchCoordinator.removeWindowProfile(id: sourceSwitchWindowID)
            sourceSwitchCoordinator.setImportPresented(false, sceneID: sourceSwitchImportSceneID)
        }
        .onChange(of: importFlowController.isPresented, initial: true) { _, isPresented in
            sourceSwitchCoordinator.setImportPresented(
                isPresented, sceneID: sourceSwitchImportSceneID
            )
        }
        .remoteResetSignalWatch(on: self)
        #if os(tvOS)
        // B-747 PR 1: Deep Link von der Top-Shelf-Bühne. Parse und Grenzen erledigt
        // `TopShelfDeepLink` (verwirft still alles Nichtaufgezählte); der Router trägt den
        // gültigen Link zum Home-Stack, der ihn konsumiert und gegen den lokalen Katalog
        // auflöst. Während eines Import-/Wechsel-Vollbilds wird verworfen — derselbe Grund
        // wie beim Add-Source-Guard: nicht später in einen anderen Kontext hinein feuern.
        .onOpenURL { url in
            guard let link = TopShelfDeepLink(url: url), !isBlockingOverlayPresented else { return }
            router.openTopShelfLink(link)
        }
        #endif
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            switch newPhase {
            case .background:
                heroSessionSeedStore.markBackgrounded()
                sourceSwitchCoordinator.setWindowActive(id: sourceSwitchWindowID, isActive: false)
            case .active:
                heroSessionSeedStore.markActive()
                sourceSwitchCoordinator.setWindowActive(id: sourceSwitchWindowID, isActive: true)
            default:
                break
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .background else { return }
            await finishPosterLoadMeasurementPass()
        }
        // **B-746 PR 2: Bestandsdaten auf die neue Lesbarkeits-Stufe ziehen.**
        //
        // Hier und nicht am App-Einstieg — aus demselben Grund wie die Playlist-Wiederaufnahme
        // darunter: Dieser Baum existiert erst nach der Reset-Freigabe. Eine Wanderung, die
        // mitten in ein Zurücksetzen schreibt, wäre die falsche Reihenfolge.
        //
        // **Nicht im Hintergrund**, weil dort der Schlüsselbund zu sein kann und der Lauf dann
        // ohnehin nichts fände.
        .task(id: scenePhase) {
            guard scenePhase != .background else { return }
            await migrateCredentialAccessibilityIfNeeded()
        }
        #if DEBUG
        // B-874: Testdaten-Modus (nur Simulator) — Demo-Quelle anlegen, wenn noch keine da ist.
        .task {
            await TestDataMode.seedIfRequested(
                container: modelContext.container, importController: importFlowController
            )
        }
        #endif
        // B-908: Der Abschluss der Titelkennungs-Reparatur erreicht die Favoriten-Flächen über den Reparaturstand
        // (`TitleKeyRehealAnnouncement`): einmal, zentral, über ihre bestehenden Auslöser. Ein vor der Anmeldung gespeicherter Abschluss wird nachgeliefert.
        .task { await TitleKeyRehealAnnouncement.install() }
        // B-744 PR 3: Eine im Hintergrund fertig geladene Playlist wieder aufnehmen. Bewusst hier
        // und nicht am App-Einstieg: Erst dieser Baum hat die Quellen-Abfrage, den Container und
        // den Import-Controller beisammen — und er existiert erst nach der Reset-Freigabe.
        //
        // **An die Quellen gebunden, nicht ans Erscheinen**: `@Query`
        // kann beim ersten Rendern noch leer sein. Ein einmaliger Aufruf verlöre das Ereignis
        // dann für den ganzen Prozess — die fertige Playlist bliebe bis zum Verfall liegen. So
        // zieht ein späteres Laden von selbst nach; folgenlose Aufrufe kosten nichts, und die
        // Einmal-Klinke im Entscheider verhindert den doppelten Start aus zwei Fenstern.
        .task(id: allSources.map(\.id)) {
            resumeStagedPlaylistImportIfNeeded()
        }
        // **Der zweite Auslöser, und der wahrscheinlichere**: Nach einem
        // Prozess-Tod sind die Quellen meist schon geladen, wenn die Hintergrund-Sitzung die Datei
        // ablegt. Die Quellen-IDs ändern sich dabei nicht — ohne dieses Signal sähe niemand mehr
        // nach, und die fertige Playlist bliebe bis zum Verfall liegen.
        .task(id: PlaylistStagingSignal.shared.generation) {
            resumeStagedPlaylistImportIfNeeded()
        }
        // B-709: Der Wechsel der aktiven Quelle verwirft die gehaltenen Detail-Stände
        // — ALLE, nicht nur die der neuen Quelle. Nach dem Schlüssel allein wären die Stände der
        // alten Quelle nur verdeckt und kämen beim Zurückwechseln wieder zum Vorschein; zugesagt
        // ist aber „verworfen beim Quellenwechsel". Ein `onChange` und kein `task`: Es soll beim
        // ersten Erscheinen nichts passieren, sondern genau beim Wechsel.
        .onChange(of: committedActiveSourceID) { _, _ in
            detailMetadataStore.removeAll()
        }
        .onChange(of: sourceSwitchCoordinator.completionGeneration) {
            router.selectedTab = .home
        }
        // Holt den Home-Tab nach vorn; das Abräumen des Stacks erledigt die `.id` an `homeStack`.
        // Bewusst OHNE `initial:`: Ein beim Erscheinen bereits stehender Zählerstand ist kein
        // Wechsel dieses Fensters. Der Zähler bewegt sich ausschließlich beim Wechselstart und
        // beim Import-Abschluss mit Quellwechsel; Wiederholung und Rückweg zählen NICHT mit,
        // sonst verwürfe der Abriss den laufenden Wiederaufbau unter dem 4-Sekunden-Netz.
        //
        // **Diese Zeile ist tragend, nicht kosmetisch.** Der Vorbereitungspfad hat bewusst keine
        // Zeitgrenze und keinen Abbrechen-Knopf (Nutzerentscheid 2026-08-17). Seine einzige
        // unbegrenzte Wartestelle ist die Bereitschaftsrunde: Melden kann nur eine Szene, deren
        // Home-Tab tatsächlich ausgewählt ist — bei einem anderen Tab läuft `HomeContent` nicht
        // an und meldet nie. Zusammen mit der Home-Vorbelegung eines frischen `AppRouter` hält
        // erst diese Zeile die Invariante „jede beteiligte Szene zeigt Home". Wer sie entfernt
        // oder an eine Bedingung hängt, nimmt der einzigen Stelle ohne Notbremse ihren Halt.
        .onChange(of: sourceSwitchCoordinator.homeRevealGeneration) {
            router.selectedTab = .home
        }
        .onChange(of: sourceSwitchCoordinator.routeToSourcesGeneration) {
            router.openSettings()
        }
        // B-877 §3.3: Ohne Startseite meldet die Szene die Bereitschaft des Quellenwechsels selbst.
        .headlessHomeReadiness(
            coordinator: sourceSwitchCoordinator, sceneID: sourceSwitchWindowID,
            homeVisible: visibleSections.contains(.home)
        )
        // B-877: Ändert sich die Sichtbarkeit, rückt eine nun ausgeblendete Auswahl auf den ersten
        // sichtbaren Bereich nach.
        .onChange(of: contentSectionVisibilityRevision) {
            router.clampSelectedTab()
        }
        .onAppear {
            // B-876 PR 7a: Ein Katalog-Commit entwertet Daten, die unter greifender Sperre gelesen wurden —
            // auch bei unverändertem Sperrstand (`noteCatalogChanged`). Das ist der einzige Weg, auf dem
            // ein Import den Katalog umlegt (`ImportFlowController.noteCatalogStageCommitted`).
            importFlowController.onCatalogDidUpdate = { [parentalControl] sourceID in
                detailMetadataStore.remove(sourceID: sourceID); parentalControl.noteCatalogChanged()
            }
            // B-876: Der Quellenwechsel bereitet Kategorielisten mit der aktuellen Lese-Epoche vor.
            sourceSwitchCoordinator.lockEpochProvider = { [parentalControl] in parentalControl.lockEpoch }
        }
        // B-877: Die Gruppenliste der Live-Quelle braucht nur, wer LiveTV zeigt. Wird LiveTV wieder
        // eingeblendet, läuft die Vorbereitung neu an.
        .task(id: LiveGroupPreheatID(
            sourceID: activeSourceID, liveVisible: visibleSections.contains(.liveTV)
        )) {
            guard let activeSourceID, visibleSections.contains(.liveTV) else { return }
            await liveGroupPreheater.prepare(
                sourceIDs: [activeSourceID],
                modelContainer: modelContext.container
            )
        }
        // `restartingTask` statt `.task(id:)`: Ein verworfener Neustart ließe den Quellenabgleich aus (B-985).
        .restartingTask(id: SourceReconcileID(
            storedRawID: activeSourceIDRaw,
            sourceIDs: allSources.map(\.id),
            importPresented: importFlowController.isPresented,
            importActivityGeneration: sourceSwitchCoordinator.importActivityGeneration
        )) {
            guard !importFlowController.isPresented else { return }
            let snapshots = allSources.map { SourceSnapshot(copying: $0) }
            sourceSwitchCoordinator.resumeDeferredSwitch(
                sources: snapshots,
                committedSourceID: committedActiveSourceID,
                container: modelContext.container
            )
            sourceSwitchCoordinator.reconcile(
                storedRawID: activeSourceIDRaw,
                sources: snapshots,
                container: modelContext.container
            )
        }
        // B-773/B-774/B-777: EIN Aufruf für beide Auslöser (Vordergrund/Kaltstart UND Nachholen
        // nach Playerschluss) — `router`/`committedActiveSourceID` bleiben `private`, die Klammern
        // gehen als Parameter statt über `view.` (`AppRootView+AutoRefresh.swift`).
        .autoRefreshTriggerWatch(
            on: self,
            committedSourceID: { committedActiveSourceID },
            isActive: scenePhase == .active,
            sourceIDs: allSources.map(\.id),
            hasPendingTopShelfLink: hasPendingTopShelfLinkNow
        )
        // B-634: CloudKit entfernt beim Löschen auf einem anderen Gerät nur die synchronisierte
        // `Source`-Zeile. Die Katalogdaten sind bewusst lokal und brauchen deshalb einen eigenen,
        // stillen Nachlauf. Die Repository-Methode prüft die Quelle selbst erneut und löscht über
        // den getorten Bulk-Pfad; diese View-Änderung ist nur der reaktive Auslöser.
        // `restartingTask` statt `.task(id:)`: Ein verworfener Neustart ließe Caches gelöschter Quellen liegen (B-985).
        .restartingTask(id: allSources.map(\.id)) {
            // Der Plakat-Kopf gleicht sich an derselben Naht ab. Die Liste dieser Ansicht ist nur der
            // Auslöser (sie kann beim ersten Rendern leer sein, siehe oben); der Abgleich liest die
            // lebenden Quellen selbst aus der Datenbank.
            await catalogHeroStore.reconcile()
            // Derselbe Abgleich für den gespeicherten Beliebt-Abgleich (B-826).
            await trendingRailStore.reconcile()
            await removeCachesOfDeletedSourcesUnlessReconciled()
        }
        // B-907 PR 5b (G4): Zeitmarken entfernter Quellen und Freigabe der Quellen — eigene Aufgabe mit gedeckelter
        // Wiederholung (`EpisodeSegmentSourceSync`), damit die Abgleiche oben nicht warten.
        .episodeSegmentSourceSync(sourceIDs: allSources.map(\.id))
        // B-205: Restore-Anfrage aus dem PiP-Fenster (`AVPlayerViewControllerDelegate
        // .restoreUserInterfaceForPictureInPictureStop...`, siehe `PiPPlaybackHolder`) —
        // präsentiert denselben `PlayerScreen` erneut, ANDOCKEND an die weiterlaufende Engine
        // (`resumeSession`), kein frischer Resolve.
        .fullScreenCover(item: $pipHolder.restoreRequest) { session in
            PlayerScreen(
                item: session.item, source: session.source, resumeSession: session,
                autoplayQueue: session.autoplayQueue
            )
        }
        .emptySourceRefreshDialog(
            coordinator: sourceSwitchCoordinator,
            importController: importFlowController,
            container: modelContext.container
        )
        .environment(router)
        .environment(importFlowController)
        .environment(pipHolder)
        .environment(engineFactory)
        .environment(heroSessionSeedStore)
        .environment(liveGroupPreheater)
    }

    private var activeSourceID: UUID? {
        sourceSwitchCoordinator.effectiveSourceID(committedSourceID: committedActiveSourceID)
    }

    private var committedActiveSourceID: UUID? {
        UUID(uuidString: activeSourceIDRaw)
    }

    /// B-777: von beiden Auslösern gebraucht (`.task` oben, `autoRefreshOnPlayerDismissedWatch`
    /// unten) — eine Stelle statt zweimal denselben `#if os(tvOS)`.
    private var hasPendingTopShelfLinkNow: Bool {
        #if os(tvOS)
        router.pendingTopShelfLink != nil
        #else
        false
        #endif
    }

    private var isBlockingOverlayPresented: Bool {
        importFlowController.isPresented || sourceSwitchCoordinator.isPresented
    }

    private var isBlockingWorkActive: Bool {
        importFlowController.isImporting
            || sourceSwitchCoordinator.isPreparing
            || sourceSwitchCoordinator.isRestoringPrevious
    }

    private struct SourceReconcileID: Equatable {
        let storedRawID: String
        let sourceIDs: [UUID]
        let importPresented: Bool
        let importActivityGeneration: Int
    }

}

/// B-877: Schlüssel der Live-Gruppen-Vorbereitung — Quelle und Sichtbarkeit von LiveTV.
private struct LiveGroupPreheatID: Equatable {
    let sourceID: UUID?
    let liveVisible: Bool
}

/// **Messgrenze für B-711.** Der Geräteablauf trennt zwei kontrollierte Durchgänge durch
/// Sperren der App. Tabwechsel bleiben reine Navigation und tragen keine Diagnose-Logik.
private func finishPosterLoadMeasurementPass() async {
    let resolveGeneration = await PosterResolveProbe.shared.rotate()
    let pixelGeneration = await PosterPixelProbe.shared.rotate()
    _ = await PosterResolveProbe.shared.flush(generation: resolveGeneration)
    _ = await PosterPixelProbe.shared.flush(generation: pixelGeneration)
}

/// **Die Wanderung der Zugangsdaten auf die neue Lesbarkeits-Stufe** (B-746 PR 2).
///
/// **Der Merker lebt im Prozess, nicht auf der Platte** — das ist der Unterschied, an dem der
/// Entwurf hängt. Ein persistiertes „erledigt" würde einen Lauf, der bei gesperrtem Gerät nichts
/// gefunden hat, für immer als Erfolg festschreiben; der Nutzer bliebe auf der alten Stufe sitzen,
/// obwohl nie etwas migriert wurde. Ein Prozess-Merker verhindert nur die Wiederholung bei jedem
/// Vordergrundwechsel und ist beim nächsten Start wieder offen.
///
/// **Gelatcht wird ausschließlich nach einem sauberen Lauf**: kein Fehlschlag bei der Aufzählung
/// und kein liegengebliebenes Item. Ein gesperrter Schlüsselbund liefert einen Fehlschlag, hebt den
/// Merker also nicht — der nächste Vordergrundwechsel versucht es erneut.
@MainActor
private enum CredentialAccessibilityMigrationLatch {
    static var erledigt = false
}

extension AppRootView {
    /// Austritt der Vollbilder (B-970): nur Ausblenden, ohne Skalierung, damit die Startseite darunter
    /// ruhig steht. Gleich bei „Bewegung reduzieren“, eine Überblendung bleibt erlaubt.
    static var overlayRemoval: AnyTransition {
        .opacity.animation(.easeOut(duration: Motion.overlayExit))
    }

    /// Läuft höchstens einmal je Prozess erfolgreich; folgenlose Aufrufe kosten eine Abfrage.
    ///
    /// **Abseits des Hauptakteurs**, weil die Schlüsselbund-Aufrufe blockieren: Sie sind zwar
    /// kurz, aber die Oberfläche hat davon nichts zu erwarten. Die Aufgabe ist an `.task`
    /// gebunden und damit an den Lebenszyklus der Ansicht — kein loser Task ohne Eigentümer.
    func migrateCredentialAccessibilityIfNeeded() async {
        guard !CredentialAccessibilityMigrationLatch.erledigt else { return }
        let ergebnis = await Task.detached(priority: .utility) {
            KeychainAccessibilityMigration.run()
        }.value
        guard ergebnis.failure == nil, ergebnis.failedItems == 0 else { return }
        CredentialAccessibilityMigrationLatch.erledigt = true
    }
}

// MARK: - Fensterform und Kontext der Titelbild-Darstellung (B-898 R3b)

private extension View {
    /// Misst die Form dieses Fensters und speist den `ArtworkPresentation.Context` in die Umgebung.
    func windowArtworkContext() -> some View {
        modifier(WindowArtworkContextModifier())
    }
}

/// **Eine Messung je Fenster** (B-898 R3b, Plan 3.2): Jedes Fenster hat seine eigene `AppRootView` und damit seine
/// eigene Form. Gemessen wird das **ganze Fenster** (Größe plus Sicherheitsränder), nicht die Fläche einer
/// Unteransicht — sonst kämen Start (eigener Messbereich) und Detail (innerhalb der Navigationsleiste) bei
/// fast quadratischen Fenstern zu verschiedenen Antworten. Die Aktion feuert nur beim Überschreiten der
/// Schwelle (`Bool`), nicht bei jedem Pixel. Die Messung für den Quellenwechsel bleibt davon unberührt.
///
/// Das Gerät fließt nur in die Frage ein, **ob „Automatisch“ angeboten wird** (iPad, iPhone Duo) — nie in die
/// Entscheidung des Aufbaus. Die Idiom- und Duo-Abfrage ist die vorhandene (`AppOrientationLock`).
private struct WindowArtworkContextModifier: ViewModifier {
    @State private var windowShape: WindowShape = .tall
    #if os(iOS)
    @State private var isDuoWindow = false
    #endif

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Bool.self) { proxy in
                let insets = proxy.safeAreaInsets
                return WindowShape(
                    width: proxy.size.width + insets.leading + insets.trailing,
                    height: proxy.size.height + insets.top + insets.bottom
                ) == .wide
            } action: { isWide in
                windowShape = isWide ? .wide : .tall
                #if os(iOS)
                isDuoWindow = AppOrientationLock.currentWindowIsDuo()
                #endif
            }
            #if os(iOS)
            .onAppear { isDuoWindow = AppOrientationLock.currentWindowIsDuo() }
            #endif
            .environment(\.artworkContext, context)
    }

    private var context: ArtworkPresentation.Context {
        #if os(iOS)
        .forDevice(
            isPad: UIDevice.current.userInterfaceIdiom == .pad, isDuo: isDuoWindow, windowShape: windowShape
        )
        #else
        // Apple TV: kein „Automatisch“ (Nutzerentscheid 2026-11-24), das Fenster ist immer quer.
        .fixed
        #endif
    }
}
