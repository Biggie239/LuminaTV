import SwiftUI
import SwiftData
import IPTVSync

/// Die Prüfung auf ein Zurücksetzen von einem anderen Gerät (B-743) — ausgelagert aus
/// `AppRootView`, weil die Datei sonst über das Längenlimit läuft.
///
/// Sie sitzt an diesem View und nicht am App-Einstieg, weil sie den geladenen Store braucht.
extension AppRootView {
    /// Durchreichung für den Modifier unten — `@Environment` ist außerhalb des Bodys nicht
    /// direkt lesbar, wenn der Modifier an einer anderen View hängt.
    var scenePhaseForSignals: ScenePhase { scenePhase }

    /// Zählt erfolgreiche CloudKit-Importe — der dritte Prüfzeitpunkt (B-743, §5.3).
    /// Bewusst der bestehende Beobachter statt einer zweiten Beobachtung.
    var cloudKitImportGeneration: Int {
        cloudKitSyncStatus.importGeneration
    }

    /// Eine Prüfung. Alles Weitere entscheidet `ResetSignalDecider` über Werten.
    func checkForRemoteReset() {
        if resetSignalMonitor == nil {
            guard case .ready(let location) = makeAppResetMarkerLocation() else { return }
            resetSignalMonitor = ResetSignalMonitor(cursorStore: location.cursorStore)
        }
        guard let monitor = resetSignalMonitor else { return }
        let container = modelContext.container

        // **Vor dem Abschluss des Onboardings wird gar nicht geprüft**.
        // Vorher hätte `check` bei fehlendem Cursor sofort adoptiert und dabei eine
        // Basislinie in der Vergangenheit festgeschrieben; `writeBaselineIfNeeded` weigert sich
        // danach zu Recht, sie zu ersetzen. Ein altes Signal, das erst nach dem Onboarding
        // eintrifft, wäre gegen diese Vergangenheit „neu" gewesen und ausgeführt worden — genau
        // das, was Entscheid 9 ausschließt.
        //
        // Die Reihenfolge ist deshalb ein Vertrag: erst Einrichtung, dann Basislinie, dann
        // Prüfung. Nie eine Prüfung davor.
        guard hasCompletedOnboardingForBaseline else { return }
        monitor.writeBaselineIfNeeded(container: container)

        monitor.check(
            container: container,
            ownMarkerIsBusy: resetControllerFromEntry.phase != .released
        )
        if let scope = monitor.consumePendingScope() {
            resetControllerFromEntry.presentRemoteReset(scope: scope, pipHolder: pipHolder)
        }
    }
}

extension View {
    /// Hängt die drei Prüfzeitpunkte an (B-743, §5.3): beim Erscheinen, bei jedem Aktivwerden
    /// und nach jedem erfolgreichen CloudKit-Import.
    ///
    /// **Drei und nicht einer**, weil der iCloud-Spiegel keinen zugesicherten Takt hat — die
    /// Nachricht kann Sekunden bis Minuten nach dem Start eintreffen. Genau deshalb verspricht
    /// auch kein Text „sofort beim Öffnen".
    @MainActor
    func remoteResetSignalWatch(on view: AppRootView) -> some View {
        self
            .task { view.checkForRemoteReset() }
            .onChange(of: view.scenePhaseForSignals) { _, neu in
                guard neu == .active else { return }
                view.checkForRemoteReset()
            }
            .onChange(of: view.cloudKitImportGeneration) { _, _ in view.checkForRemoteReset() }
            // Die Basislinie entsteht im Moment des Onboarding-Abschlusses (Entscheid 9). Ohne
            // diesen Auslöser käme sie erst beim nächsten Aktivwerden — und dazwischen könnte ein
            // älteres Signal fälschlich als auszuführen gelten.
            .onChange(of: view.hasCompletedOnboardingForBaseline) { _, abgeschlossen in
                guard abgeschlossen else { return }
                view.checkForRemoteReset()
            }
    }
}
