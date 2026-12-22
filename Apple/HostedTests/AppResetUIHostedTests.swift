import Foundation
import Security
import Testing
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// Reine Zustandslogik der Fehler-/Aufgeben-Karte (B-728, Plan 3.10): `AppResetFailureOffer` ist
/// eine wertsemantische Ableitung ohne Engine/Controller — deshalb hier ohne App-Start testbar.
@Suite struct AppResetFailureOfferHostedTests {
    @Test func offersRetryForARegularStepFailure() {
        let state = AppResetPersistedState(
            isRunning: true, lastCompletedStep: .deleteLocal,
            lastFailure: .stepFailed(step: .deleteFiles), failedStep: .deleteFiles, failureCount: 1
        )
        let offer = AppResetFailureOffer(state: state)
        #expect(offer.allowsRetry)
        #expect(offer.allowsAbandon)
        #expect(offer.failedStep == .deleteFiles)
        #expect(offer.failureCount == 1)
        #expect(!offer.isMarkerClearFailure)
        #expect(!offer.isUnreadableMarker)
        #expect(!offer.isIdentityUnavailable)
    }

    /// `markerClearFailed` ist kein Löschschritt — `failedStep` bleibt `nil` und darf nicht als
    /// „Schritt 1" erscheinen (Plan §9).
    @Test func markerClearFailureHasNoFailedStepButAllowsRetry() {
        let state = AppResetPersistedState(
            isRunning: true, lastCompletedStep: .sweep,
            lastFailure: .markerClearFailed, failedStep: nil, failureCount: 1
        )
        let offer = AppResetFailureOffer(state: state)
        #expect(offer.isMarkerClearFailure)
        #expect(offer.failedStep == nil)
        #expect(offer.allowsRetry)
        #expect(offer.allowsAbandon)
    }

    @Test func unreadableMarkerOffersOnlyAbandon() {
        let offer = AppResetFailureOffer.unreadableMarker
        #expect(!offer.allowsRetry)
        #expect(offer.allowsAbandon)
        #expect(offer.isUnreadableMarker)
        #expect(!offer.isIdentityUnavailable)
    }

    @Test func identityUnavailableOffersRetryButNotAbandon() {
        let offer = AppResetFailureOffer.identityUnavailable
        #expect(offer.allowsRetry)
        #expect(!offer.allowsAbandon)
        #expect(offer.isIdentityUnavailable)
        #expect(!offer.isUnreadableMarker)
    }

    /// B-738: Kein laufender Marker auswertbar, aber der Aufruf ist geworfen — Wiederholen UND
    /// Aufgeben, kein Fehlversuchszähler (nicht persistierbar ohne Marker), Domain/Code des
    /// ursprünglichen Fehlers bleiben für die Karte erhalten.
    @Test func failedWithoutMarkerOffersRetryAndAbandonWithoutAFailureCount() {
        let offer = AppResetFailureOffer.failedWithoutMarker(
            .markerWriteFailed(domain: NSCocoaErrorDomain, code: 4)
        )
        #expect(offer.allowsRetry)
        #expect(offer.allowsAbandon)
        #expect(offer.failureCount == 0)
        #expect(offer.failedStep == nil)
        #expect(!offer.isMarkerClearFailure)
        #expect(!offer.isUnreadableMarker)
        #expect(!offer.isIdentityUnavailable)
        #expect(offer.errorToken?.domain == NSCocoaErrorDomain)
        #expect(offer.errorToken?.code == 4)
        #expect(offer.isMarkerWriteFailure)
    }

    /// Ein anderer geworfener Fehler als `markerWriteFailed` darf **weder** die Marker-Geschichte
    /// noch einen erfundenen Code zeigen: Ein Fallback auf `(nil, 0)`
    /// stünde als „fremder Bereich 0" unter einem Titel, der eine falsche Ursache nennt.
    @Test func failedWithoutMarkerInventsNeitherStoryNorCodeForOtherErrors() {
        let offer = AppResetFailureOffer.failedWithoutMarker(.markerClearFailed)
        #expect(offer.errorToken == nil)
        #expect(!offer.isMarkerWriteFailure)
    }

