import Foundation
import SwiftData
import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// Der Engine-Aufruf und die Scope-Auflösung — ausgelagert aus `AppResetController`, weil die
/// Datei sonst über das Längenlimit läuft.
@MainActor
extension AppResetController {
    /// Welcher Scope für DIESEN Lauf gilt.
    ///
    /// **Der persistierte Stand gewinnt.** Er ist die einzige Quelle, die einen Prozessabbruch
    /// überlebt; `activeScope` ist der Spiegel im Arbeitsspeicher und nur für den frischen Start
    /// zuständig, bei dem es noch gar keinen Marker gibt. Die Zuweisung zurück an `activeScope`
    /// ist kein Nebeneffekt, sondern der Zweck: Danach beschriftet die Fortschrittsanzeige auch
    /// nach einer Wiederaufnahme die richtigen Schritte.
    func resolveScopeForRun(persisted: AppResetScope?) -> AppResetScope? {
        let effektiv = persisted ?? activeScope
        activeScope = effektiv
        return effektiv
    }

    func attemptEngineCall(
        location: AppResetMarkerLocation, participants: [any AppResetQuiesceParticipating],
        call: (AppResetEngine) async throws -> Bool
    ) async {
        var pollTask: Task<Void, Never>?
        defer { pollTask?.cancel() }
        // B-886: Ein Ladefehler der Datenbank ist eine eigene Lage, kein unlesbarer Zettel. Vorher
        // landete er im Catch unten bei `.unreadableMarker` — obwohl der Zettel lesbar war — und
        // „Aufgeben" brauchte dieselbe Datenbank: eine Sackgasse ohne Ausweg außer App löschen.
        let container: ModelContainer
        do {
            container = try await ModelContainerBootstrap.shared.load()
        } catch {
            phase = storeUnavailablePhase(location: location)
            return
        }
        do {
            let engine = try buildEngine(
                location: location, container: container, participants: participants
            )
            // **Der Scope kommt aus dem Marker, nicht aus dem Arbeitsspeicher**.
            // `activeScope` überlebt keinen
            // Prozessabbruch — und genau dann greift die Wiederaufnahme. Ein fortgesetzter
            // ferngesteuerter Lauf hätte sonst am Ende die Erfolgskarte des EIGENEN Resets
            // gezeigt, also exakt in dem Fall, für den der Marker überhaupt existiert.
            //
            // Nach dem Aufruf ist der Marker weg (Erfolg löscht ihn), deshalb VOR dem Aufruf.
            //
            // **Und ein Lesefehler ist keine Antwort** (dieselbe Regel, die `FileAppResetStateStore.load()` seit B-738 trägt). Wäre der
            // Fehler hier zu „kein Scope" geworden, hätte ein fortgesetzter Fernreset nach einem
            // einzigen klemmenden Lesevorgang die Erfolgskarte des eigenen gezeigt — und zwar
            // genau während der Wiederherstellung einer löschenden Operation. Der Lauf startet
            // deshalb gar nicht erst: Die Karte für den unlesbaren Marker ist die richtige
            // Antwort auf „ich weiß nicht, was hier läuft".
            let persistierterStand: AppResetPersistedState
            do {
                persistierterStand = try await engine.status()
            } catch {
                phase = .unreadableMarker
                return
            }
            currentEngine = engine
            let laufScope = resolveScopeForRun(persisted: persistierterStand.scope)
            pollTask = Task { [weak self] in await self?.pollProgress(engine: engine) }
            await Self.quiesceDownloadsIfPresent()
            let completed = try await call(engine)
            lastCompletedStep = nil
            if completed {
                await PosterDiskStore.shared.resetAfterExternalClear()
            }
            // B-743: Ein ferngesteuerter Lauf endet OHNE Erfolgskarte direkt im Onboarding
            // (Entscheid 3). Der eigene behält seine Karte — dort hat der Nutzer den Vorgang
            // selbst ausgelöst und darf sehen, dass er durch ist.
            switch AppResetPhase.afterSuccessfulEngineCall(
                didCompleteReset: completed, scope: laufScope
            ) {
            case .phase(let neuePhase):
                phase = neuePhase
            case .finishIntoOnboarding:
                finishIntoOnboarding()
            }
        } catch {
            guard let engine = currentEngine else {
                // Komposition selbst ist gescheitert — fail-closed, nicht freigeben.
                phase = .unreadableMarker
                return
            }
            // `run()`/`resumeIfNeeded()` wandeln laut eigenem Vertrag JEDEN Fehler bereits in ein
            // `AppResetError`, bevor er den Aufrufer erreicht (s. `AppResetEngine.run()`) — der
            // `?? Self.unexpectedNonResetError`-Zweig ist damit nur die vom Compiler verlangte
            // Erschöpfung eines generisch `throws` deklarierten Closure-Typs, kein realer Pfad.
            let thrown = (error as? AppResetError) ?? Self.unexpectedNonResetError
            phase = await refreshPhase(engine: engine, thrown: thrown)
        }
    }
}
