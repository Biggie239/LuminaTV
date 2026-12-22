import Foundation
import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// Der Ausweg „Trotzdem alles löschen" (B-886).
///
/// **Warum es ihn gibt.** Wurde ein Reset unterbrochen und startet danach die Datenbank nicht,
/// brauchten Fortsetzen wie Aufgeben genau diese Datenbank — die App blieb auf einer Karte ohne
/// Ausgang stehen. Das Notlöschen läuft deshalb ohne Engine und ohne Container: Es löscht die
/// gerätelokalen Daten samt der Store-Dateien und führt in die Einrichtung.
@MainActor
extension AppResetController {
    /// Die Karte „Datenbank startet nicht". Liest den Zettel direkt (ohne Engine) und zählt mit,
    /// wie oft der Reset in diesem Prozess schon daran gescheitert ist.
    func storeUnavailablePhase(location: AppResetMarkerLocation) -> AppResetPhase {
        storeUnavailableCount += 1
        let marker = AppResetStoreUnavailable.marker(from: location.store.load)
        return .storeUnavailable(
            AppResetStoreUnavailable(
                marker: marker,
                failedRetries: storeUnavailableCount - 1,
                containerWasLive: ModelContainerBootstrap.shared.hasEverCreatedContainer
            )
        )
    }

    /// Die Wiederholungswege, die nicht über den normalen Engine-Aufruf laufen. `true` heißt:
    /// erledigt, `retry()` macht nichts weiter.
    func retryEmergencyRoutes() async -> Bool {
        switch phase {
        case .storeUnavailable(let lage):
            // Unlesbarer Zettel: Wiederholen ist das erneute Aufgeben — derselbe Weg, an dem es
            // gescheitert ist. Laufender oder kein Zettel: der normale Wiederholungsweg.
            guard lage.marker == .unreadable else { return false }
            await abandon()
            return true
        case .failed(let state):
            // Ein gescheitertes Notlöschen wird nur durch ein erneutes Notlöschen fortgesetzt —
            // die Engine weist den markierten Zettel ab.
            guard let policy = state.emergencyWipe,
                  case .ready(let location) = resolveMarkerLocation() else { return false }
            await runEmergencyWipe(location: location, policy: policy)
            return true
        default:
            return false
        }
    }

    /// „Alles löschen" im Bestätigungsdialog der Karte.
    func confirmEmergencyWipe() async {
        guard case .storeUnavailable(let lage) = phase else { return }
        let offer = AppResetStoreUnavailableOffer(lage)
        guard offer.offersEmergencyWipe, let policy = offer.policy,
              case .ready(let location) = resolveMarkerLocation() else { return }
        await runEmergencyWipe(location: location, policy: policy)
    }

    /// „Abbrechen" — nur, wenn kein Reset läuft (der aus den Einstellungen gestartete konnte gar
    /// nicht beginnen). Es wurde nichts gelöscht; die App läuft weiter.
    func cancelStoreUnavailable() {
        guard case .storeUnavailable(let lage) = phase,
              AppResetStoreUnavailableOffer(lage).allowsCancel else { return }
        storeUnavailableCount = 0
        activeScope = nil
        retryAsSettingsStart = false
        clearRefusals()
        phase = .released
    }

