import StoreKit
import SwiftUI
import IPTVDesignSystem
import IPTVPresentation
import IPTVSync

@main
struct IPTVPlayeriOSApp: App {
    @UIApplicationDelegateAdaptor(AppOrientationDelegate.self) private var orientationDelegate

    init() {
        // B-905 PR 9: Die Systemzugriffe des Trägers für „Jetzt synchronisieren“ (nur iPhone und iPad).
        EPGSyncBackgroundRuntime.shared.install()
        #if DEBUG
        // B-874: vor jedem Lesen der Schalter (Sync-Modus, Einführung) — nur Simulator.
        TestDataMode.applyLaunchDefaultsIfRequested()
        #endif
    }
    /// **App-weit, nicht je Fenster** (B-684): Auf dem iPad kann eine zweite Szene inaktiv sein,
    /// während die App im Vordergrund ist. Diese Phase fasst über alle Szenen zusammen — und die
    /// Frage, die dahinter steht, ist eine der App: Behandelt das System neue Aufträge als
    /// aufschiebbar oder nicht?
    @Environment(\.scenePhase) private var scenePhase

    /// B-876 PR 4: kleines Modell der Jugendschutz-Flächen. Ohne Build-Schalter lädt und sperrt es
    /// nichts. Das App-weite Modell mit Sperr-Momentaufnahme folgt in PR 6.
    @State private var parentalControl = ParentalControlModel(
        store: KeychainParentalControlStore(),
        authenticator: LocalDeviceOwnerAuthenticator(),
        isOffered: ParentalControlReleaseGate.isOfferedInThisBuild
    )

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                // B-898 R9-1: Prüfstand der Player-Zustände (nur DEBUG, nur Startargument, erfundene Werte).
                if let stage = PlayerStageFixture.requested() {
                    PlayerStageHarness(configuration: stage)
                } else {
                    appShell
                }
                #else
                appShell
                #endif
            }
            // Hot Reload: nur DEBUG-Simulator mit gestartetem Werkzeug, sonst wirkungslos.
            .hotReloadHost()
        }
    }

    private var appShell: some View {
            AppEntryView {
                AppRootView()
                    .modifier(ReviewPromptModifier())
            }
            .parentalAppSwitcherCover()
            .parentalLockFailureAlert(parentalControl)
            .environment(parentalControl)
            .task { await parentalControl.load() }
            // Der Koordinator merkt sich Aufträge, die im Hintergrund begonnen haben, und stösst
            // sie beim Aktivwerden erneut an — dann sind sie nicht mehr aufschiebbar.
            //
            // **Die Grenze ist der Hintergrund, nicht der Verlust des Fokus**.
            // Apple sagt zu `isDiscretionary` zu: Wird der Transfer gestartet, *während
            // die App im Hintergrund ist*, behandelt das System ihn immer als aufschiebbar. Eine
            // App mit offenem Kontrollzentrum oder Mitteilungszentrale ist aber **im Vordergrund**,
            // nur ohne Ereignisse — sie ist `.inactive`, nicht `.background`.
            //
            // Vorher stand hier `== .active`. Jedes Aufziehen des Kontrollzentrums markierte damit
            // einen gerade gestarteten Auftrag als aufschiebbar; beim Schliessen wurde er bei null
            // Bytes abgebrochen und neu angefordert — Abbruch und Neustart ohne jeden Anlass, und
            // bei Anbietern mit nur einer Verbindung ist genau das teuer.
            //
            // **Zur Ehrlichkeit über die Beleglage:** Apple benennt den Hintergrund-Fall
            // ausdrücklich, den Inactive-Fall nicht. Die Ableitung folgt deshalb der zugesagten
            // Regel und nicht einer Umkehrung davon. Läge sie doch falsch, bliebe ein solcher
            // Auftrag liegen — dafür gibt es die Erste-Byte-Frist und die 24-Stunden-Frist.
            .onChange(of: scenePhase, initial: true) { _, phase in
                let aktiv = phase != .background
                DownloadService.shared.setAppActive(aktiv)
                // B-744: Dieselbe Grenze für die Vordergrund-Schranke des Playlist-Imports.
                // Hinter ihr warten Aufrufer, deren Datei fertig ist — verarbeitet werden darf sie
                // erst im Vordergrund, weil 50.000 Einträge nicht ins Hintergrundfenster passen.
                // Ausnahme seit B-894: ein aktiver Hintergrund-Auftrag des Imports (ADR 0011).
                PlaylistTransferService.shared.setAppActive(aktiv)
                // B-876: Nur der Hintergrund sperrt, nicht `.inactive` (Kontrollzentrum).
                if phase == .background { parentalControl.appEnteredBackground() }
                // B-905 PR 6b (A-2): Läufe der EPG-Quellen enden im Hintergrund. Geschlossen ein Nichts.
                // B-905 PR 9: Die Phase geht an den Träger des Systemauftrags. Mit Träger enden nur nicht getragene Läufe,
                // ohne ihn alle (wie zuvor). Der Träger meldet über `EPGSyncBackgroundRuntime` an den Koordinator.
                if EPGSourcesReleaseGate.isOfferedInThisBuild {
                    EPGSyncCarrier.shared.appPhaseChanged(isBackground: phase == .background)
                }
            }
            // B-728: Der normale Vordergrund-Einstieg zog nach `AppBootstrapView`s eigenem
            // `.task` um — dieser Baum existiert erst nach der Reset-Freigabe. Der
            // System-Relaunch im Delegate läuft ohne dieses Gate an; den Reset-Zettel prüft dort
            // der Download-Dienst selbst, bevor er den Container lädt (B-897).
    }
}