    /// **Der häufigere Fall trägt den Code jetzt auch**: Ein echter
    /// Schrittfehler aus dem persistierten Zettel zeigt Bereich und Zahl — auf einem Apple TV
    /// ist diese Karte der einzige Diagnosekanal, das Protokoll ist privat.
    @Test func aPersistedStepFailureCarriesItsCodeToTheCard() {
        var zettel = AppResetPersistedState(isRunning: true, lastCompletedStep: nil)
        zettel.lastFailure = .stepFailed(step: .deleteFiles, domain: NSPOSIXErrorDomain, code: 28)
        let offer = AppResetFailureOffer(state: zettel)
        #expect(offer.errorToken?.domain == NSPOSIXErrorDomain)
        #expect(offer.errorToken?.code == 28)
        #expect(!offer.isMarkerWriteFailure)
    }

    /// Ein Zettel aus einer Version vor B-738 trägt weder Bereich noch Code — dann darf auch
    /// nichts erscheinen statt „fremder Bereich 0".
    @Test func aLegacyStepFailureShowsNoInventedCode() {
        var zettel = AppResetPersistedState(isRunning: true, lastCompletedStep: nil)
        zettel.lastFailure = .stepFailed(step: .deleteFiles)
        let offer = AppResetFailureOffer(state: zettel)
        #expect(offer.errorToken == nil)
    }
}

@Suite struct AppResetPhaseMappingHostedTests {
    @Test func resetChoiceDefaultsToLocalOnly() {
        let choice = AppResetSettingsChoice()
        #expect(choice.scope == .ownLocal)
        #expect(!choice.deletesCloudData)
        #expect(!choice.wipesOtherDevices)
    }

    /// Der Schalter „Andere Geräte vollständig zurücksetzen" darf den lokalen Standard
    /// nicht in einen Cloud-Scope umbiegen — `startFromSettings` übernimmt genau diese
    /// Abbildung, noch bevor Marker oder Kennung stehen.
    @Test func wipingOtherDevicesDoesNotChangeTheLocalDefaultScope() {
        let choice = AppResetSettingsChoice(deletesCloudData: false, wipesOtherDevices: true)
        #expect(choice.scope == .ownLocal)
    }

    @Test func cloudResetMustBeSelectedExplicitly() {
        let choice = AppResetSettingsChoice(deletesCloudData: true, wipesOtherDevices: false)
        #expect(choice.scope == .own(broadcastWipesDeviceState: false))
    }

