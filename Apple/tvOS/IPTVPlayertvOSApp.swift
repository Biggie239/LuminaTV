import SwiftUI
import IPTVDesignSystem
import IPTVSync

@main
struct IPTVPlayertvOSApp: App {
    /// B-860: Push-Empfang für den Geräteabgleich — dokumentierte UIKit-Ausnahme, siehe Delegate.
    @UIApplicationDelegateAdaptor(AppPresenceDelegate.self) private var presenceDelegate

    /// Wie ParentalControlModel auf iOS: Hintergrund sperrt, `.inactive` nicht (siehe `onChange` unten).
    @Environment(\.scenePhase) private var scenePhase

    /// B-876 PR 5: kleines Modell der Jugendschutz-Flächen. Ohne Build-Schalter lädt und sperrt es
    /// nichts. Auf Apple TV gibt es keine Geräteprüfung (`TVDeviceOwnerAuthenticator`); die PIN liegt
    /// gerätelokal im Schlüsselbund (`kSecAttrSynchronizable = false`, ADR 0010).
    @State private var parentalControl = ParentalControlModel(
        store: KeychainParentalControlStore(),
        authenticator: TVDeviceOwnerAuthenticator(),
        isOffered: ParentalControlReleaseGate.isOfferedInThisBuild
    )

    init() {
        #if DEBUG
        // B-874: vor jedem Lesen der Schalter (Sync-Modus, Einführung) — nur Simulator.
        TestDataMode.applyLaunchDefaultsIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            // Nur UI-Tests (B-891 PR 5): der Apple-TV-Player „von vorn" ohne Sitzung und Netz;
            // `-UITestTVDetail` (B-898 R6a): die Detailbühne ohne Quelle.
            if let epgMode = TVEPGSourcesFixture.requestedMode() {
                // B-905 PR 7b (P7-N6): echte TVSettingsSplitView mit erfundenen lokalen Werten (Fokustest).
                TVEPGSourcesHarness(mode: epgMode)
            } else if let mode = TVArchivePlayerFixture.requestedMode() {
                // Im Vollbildfenster wie der echte Player: Nur dort blieb der Fokus an der ausgeblendeten Bedienung
                // hängen (B-942). Im Wurzelfenster war der Fehler nicht nachstellbar.
                Color.black.fullScreenCover(isPresented: .constant(true)) { TVArchivePlayerHarness(mode: mode) }
            } else if let version = TVVersionFixture.requestedCase() {
                // B-908 P4d-2: die echten Film- und Serienseiten mit Fassungsknopf und netzfreien Lesern.
                TVVersionHarness(fixture: version)
            } else if let stage = PlayerStageFixture.requested() {
                // B-898 R9-1: Prüfstand der Player-Zustände (geteilte Datei, erfundene Werte).
                PlayerStageHarness(configuration: stage)
            } else if let tap = TVMovieTapFixture.requestedCase() {
                // B-908 P4d-1: die echte Filmseite mit netzfreien Lesern (früher Tipp, Titelstand, Neu starten).
                TVMovieTapHarness(fixture: tap)
            } else if let detail = TVDetailFixture.requestedCase() {
                // B-898 R6a: die Detailbühne mit erfundenen lokalen Werten (Sichtprüfung und Fokustest).
                TVDetailHarness(fixture: detail)
            } else if let series = TVSeriesDetailFixture.requestedCase() {
                // B-898 R6b: die Serienseite mit erfundenen lokalen Werten (Sichtprüfung und Fokustest).
                if series == .m3uOhneAngaben {
                    TVM3USeriesHarness()
                } else {
                    TVSeriesDetailHarness(fixture: series)
                }
            } else {
                appShell
            }
            #else
            appShell
            #endif
        }
    }

    private var appShell: some View {
        AppEntryView {
            // Die geteilte AppRootView ist die produktive Shell für beide Plattformen.
            AppRootView()
        }
        .parentalLockFailureAlert(parentalControl)
        .environment(parentalControl)
        .task { await parentalControl.load() }
        // Nur der Hintergrund sperrt, nicht `.inactive`. Ob der Bildschirmschoner die App in den
        // Hintergrund schickt, ist Gegenstand der Messung zu B-876 PR 5 (siehe Backlog).
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                parentalControl.appEnteredBackground()
                // B-905 PR 7b (V-11, P7-N8): Läufe der EPG-Quellen enden im Hintergrund. Geschlossen ein Nichts.
                if EPGSourcesReleaseGate.isOfferedInThisBuild {
                    Task { await EPGCoordinatorEntry.appDidEnterBackground() }
                }
            }
        }
    }
}