    /// Führt das Notlöschen aus — auch beim Start, wenn ein angefangenes fortzusetzen ist.
    ///
    /// **Reihenfolge verbindlich** (Plan): Downloads ruhigstellen → Bootstrap
    /// belegen → löschen → bei ausgeschaltetem Abgleich den eingefrorenen Modus noch in der
    /// Belegung kippen → Belegung freigeben → Bildspeicher/Bühne → Einrichtung (darin der
    /// Download-Neustart). Erst nach der Freigabe darf ein Container entstehen.
    func runEmergencyWipe(location: AppResetMarkerLocation, policy: AppResetEmergencyPolicy) async {
        phase = .emergencyWiping
        await Self.quiesceDownloadsIfPresent()
        // Ein schon markierter Zettel behält seinen Auftrag; nur der frische nimmt `policy`.
        let storedPolicy = (try? location.store.load())?.emergencyWipe
        let effective = storedPolicy ?? policy
        do {
            let wipe = try makeEmergencyWipe(location: location)
            try await ModelContainerBootstrap.shared.withExclusiveStoreAccess {
                try await wipe.run(policy: policy)
                // Zulässig nur hier: Die Belegung beweist, dass im Prozess nie ein Container
                // lebte, der den alten Modus eingefroren hält. Der Neuaufbau in DIESER Sitzung
                // läuft immer lokal: Ob nach einem gescheiterten Spiegel-Start
                // ein zweiter Spiegel im selben Prozess sauber anläuft, ist nicht belegt.
                if effective.keepsCloudSyncDisabled {
                    CloudKitSyncPreference.shared.disableForLocalReset()
                } else {
                    // Werkszustand: Der Abgleich ist gewünscht und läuft ab dem nächsten Start.
                    CloudKitSyncPreference.shared.useLocalModeForThisSession()
                }
            }
        } catch let error as StoreRebuildError where storedPolicy == nil {
            // Die Belegung wurde verweigert, bevor irgendetwas gelöscht wurde.
            switch error {
            case .containerAlreadyLive:
                // Die Datenbank öffnet inzwischen — der reguläre Weg ist der richtige.
                await retry()
            case .loadInFlight, .storesClaimedForErase:
                // Ein Laden läuft noch; ob es gelingt, ist offen. Die Karte bleibt.
                phase = storeUnavailablePhase(location: location)
            }
            return
        } catch {
            phase = failurePhaseAfterEmergencyWipe(location: location, thrown: error)
            return
        }
        await PosterDiskStore.shared.resetAfterExternalClear()
        #if os(tvOS)
        await TopShelfStagePublisher.publishEmpty()
        #endif
        // Der Scope des unterbrochenen Laufs ist erledigt. Bliebe er stehen, kippte
        // `finishIntoOnboarding` bei `.ownLocal` den Modus ein zweites Mal — bei der
        // Werkszustand-Policy (unlesbarer Zettel) wäre das falsch.
        activeScope = nil
        finishIntoOnboarding()
    }

    /// Nach einem gescheiterten Notlöschen: der frisch gelesene Zettel entscheidet. Läuft er,
    /// steht die Fehlerkarte mit „Wiederholen" (Aufgeben gibt es dort nicht).
    private func failurePhaseAfterEmergencyWipe(
        location: AppResetMarkerLocation, thrown: any Error
    ) -> AppResetPhase {
        let mapped = (thrown as? AppResetError) ?? Self.unexpectedNonResetError
        do {
            let state = try location.store.load()
            return AppResetPhase.afterFailedEngineCall(state: state, thrown: mapped)
        } catch {
            return .unreadableMarker
        }
    }

    /// Dieselben Ports wie die Engine (Wurzeln, Schlüsselbund-Ausnahmen, Einstellungs-Domain,
    /// Jugendschutz), dazu der Löscher beider Store-Dateifamilien — Marker und Cursor geschützt.
    private func makeEmergencyWipe(location: AppResetMarkerLocation) throws -> AppResetEmergencyWipe {
        guard let bundleID = Bundle.main.bundleIdentifier else {
            throw AppResetCompositionError.missingBundleIdentifier
        }
        let protected = [location.protectedFileURL, location.protectedCursorFileURL].compactMap { $0 }
        return AppResetEmergencyWipe(
            stateStore: location.store,
            files: try makeResetFileCleaner(location: location),
            keychain: Self.makeKeychainReset(),
            userDefaults: PersistentDomainReset(defaults: .standard, domainName: bundleID),
            storeFiles: try AllStoresEraser.forProductionStores(protecting: protected),
            parentalControl: LiveParentalControlReset(),
            cursorStore: location.cursorStore,
            participants: participantsProvider()
        )
    }
}