    /// Der EIGENE Lauf behält seine Erfolgskarte — dort hat der Nutzer den Vorgang selbst
    /// ausgelöst und darf sehen, dass er durch ist.
    @Test func successfulOwnCallWithCompletionIsSucceeded() {
        #expect(
            AppResetPhase.afterSuccessfulEngineCall(didCompleteReset: true, scope: nil)
                == .phase(.succeeded)
        )
        #expect(
            AppResetPhase.afterSuccessfulEngineCall(
                didCompleteReset: true, scope: .own(broadcastWipesDeviceState: true)
            ) == .phase(.succeeded)
        )
        #expect(
            AppResetPhase.afterSuccessfulEngineCall(didCompleteReset: true, scope: .ownLocal)
                == .phase(.succeeded)
        )
    }

    @Test func successfulEngineCallWithoutCompletionIsReleased() {
        #expect(
            AppResetPhase.afterSuccessfulEngineCall(didCompleteReset: false, scope: nil)
                == .phase(.released)
        )
    }

    /// **B-743, Entscheid 3:** Ein ferngesteuerter Lauf endet OHNE
    /// Erfolgskarte direkt im Onboarding. Vorher lief er durch denselben Ausdruck wie der eigene
    /// und blieb auf der Karte stehen — der Nutzer hätte einen Vorgang quittieren müssen, den er
    /// nie ausgelöst hat.
    @Test func aSuccessfulRemoteRunGoesStraightToOnboarding() {
        for scope in [AppResetScope.remoteFull(number: 4), .remoteCleanup(number: 4)] {
            #expect(
                AppResetPhase.afterSuccessfulEngineCall(didCompleteReset: true, scope: scope)
                    == .finishIntoOnboarding,
                "Scope \(scope) darf keine Erfolgskarte zeigen."
            )
        }
    }

    /// **B-743, Entscheid 12:** Aufgeben eines ferngesteuerten Laufs führt ebenfalls ins
    /// Onboarding — der Bestand ist womöglich halb geräumt, je nachdem wie weit der Lauf kam.
    /// Vorher gab derselbe Weg das Gerät einfach in die alte App zurück.
    @Test func abandoningARemoteRunGoesToOnboarding() {
        #expect(AppResetPhase.afterSuccessfulAbandon(scope: .remoteCleanup(number: 4))
            == .finishIntoOnboarding)
        #expect(AppResetPhase.afterSuccessfulAbandon(scope: .remoteFull(number: 4))
            == .finishIntoOnboarding)
    }

    /// Der eigene Lauf und ein Altmarker geben unverändert frei.
    @Test func abandoningAnOwnRunJustReleases() {
        #expect(AppResetPhase.afterSuccessfulAbandon(scope: nil) == .phase(.released))
        #expect(AppResetPhase.afterSuccessfulAbandon(scope: .own(broadcastWipesDeviceState: false))
            == .phase(.released))
    }

    @Test func abandoningALocalResetRebuildsIntoOnboarding() {
        #expect(AppResetPhase.afterSuccessfulAbandon(scope: .ownLocal) == .finishIntoOnboarding)
    }

    @Test func identityUnavailableIsNotActivelyRunning() {
        #expect(!AppResetPhase.identityUnavailable.isActivelyRunning)
        #expect(AppResetPhase.resuming.isActivelyRunning)
        #expect(AppResetPhase.running.isActivelyRunning)
        #expect(!AppResetPhase.succeeded.isActivelyRunning)
    }

    @Test func identityUnavailableReleasesWhenNothingIsRunning() {
        #expect(AppResetPhase.afterIdentityUnavailable(peek: .missing) == .released)
        #expect(AppResetPhase.afterIdentityUnavailable(peek: .notRunning) == .released)
    }

    @Test func identityUnavailableStaysClosedWhenAResetIsInFlightOrUnreadable() {
        #expect(AppResetPhase.afterIdentityUnavailable(peek: .running) == .identityUnavailable)
        #expect(AppResetPhase.afterIdentityUnavailable(peek: .unreadable) == .identityUnavailable)
    }

    /// Fail-closed-Invariante (B-738): Ein geworfener Engine-Aufruf endet NIE als `.released` —
    /// auch dann nicht, wenn der frisch gelesene Marker gerade nicht (mehr) läuft.
    @Test func failedEngineCallWithARunningMarkerStaysFailed() {
        let state = AppResetPersistedState(
            isRunning: true, lastCompletedStep: .deleteLocal,
            lastFailure: .stepFailed(step: .deleteFiles), failedStep: .deleteFiles, failureCount: 1
        )
        let phase = AppResetPhase.afterFailedEngineCall(
            state: state, thrown: .stepFailed(step: .deleteFiles)
        )
        #expect(phase == .failed(state))
    }

    /// Genau der B-738-Fall: Das allererste Marker-Speichern scheitert, es liegt also nie ein
    /// laufender Marker vor — `afterFailedEngineCall` darf das trotzdem NICHT als `.released`
    /// lesen, sonst verschwindet das Overlay, obwohl der Aufruf geworfen hat.
    @Test func failedEngineCallWithoutARunningMarkerIsNotReleased() {
        let thrown = AppResetError.markerWriteFailed(domain: NSCocoaErrorDomain, code: 4)
        let phase = AppResetPhase.afterFailedEngineCall(state: .idle, thrown: thrown)
        #expect(phase == .failedWithoutMarker(thrown))
        #expect(phase != .released)
    }
}

/// Die App-seitige Komposition lehnt eine Downloads-Wurzel ab, die den Reset-Marker enthielte —
/// dieselben Wurzeln, die `AppResetController` produktiv übergibt (Plan 3.10).
///
/// Seit B-743 gilt dasselbe für den **Signal-Cursor**: Auch er muss jeden Reset überleben.
@Suite struct AppResetCompositionHostedTests {
    private var produktionsWurzeln: [URL] {
        [DownloadService.downloadsRoot, PosterDiskStore.productionCacheDirectory()]
    }

