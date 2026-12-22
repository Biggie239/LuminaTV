import SwiftUI
import IPTVDesignSystem
import IPTVMetadata

/// Gemeinsamer App-Einstieg für iOS + tvOS: zeigt den animierten LuminaTV-Splash als
/// Overlay über dem normalen Bootstrap-Fluss — `AppBootstrapView` lädt den
/// ModelContainer unverändert dahinter weiter, der Splash blendet nach Abschluss der
/// Choreografie per Crossfade aus. Ein Wrapper hier statt Duplikation in beiden
/// `@main`-App-Structs.
struct AppEntryView<Content: View>: View {
    @ViewBuilder var content: () -> Content

    @Environment(\.scenePhase) private var scenePhase

    @State private var showSplash = true
    /// B-728: einziger Besitzer der Reset-Engine. Entscheidet, OB der Bootstrap-Baum unten
    /// überhaupt ENTSTEHT (siehe `body`) — nicht nur, ob er inert ist.
    @State private var resetController = AppResetController()
    /// Getrennt von `resetController.phase`, bewusst monoton (Plan 3.4): Der Bootstrap-Baum
    /// entsteht EINMAL, sobald der Start-Marker die erste Freigabe gibt — und bleibt danach
    /// gemountet, auch wenn ein aus den Einstellungen gestarteter Reset die Phase wieder von
    /// `.released` wegbewegt. Ohne diese Trennung risse ein Reset mitten aus den Einstellungen
    /// den gerade laufenden Baum samt seiner Teilnehmer (ImportFlowController, PiPPlaybackHolder,
    /// DownloadService-Koordinator) unter sich weg. `.id(resetGeneration)` bleibt der einzige
    /// gewollte Weg, ihn neu aufzubauen — nach einem ERFOLGREICHEN Reset.
    @State private var hasMountedBootstrap = false

    /// Erscheinungsbild-Wahl (B-460 Phase 7, `SettingsView`s „Darstellung"-Sektion schreibt
    /// denselben Key) — hier zentral statt in `AppRootView` angewendet, damit die Vorgabe VOR
    /// jedem `@Environment(\.colorScheme)`-Read im Baum greift (u.a. `AppRootView.body` selbst
    /// liest `colorScheme` für `.tint(...)`; ein Modifier weiter unten im selben Body käme dafür
    /// zu spät).
    @AppStorage(AppearanceMode.storageKey) private var appearanceModeRaw = AppearanceMode.defaultMode.rawValue

    /// Erststart-Onboarding-Gate (Design-Handoff „Canvas-4"). Gerätelokal wie das Erscheinungsbild —
    /// das Onboarding ist eine einmalige Einführung pro Installation, keine synchronisierte Wahl.
    @AppStorage(OnboardingGate.completedKey) private var hasCompletedOnboarding = false

    private var appearanceMode: AppearanceMode {
        AppearanceMode.resolved(fromRawValue: appearanceModeRaw)
    }

    /// Onboarding erscheint NACH dem Splash und nur, solange es noch nicht abgeschlossen wurde.
    private var showOnboarding: Bool {
        !showSplash && !hasCompletedOnboarding
    }

    private var isResetOverlayActive: Bool {
        resetController.phase != .released
    }