/// **Bewertungsfrage nach dem Schließen des Players** (Nutzerentscheid 2026-10-19).
///
/// Zählt jeden Tag, an dem die App aktiv wird, und bittet ab dem dritten Nutzungstag um eine
/// Bewertung — einmal je Version und erst, wenn der letzte Player verschwunden ist. Bild-in-Bild
/// zählt als Player (`PlayerPresenceTracker`), die Frage wartet also auf dessen Ende. Nur iPhone
/// und iPad: tvOS kennt Apples Bewertungsdialog nicht.
private struct ReviewPromptModifier: ViewModifier {
    private static let defaultsKey = "reviewPrompt.policy"

    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    /// Steigt bei jedem Schließen des letzten Players; startet die verzögerte Prüfung neu.
    @State private var playerClosedRevision = 0

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase, initial: true) { _, phase in
                guard phase == .active else { return }
                updatePolicy { $0.recordUsage(on: .now, calendar: .current) }
            }
            // Tageswechsel während aktiver Nutzung: Auch ein Tag, an
            // dem die App durchgehend offen bleibt, ist ein Nutzungstag.
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                guard scenePhase == .active else { return }
                updatePolicy { $0.recordUsage(on: .now, calendar: .current) }
            }
            .onChange(of: PlayerPresenceTracker.shared.isPlayerPresent) { wasPresent, isPresent in
                if wasPresent, !isPresent { playerClosedRevision += 1 }
            }
            .task(id: playerClosedRevision) {
                guard playerClosedRevision > 0 else { return }
                // Erst die Schließ-Animation des Players auslaufen lassen.
                guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                promptIfDue()
            }
    }

    private func promptIfDue() {
        guard scenePhase == .active, !PlayerPresenceTracker.shared.isPlayerPresent else { return }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        var policy = loadPolicy()
        let isDue = policy.isDue(on: .now, calendar: .current, appVersion: version)
        if isDue { policy.markPrompted(appVersion: version) }
        savePolicy(policy)
        if isDue { requestReview() }
    }

    private func loadPolicy() -> ReviewPromptPolicy {
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
              let policy = try? JSONDecoder().decode(ReviewPromptPolicy.self, from: data)
        else { return ReviewPromptPolicy() }
        return policy
    }

    private func updatePolicy(_ change: (inout ReviewPromptPolicy) -> Void) {
        var policy = loadPolicy()
        change(&policy)
        savePolicy(policy)
    }

    private func savePolicy(_ policy: ReviewPromptPolicy) {
        if let data = try? JSONEncoder().encode(policy) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