    /// Beide geschützten Dateien, so wie die Weiche sie produktiv übergibt.
    private var geschuetzteDateien: [URL] {
        get throws {
            [
                try FileAppResetStateStore.productionFileURL(),
                try FileResetSignalCursorStore.productionFileURL()
            ]
        }
    }

    @Test func directoryTreeResetRejectsADownloadsRootContainingTheMarker() throws {
        let marker = DownloadService.downloadsRoot
            .appending(path: "de.lokalwerk.iptv.reset", directoryHint: .isDirectory)
            .appending(path: "state.json")
        #expect(throws: DirectoryTreeResetError.rootContainsResetMarker) {
            _ = try DirectoryTreeReset(
                roots: self.produktionsWurzeln,
                protectedURLs: [marker]
            )
        }
    }

    /// **B-743:** Dasselbe für die Cursor-Datei. Ohne den zweiten Schutz nähme eine künftige
    /// Löschwurzel den Stand mit, der den Reset überleben soll — und ein Gerät ohne Cursor hält
    /// jede alte Nachricht für neu.
    @Test func directoryTreeResetRejectsARootContainingTheCursor() throws {
        let cursor = DownloadService.downloadsRoot
            .appending(path: "de.lokalwerk.iptv.reset", directoryHint: .isDirectory)
            .appending(path: FileResetSignalCursorStore.fileName)
        #expect(throws: DirectoryTreeResetError.rootContainsResetMarker) {
            _ = try DirectoryTreeReset(
                roots: self.produktionsWurzeln,
                protectedURLs: [try FileAppResetStateStore.productionFileURL(), cursor]
            )
        }
    }

    @Test func directoryTreeResetAcceptsTheProductionRootsWithBothProtectedFiles() throws {
        let files = try DirectoryTreeReset(
            roots: produktionsWurzeln,
            protectedURLs: try geschuetzteDateien
        )
        #expect(files.roots.count == 2)
    }

    /// **Marker und Cursor liegen im selben Verzeichnis, aber in verschiedenen Dateien.**
    /// Wären es dieselben, überschriebe eines das andere; läge der Cursor woanders, träfe ihn
    /// der Backup-Ausschluss des Marker-Ordners nicht.
    @Test func markerAndCursorShareTheDirectoryButNotTheFile() throws {
        let dateien = try geschuetzteDateien
        #expect(dateien[0] != dateien[1])
        #expect(dateien[0].deletingLastPathComponent() == dateien[1].deletingLastPathComponent())
        #expect(
            dateien[0].deletingLastPathComponent().lastPathComponent
                == FileAppResetStateStore.directoryName
        )
    }

    /// **Die Produktionsweiche liefert wirklich beide Speicher.** Genau diese Verdrahtung fehlte
    /// im ersten Anlauf von B-743: Cursor-Speicher, Entscheidungstafel
    /// und Löschwege waren getestet — und im Produktpfad trotzdem unbenutzt. Diese Lücke liegt
    /// zwischen den Bausteinen und fällt keinem Unit-Test der Bausteine auf.
    @MainActor
    @Test func theProductionSwitchProvidesMarkerAndCursor() throws {
        guard case .ready(let location) = makeAppResetMarkerLocation() else {
            Issue.record("Die Produktionsweiche liefert keinen Ort — Komposition unbrauchbar.")
            return
        }
        #expect(location.protectedFileURL != nil, "iOS braucht die Marker-Datei.")
        #expect(location.protectedCursorFileURL != nil, "iOS braucht die Cursor-Datei.")
        #expect(location.protectedFileURL != location.protectedCursorFileURL)
        // Der Cursor-Speicher ist der DATEI-Weg, nicht irgendeiner. Ein Speicher-Double hier
        // wäre schlimmer als keiner: Er überlebte den Neustart nicht, und ein Fernlauf käme
        // trotzdem als „erledigt" durch.
        #expect(location.cursorStore is FileResetSignalCursorStore)
        #expect(location.store is FileAppResetStateStore)
    }

    @MainActor
    @Test func participantsAlwaysIncludeProcessSingletons() {
        let withoutImport = AppResetController.makeParticipants(importFlowController: nil)
        #expect(withoutImport.contains { ($0 as AnyObject) === SourceSwitchCoordinator.shared })
        #expect(withoutImport.contains { ($0 as AnyObject) === SeriesDirectoryHealCoordinator.shared })
        #expect(!withoutImport.contains { $0 is ImportFlowController })
        // B-817: Ohne die Barriere kann ein laufender Poster-Schreiber den Aufräum-Lauf blockieren.
        #expect(withoutImport.contains { $0 is PosterDiskStoreResetBarrier })

        let importController = ImportFlowController()
        let withImport = AppResetController.makeParticipants(importFlowController: importController)
        #expect(withImport.contains { ($0 as AnyObject) === importController })
        #expect(withImport.contains { ($0 as AnyObject) === SourceSwitchCoordinator.shared })
    }
}