    var body: some View {
        ZStack {
            // B-728: Vor der ERSTEN Freigabe existiert dieser Baum gar nicht — nicht bloß
            // inert. Solange der Marker geprüft/fortgesetzt wird, dürfen dessen `.task`s
            // (Container, Preheater, Quellenwechsel-Wiederaufnahme …) gar nicht laufen. Danach
            // bleibt er gemountet (siehe `hasMountedBootstrap`-Doku) und wird bei einem aus den
            // Einstellungen gestarteten Reset nur noch inert geschaltet, wie Splash/Onboarding.
            if hasMountedBootstrap {
                AppBootstrapView(content: content)
                    .id(resetController.resetGeneration)
                    // B-972: Die Start-Bühne darf ihre erste Folie laden, solange nur die Animation darüberliegt —
                    // nicht unter der Einführung (nach der Animation) und nicht unter einem Zurücksetzen.
                    .environment(
                        \.isUnderLaunchAnimationOnly, showSplash && hasCompletedOnboarding && !isResetOverlayActive
                    )
                    // `.disabled` blockt tvOS-Fokus +
                    // Remote-Select, `.allowsHitTesting` Touch, `.accessibilityHidden`
                    // VoiceOver-Navigation.
                    .disabled(showSplash || showOnboarding || isResetOverlayActive)
                    .allowsHitTesting(!(showSplash || showOnboarding || isResetOverlayActive))
                    .accessibilityHidden(showSplash || showOnboarding || isResetOverlayActive)
            }

            if showSplash {
                SplashScreenView {
                    withAnimation(.easeInOut(duration: 0.4)) {
                        showSplash = false
                    }
                }
                .transition(.opacity)
            } else if isResetOverlayActive {
                AppResetProgressScreen(controller: resetController)
                    .transition(.opacity)
            } else if showOnboarding {
                onboarding
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(appearanceMode.colorScheme)
        .statusBarFollowsHomeStage()
        // Nur DEBUG, Startargument `-GridOverlay on` (B-898): Raster-Sichtprobe über der ganzen App.
        .gridOverlayIfRequested()
        // Nur DEBUG, Startargument `-EnrichedDemo on` (B-898 R2): Galerie der Bausteine mit lokal erzeugten
        // Bildern (Querbild, Wertung, Besetzung) — keine Daten, kein Netz.
        #if DEBUG && !os(tvOS)
        // B-909 PR 3: dazu Wertungsreihen aus dem echten Zusammensetzer (rote Tomate, Klecks, Wegfall der TMDB-Kapsel).
        .enrichedDemoIfRequested(ratingRows: DetailRatingComposer.demoRows.map { $0.map(DetailRating.init) })
        #else
        .enrichedDemoIfRequested()
        #endif
        .task {
            #if DEBUG
            // Nur UI-Tests (B-871/B-886): legen auf Wunsch den Fehlerfall an — vor der
            // Zettel-Prüfung und damit vor jedem Ladeversuch (auch vor `ensureStarted`, das auf
            // iOS selbst schon lädt). Hier statt in `AppBootstrapView`, das nach einem Reset neu
            // entsteht und den Store sonst erneut beschädigte.
            UITestStoreFixture.prepareIfRequested()
            UITestInterruptedResetFixture.prepareIfRequested()
            #endif
            await resetController.checkMarkerAtStart()
        }
        // B-796, B-822 (PR 6): Räumt die gerätelokalen Merker der TMDB-Anbindung weg (frühere
        // Anreicherungs-Auswahl, Schlüssel-Generation, Zeitstempel des Abholwegs). Ohne Merker und ohne
        // Reihenfolge-Anspruch: Niemand schreibt oder liest sie noch, nach dem ersten Start ist der
        // Aufruf wirkungslos. Die gemeinsame Attest-Kennung bleibt ausdrücklich stehen — der
        // TMDB-Abholweg von 2.0 benutzt sie. Der TMDB-Nutzerschlüssel aus 1.1 (iCloud) wird nicht
        // angefasst. B-902 (PR 3): Der zentral ausgelieferte 1.1-Schlüssel (gerätelokal, alter Platz)
        // wird gelöscht — 2.0 legt seinen Schlüssel an einem neuen Platz ab und liest den alten nie.
        // B-902 (PR 8): Dasselbe für die TheTVDB-Anbindung von 1.2 bis 1.4 — ihre gerätelokalen Merker
        // und das zentral ausgelieferte Token (gerätelokaler Schlüsselbund, nie synchronisiert).
        .task {
            LegacyTMDBKeychain.removeLegacyDefaults()
            TMDBKeyConfiguration.removeLegacyVendedKey()
            LegacyTVDBCleanup.removeLegacyDefaults()
            LegacyTVDBCleanup.removeLegacyToken()
        }
        // B-822 (PR 5a-1), B-902 (PR 6): Die Listen-Dateien früherer Fassungen — die TMDB-Wochenliste
        // von 1.1 (`trending-week.json`) und die TheTVDB-Beliebtheitsliste (`popular-tvdb-v1.json`) — und
        // die Abgleich-Dateien der Fassung v1 (TheTVDB-Nummern) werden nirgends mehr gelesen und hier
        // gelöscht. Gelöscht werden ausschließlich diese Namen, nicht die aktuelle Liste
        // (`trending-tmdb-v1.json`) und nicht die Abgleiche v2. Idempotent, nach dem ersten Start
        // wirkungslos.
        .task {
            if let directory = try? TrendingListFileStore.productionDirectoryURL() {
                await TrendingListFileStore(directoryURL: directory).removeLegacyLists()
            }
            if let directory = try? TrendingMatchFileStore.productionDirectoryURL() {
                await TrendingMatchFileStore(directoryURL: directory).removeLegacyFiles()
            }
        }
        // B-769: so früh wie möglich, unabhängig vom Reset-Überlagerungszustand — ein
        // Absturz VOR der ersten Reset-Freigabe soll trotzdem gesammelt werden.
        .task { startMetricKitDiagnostics() }
        // Erst nach der Startfreigabe (liegengebliebener Reset geprüft), nie davor.
        .vendsTMDBKeyInBackground(scenePhase: scenePhase, isReleased: hasMountedBootstrap)
        .onChange(of: resetController.phase, initial: true) { _, phase in
            if phase == .released {
                hasMountedBootstrap = true
            }
            // Am Einstieg, nicht erst am Fortschrittsbild: Ein Start-Resume läuft
            // unter dem Splash, bevor das Vollbild sichtbar ist.
            IdleTimerGuard.setDisabled(phase.isActivelyRunning)
        }
        .environment(resetController)
    }

    /// Plattformgerechte Präsentation: Apple TV zeigt das cinematische Storyboard, iPhone/iPad die
    /// durchwischbaren Seiten (Design-Handoff „Canvas-4").
    @ViewBuilder
    private var onboarding: some View {
        #if os(tvOS)
        OnboardingStoryboardView(onFinish: completeOnboarding)
        #else
        OnboardingPagesView(onFinish: completeOnboarding)
        #endif
    }

    private func completeOnboarding() {
        withAnimation(.easeInOut(duration: 0.4)) {
            hasCompletedOnboarding = true
        }
    }
}