/// Gerätelokale Installations-Kennung: eine Quelle (Keychain), Vendor-ID nur als Saat.
@Suite struct InstallIdentityHostedTests {
    @MainActor
    @Test func returnsTheSameIdentityTwice() throws {
        #expect(try InstallIdentity.current() == InstallIdentity.current())
    }

    @Test func existingKeychainValueWinsOverVendorID() {
        let resolved = InstallIdentity.resolve(
            keychainStatus: errSecSuccess,
            existingValue: "keychain-id",
            vendorID: "vendor-id",
            generatedFallback: "generated-id"
        )
        #expect(resolved == .useExisting("keychain-id"))
    }

    @Test func missingItemSeedsFromVendorID() {
        let resolved = InstallIdentity.resolve(
            keychainStatus: errSecItemNotFound,
            existingValue: nil,
            vendorID: "vendor-id",
            generatedFallback: "generated-id"
        )
        #expect(resolved == .createNew("vendor-id"))
    }

    @Test func missingItemWithoutVendorUsesFallback() {
        let resolved = InstallIdentity.resolve(
            keychainStatus: errSecItemNotFound,
            existingValue: nil,
            vendorID: nil,
            generatedFallback: "generated-id"
        )
        #expect(resolved == .createNew("generated-id"))
    }

    @Test func protectedDataUnavailableDoesNotInventAnIdentity() {
        let resolved = InstallIdentity.resolve(
            keychainStatus: errSecInteractionNotAllowed,
            existingValue: nil,
            vendorID: "vendor-id",
            generatedFallback: "generated-id"
        )
        #expect(resolved == .unavailable)
    }

    @Test func emptyExistingValueIsUnavailableNotANewIdentity() {
        let resolved = InstallIdentity.resolve(
            keychainStatus: errSecSuccess,
            existingValue: "",
            vendorID: "vendor-id",
            generatedFallback: "generated-id"
        )
        #expect(resolved == .unavailable)
    }
}

/// B-738: `ActivityQuiesced` lief bis hierher ungeprüft in den generischen `UserFacingErrorText`-
/// Fallback und zeigte „fremder Bereich <Zahl>" statt des Grunds (Reset läuft/ist unvollständig).
/// `ImportFlowController.errorMessage(for:)` und `SourceFormLogic.errorDescription(for:)` fangen
/// `ActivityQuiesced` seither vorher ab und zeigen denselben, bereits abgenommenen Satz wie
/// `ResetBlockedStartBanner`.
@Suite struct ActivityQuiesceErrorTextHostedTests {
    @MainActor
    @Test func importFlowControllerShowsTheResetSentenceInsteadOfAForeignDomain() {
        let message = ImportFlowController.errorMessage(for: ActivityQuiesced(reason: .resetInProgress))
        #expect(message == ActivityQuiesceReasonText.string(for: .resetInProgress))
        #expect(!message.contains(UserFacingErrorText.foreignDomainToken))
    }

    @Test func sourceFormLogicShowsTheResetSentenceInsteadOfAForeignDomain() {
        let message = SourceFormLogic.errorDescription(for: ActivityQuiesced(reason: .resetIncomplete))
        #expect(message == ActivityQuiesceReasonText.string(for: .resetIncomplete))
        #expect(!message.contains(UserFacingErrorText.foreignDomainToken))
    }
}
