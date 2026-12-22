import Foundation
import SwiftData
import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVPresenceCloud
import IPTVSync

/// Ort des Reset-Markers und des Signal-Cursors. Die Datei-URLs sind nur auf iOS gesetzt.
///
/// **Marker und Cursor werden an EINER Stelle aufgebaut** (B-743).
/// Beide müssen jeden Reset überleben, beide liegen im selben Verzeichnis bzw.
/// Schlüsselbund-Service, und beide gehören auf iOS in die geschützten Pfade des Datei-Löschers.
/// Sie getrennt zu komponieren hieße, dass eines von beiden vergessen werden kann — und ein
/// vergessener Cursor lässt einen ferngesteuerten Reset bei jedem Start wiederkehren.
struct AppResetMarkerLocation {
    let store: any AppResetStateStoring
    let cursorStore: any ResetSignalCursorStoring
    let protectedFileURL: URL?
    /// Die Cursor-Datei — auf iOS die **zweite** geschützte Datei neben dem Marker.
    let protectedCursorFileURL: URL?
}

enum AppResetMarkerLookup {
    case ready(AppResetMarkerLocation)
    case identityUnavailable
    case locationUnavailable
}

/// Kann die Engine nicht komponiert werden (fehlende Bundle-ID, Downloads-Wurzel enthält den
/// Marker), ist das dieselbe Klasse Fehler wie ein unlesbarer Marker: kein Wiederholen, nur
/// Aufgeben — es gibt nichts Auswertbares.
enum AppResetCompositionError: Error {
    case missingBundleIdentifier
    case missingMarkerFileURL
}

/// Einziger Besitzer der Reset-Engine (B-728, Plan 3.3). `@MainActor @Observable`, gehalten als
/// `@State` auf `AppEntryView` — überlebt also Splash/Onboarding UND den kompletten
/// Bootstrap-Baum, den er selbst erst nach Freigabe entstehen lässt (Plan 3.4).
///
/// Baut die Engine JE LAUF FRISCH mit dem dann aktuellen Teilnehmerstand, aber immer mit
/// `AppResetRunLock.shared` und demselben Marker-Store — der Riegel serialisiert,
/// es laufen nie zwei Läufe gleichzeitig. Prozess-Singletons sind immer Teilnehmer; der
/// Import-Controller nur, wenn der Bootstrap lebt. Hintergrund-Sitzungen werden vor `run()`
/// angehalten, nachdem der Download-Koordinator abgebrochen wurde.
@MainActor
@Observable
final class AppResetController {
    /// Bewusst ohne `private(set)`: Die Fernreset-Wege liegen seit B-743 in
    /// `AppResetController+Remote.swift` (Auslagerung wegen der Dateilänge) und setzen die Phase
    /// mit. Das Ziel ist ein App-Target, es gibt also keine Aufrufer außerhalb des Moduls.
    var phase: AppResetPhase = .checkingMarker
    /// Wechselt nach jedem erfolgreichen Abschluss — `AppEntryView` hängt `.id(resetGeneration)`
    /// an den Bootstrap-Baum, damit er komplett neu aufgebaut wird (Plan 3.4 Erfolgspfad).
    /// Ohne `private(set)`: Der Abschluss liegt seit B-743 in `AppResetController+Finish.swift`
    /// (Auslagerung wegen der Dateilänge) und zählt sie dort hoch.
    var resetGeneration = 0
    /// Für die Fortschrittsanzeige (Plan 3.5: „Fortschritt aus `AppResetPlan.steps` gegen
    /// `lastCompletedStep`"). Die öffentliche Engine-API bietet keinen Fortschritts-Callback —
    /// ein periodischer `status()`-Read (reiner Dateilese-Versuch) während eines laufenden
    /// Aufrufs füllt das.
    var lastCompletedStep: AppResetStep?
    /// **B-743:** Wofür der gerade laufende Reset läuft. Die Fortschrittsanzeige braucht ihn,
    /// weil der Aufräum-Weg eine andere Schrittfolge hat als der eigene Lauf — ohne den Scope
    /// beschriftete sie die Schritte eines Ablaufs, der gar nicht läuft.
    var activeScope: AppResetScope?
    /// Für `confirmRemoteReset()` gehalten — die Karte hat keinen eigenen Zugriff darauf.
    var remotePiPHolder: PiPPlaybackHolder?

    private var markerLocation: AppResetMarkerLocation?
    var currentEngine: AppResetEngine?
    /// Wie die Teilnehmerliste für einen erneuten Lauf (Wiederholen) gebaut wird.
    var participantsProvider: () -> [any AppResetQuiesceParticipating] = {
        AppResetController.makeParticipants(importFlowController: nil)
    }
    /// `true`, solange der letzte Anlauf aus den Einstellungen kam — „Wiederholen"
    /// nach einer nicht lesbaren Kennung darf dann nicht den Start-Peek fahren
    /// (der ohne Zettel sofort freigäbe und die Bestätigung vergäße).
    var retryAsSettingsStart = false
    weak var importFlowForRefusal: ImportFlowController?
    /// B-886: Wie oft der Reset in diesem Prozess schon an der Datenbank gescheitert ist. Die
    /// erste Karte zählt nicht als gescheitertes Wiederholen; ab der zweiten bietet sie das
    /// Notlöschen an. Bewusst nicht persistiert (wie B-871): Ein Neustart beginnt mit
    /// „Wiederholen", weil ein vorübergehender Ladefehler dann oft schon weg ist.
    var storeUnavailableCount = 0

    // MARK: - Start (Plan 3.4)

    /// Erster Schritt nach dem App-Start, VOR jeder anderen Arbeit (`AppEntryView`). Prüft den
    /// Marker nur per Peek — kein Container, keine Engine —, damit der Normalstart
    /// (kein Marker) sich nicht messbar verzögert.
    func checkMarkerAtStart() async {
        switch resolveMarkerLocation() {
        case .locationUnavailable:
            phase = .unreadableMarker
            return
        case .identityUnavailable:
            retryAsSettingsStart = false
            phase = AppResetPhase.afterIdentityUnavailable(peek: appResetProductionPeek())
            return
        case .ready(let location):
            let peek: AppResetPersistedState
            do {
                peek = try location.store.load()
            } catch {
                phase = .unreadableMarker
                return
            }
            // B-886: Ein angefangenes Notlöschen wird fortgesetzt, ohne die Datenbank zu öffnen —
            // die Engine weist einen solchen Zettel ohnehin ab.
            if let policy = peek.emergencyWipe {
                await runEmergencyWipe(location: location, policy: policy)
                return
            }
            guard peek.isRunning else {
                phase = .released
                return
            }
            participantsProvider = { Self.makeParticipants(importFlowController: nil) }
            retryAsSettingsStart = false
            phase = .resuming
            await attemptEngineCall(
                location: location, participants: participantsProvider()
            ) { try await $0.resumeIfNeeded() }
        }
    }

    // MARK: - Aus den Einstellungen (Plan 3.3/3.5)

    /// Stufe 2 wurde bestätigt. Beendet zuerst eine aktive PiP-Sitzung (Plan 3.8). Die
    /// Hintergrund-Download-Sitzungen hält `attemptEngineCall` an — NACHDEM der
    /// Download-Koordinator abgebrochen wurde, BEVOR `run()` Dateien löscht.
    /// **B-743/B-803:** `broadcastWipesDeviceState` ist die Stellung des Schalters „Andere Geräte
    /// vollständig zurücksetzen". Er erscheint nur nach der ausdrücklichen Cloud-Auswahl, beginnt
    /// aus und merkt sich nichts. Seine Stellung reist mit der Nachricht und entscheidet dort über
    /// die Stärke der Wirkung.
    ///
    /// **B-906 PR A, Prüfung an der Schreibstelle:** Der Pflichtparameter `authorization` (kein
    /// Vorgabewert) trägt die Berechtigung für `.appReset`; ohne sie beginnt nichts, bevor der erste
    /// Zustand geändert wird, und der Rückgabewert ist `false`. Die Sondereinstiegsberechtigung
    /// „PIN vergessen?" gilt nur für ein rein lokales Löschen: Verlangt der Aufruf Cloud-Löschung
    /// oder Fernreset, lehnt die Schreibstelle ab, gleichgültig, was die Ansicht vorgab.
    /// - Returns: `false`, wenn die Berechtigung den Start verweigert hat (nichts wurde geändert).
    @discardableResult
    func startFromSettings(
        authorization: ParentalSensitiveAuthorization,
        pipHolder: PiPPlaybackHolder,
        importFlowController: ImportFlowController,
        deleteCloudData: Bool,
        broadcastWipesDeviceState: Bool
    ) async -> Bool {
        guard authorization.permits(.appReset) else { return false }
        if authorization.isForgottenPINLocalReset, deleteCloudData || broadcastWipesDeviceState {
            return false
        }
        pipHolder.finalizeForReset()
        retryAsSettingsStart = true
        importFlowForRefusal = importFlowController
        participantsProvider = { [weak importFlowController] in
            Self.makeParticipants(importFlowController: importFlowController)
        }
        // Scope sofort halten — auch wenn Marker oder Kennung noch scheitern. „Wiederholen"
        // baut eine neue Engine; ohne diesen Stand würde sie die Altfolge mit Cloud-Löschung
        // fahren (B-803).
        activeScope = AppResetSettingsChoice(
            deletesCloudData: deleteCloudData,
            wipesOtherDevices: broadcastWipesDeviceState
        ).scope
        switch resolveMarkerLocation() {
        case .locationUnavailable:
            phase = .unreadableMarker
        case .identityUnavailable:
            phase = .identityUnavailable
        case .ready(let location):
            phase = .running
            await attemptEngineCall(
                location: location, participants: participantsProvider()
            ) { [scope = activeScope] engine in
                try await engine.run(scope: scope)
                return true
            }
        }
        return true
    }

    /// „Wiederholen" auf der Fehlerkarte — egal ob der fehlgeschlagene Lauf beim Start fortgesetzt
    /// oder aus den Einstellungen gestartet wurde (dieselbe Karte für beide, Plan 3.5).
    func retry() async {
        // B-886: Die Karte „Datenbank startet nicht" und ein gescheitertes Notlöschen haben eigene
        // Wiederholungswege.
        if await retryEmergencyRoutes() { return }
        if phase == .identityUnavailable, !retryAsSettingsStart {
            await checkMarkerAtStart()
            return
        }
        switch resolveMarkerLocation() {
        case .locationUnavailable:
            phase = .unreadableMarker
        case .identityUnavailable:
            phase = .identityUnavailable
        case .ready(let location):
            phase = .running
            await attemptEngineCall(
                location: location, participants: participantsProvider()
            ) { [scope = activeScope] engine in
                try await engine.run(scope: scope)
                return true
            }
        }
    }

    /// „Aufgeben" — der einzige Ausstieg aus einem steckengebliebenen Reset (Plan §9).
    /// Ohne Engine wird sie für diesen einen Aufruf gebaut. Scheitert das, bleibt die
    /// Phase fail-closed — kein stilles Freigeben bei liegendem Marker.
    func abandon() async {
        if phase == .identityUnavailable {
            return
        }
        if let engine = currentEngine {
            await performAbandon(engine)
            return
        }
        switch resolveMarkerLocation() {
        case .identityUnavailable:
            phase = .identityUnavailable
        case .locationUnavailable:
            phase = .unreadableMarker
        case .ready(let location):
            let container: ModelContainer
            do {
                container = try await ModelContainerBootstrap.shared.load()
            } catch {
                // B-886: Auch Aufgeben braucht die Datenbank. Startet sie nicht, ist das die
                // Lage „Datenbank fehlt", nicht erneut „Zettel unlesbar" — sonst bliebe es eine
                // Sackgasse.
                phase = storeUnavailablePhase(location: location)
                return
            }
            do {
                let engine = try buildEngine(
                    location: location, container: container, participants: []
                )
                currentEngine = engine
                await performAbandon(engine)
            } catch {
                phase = .unreadableMarker
            }
        }
    }

    // MARK: - Komposition

    func resolveMarkerLocation() -> AppResetMarkerLookup {
        if let markerLocation { return .ready(markerLocation) }
        let lookup = makeAppResetMarkerLocation()
        if case .ready(let location) = lookup { markerLocation = location }
        return lookup
    }

    /// Die Wurzeln, die auch der Aufräum-Weg räumt: der Poster-Cache (B-817 — Bilder einer per
    /// Fernlöschung entfernten Quelle blieben sonst auf dem Gerät), der Plakat-Kopf und der
    /// gespeicherte Trend-Abgleich (B-826 — Kennungen aus dem Katalog einer Quelle).
    /// Downloads- und Trendlisten-Wurzel gehören ausdrücklich nicht dazu.
    static func catalogResetRoots() -> [URL] {
        [PosterDiskStore.productionCacheDirectory()]
            + ((try? CatalogHeroFileStore.productionDirectoryURL()).map { [$0] } ?? [])
            + ((try? TrendingMatchFileStore.productionDirectoryURL()).map { [$0] } ?? [])
    }

    func buildEngine(
        location: AppResetMarkerLocation, container: ModelContainer,
        participants: [any AppResetQuiesceParticipating],
        files: (any AppResetFileCleaning)? = nil,
        keychain: (any AppResetKeychainCleaning)? = nil,
        userDefaults: (any AppResetUserDefaultsCleaning)? = nil,
        parentalControl: (any AppResetParentalControlCleaning)? = nil,
        epgAddressStore: (any EPGAddressStoring)? = nil
    ) throws -> AppResetEngine {
        guard let bundleID = Bundle.main.bundleIdentifier else {
            throw AppResetCompositionError.missingBundleIdentifier
        }
        return AppResetEngine(
            stateStore: location.store,
            container: container,
            files: try files ?? makeResetFileCleaner(location: location),
            // B-743: Die Ausnahme des Aufräum-Wegs gehört hierher, nicht in die Engine —
            // `LegacyTMDBKeychain` liegt in `IPTVMetadata`, das selbst `IPTVSync` importiert.
            // Der volle Lauf bleibt unberührt und räumt weiter service-weit.
            keychain: keychain ?? Self.makeKeychainReset(),
            userDefaults: userDefaults ?? PersistentDomainReset(defaults: .standard, domainName: bundleID),
            participants: participants,
            cursorStore: location.cursorStore,
            // B-860: Der eigene Cloud-Lauf löscht die Zone `Presence` (Schritt `.deletePresenceZone`).
            presenceZone: PresenceService.shared.zoneCleaner(),
            // B-876: Der eigene Lauf (lokal wie Cloud) löscht den ganzen Jugendschutz-Dienst;
            // ferngesteuerte Pläne enthalten den Schritt nicht.
            parentalControl: parentalControl ?? LiveParentalControlReset(),
            // B-905 PR 5c (R3-2a): Vor dem Löschen der lokalen Konten klärt der lokale Reset die EPG-Anlegevermerke.
            // Scheitert das, hält der Schritt wiederholbar an — unabhängig vom Freigabeschalter.
            epgRecovery: EPGResetRecovery(
                container: container,
                addressStore: epgAddressStore ?? EPGAddressStore.live()
            )
        )
    }

    /// Der Schlüsselbund-Port für Engine und Notlöschen (B-886: eine Stelle, damit beide
    /// dieselben Ausnahmen kennen).
    static func makeKeychainReset() -> LiveKeychainReset {
        LiveKeychainReset(
            // B-860: Gerätekennung, Präsenz-Schlüssel und letzte Revision gehören zur
            // Installation, nicht zu den Quellen — der ferngesteuerte Aufräum-Reset erhält
            // „allgemeine Einstellungen“ und darf sie nicht über `deleteOrphanedKeychain` löschen.
            // Die drei anderen Wege (voll, lokal, gescopt-voll) löschen sie weiterhin mit.
            // B-902 (PR 3, Plan 6.2): Der TMDB-Schlüssel ist wie diese ein Gerätezustand und kein
            // Quellenbestand — der Aufräum-Weg erhält ihn, die vollen Wege löschen ihn mit.
            // B-909 (PR 2): Der persönliche MDBList-Schlüssel des Nutzers ist ebenfalls Gerätezustand
            // und kein Quellenbestand. Ohne diesen Eintrag löschte das quellenbezogene Aufräumen ihn —
            // auf iPhone/iPad samt iCloud-Kopie, also auch auf den anderen Geräten des Nutzers.
            preservedAccounts: PresenceIdentityAccount.all
                .union([
                    LegacyTMDBKeychain.credentialRef.uuidString,
                    TMDBKeyConfiguration.vendedKeyRef.uuidString,
                    MDBListKeyConfiguration.keyRef.uuidString
                ])
        )
    }

    /// Der Datei-Löscher mit allen Reset-Wurzeln — **dieselben** für Engine und Notlöschen
    /// (B-886), Marker und Cursor geschützt.
    func makeResetFileCleaner(location: AppResetMarkerLocation) throws -> DirectoryTreeReset {
        // Poster-Cache, dauerhafter Plakat-Kopf (`CatalogHero/`) und Beliebt-Abgleich
        // (`TrendingMatches/`) zeigen Katalog-Inhalte der Quellen und gehören deshalb auch zum Aufräum-Weg: `catalogRoots` ist eine Teilmenge
        // von `roots`.
        let catalogRoots = Self.catalogResetRoots()
        var roots = catalogRoots
        // B-769: MetricKit-Diagnoseberichte. `try?` wie beim Marker selbst — ist Application
        // Support nicht auflösbar, existiert die Ablage ohnehin nicht, dann gibt es hier
        // nichts zu registrieren. Unconditional (nicht `#if os(iOS)`): Auf tvOS bleibt der
        // Ordner leer/nicht vorhanden, `DirectoryTreeReset` überspringt fehlende Wurzeln
        // bereits (`guard fileExists`).
        if let diagnosticsRoot = try? DiagnosticReportStore.productionDirectoryURL() {
            roots.append(diagnosticsRoot)
        }
        // B-780 PR 3, B-902 PR 6: der Ordner der Trendliste (`TrendingList/trending-tmdb-v1.json`). Nur in
        // `roots`, NICHT in `catalogRoots` — der volle Reset löscht ihn, die Aufräum-Variante lässt ihn
        // stehen (Metadaten sind weder Quelle noch Einstellung, und die Datei erneuert sich ohnehin
        // nach spätestens einer Woche). Der Abgleich je Quelle (`TrendingMatches/`) steht dagegen in
        // `catalogRoots`. Der Stempel des Abrufbudgets überlebt den quellenbezogenen Reset
        // (`SourceScopedDefaultsReset.preservedKeys`).
        if let trendingListRoot = try? TrendingListFileStore.productionDirectoryURL() {
            roots.append(trendingListRoot)
        }
        #if os(iOS)
        roots.append(DownloadService.downloadsRoot)
        #endif
        return try makeAppResetFileCleaner(
            roots: roots, catalogRoots: catalogRoots, location: location
        )
    }

    /// Baut Container + Engine, hält sie für Fehlerkarte/Wiederholen/Aufgeben fest, ruft den
    /// übergebenen Engine-Vorgang und leitet danach die Phase ab. `true` vom Aufruf heißt
    /// „Reset ist fertig"; `false` (nur `resumeIfNeeded`) heißt Freigabe ohne Erfolgskarte.
    private func performAbandon(_ engine: AppResetEngine) async {
        // B-743: Den Scope VOR dem Aufgeben lesen — danach ist der Marker nicht mehr laufend,
        // und nach einem Neustart wäre `activeScope` ohnehin leer. Der persistierte Stand ist
        // die einzige verlässliche Quelle dafür, wessen Lauf hier aufgegeben wird.
        let scope = (try? await engine.status().scope) ?? activeScope
        do {
            try await engine.abandon()
            clearRefusals()
            // Ein aufgegebener FERNlauf führt ins Onboarding, nicht zurück in die alte App
            // (Entscheid 12).
            switch AppResetPhase.afterSuccessfulAbandon(scope: scope) {
            case .phase(let neuePhase):
                phase = neuePhase
            case .finishIntoOnboarding:
                finishIntoOnboarding()
            }
        } catch let error as AppResetError {
            switch error {
            case .unreadableMarkerAbandoned:
                // Zettel ist weg, Sperre offen, Bestand unklar — das ist ein
                // erfolgreicher Ausgang, kein steckengebliebener Reset.
                clearRefusals()
                phase = .released
            default:
                phase = await refreshPhase(engine: engine, thrown: error)
            }
        } catch {
            // Wie oben: `abandon()` wandelt laut eigenem Vertrag ebenfalls jeden Fehler in ein
            // `AppResetError` — dieser Zweig ist kein realer Pfad.
            phase = await refreshPhase(engine: engine, thrown: Self.unexpectedNonResetError)
        }
    }

    /// Neutraler Platzhalter für die beiden oben genannten, laut Engine-Vertrag unerreichbaren
    /// Catch-Zweige. `AppResetError.wrap`/`.sanitizedIdentity` bleiben `internal` in `IPTVSync` —
    /// dieser Controller braucht sie nicht: Ein Fehler, der hier ankäme, hätte ohnehin keine
    /// engine-seitige Klassifizierung mehr, die sich sinnvoll nachbilden ließe.
    static let unexpectedNonResetError = AppResetError.stepFailed(step: .sweep)

    func clearRefusals() {
        SourceSwitchCoordinator.shared.clearStartRefusal()
        importFlowForRefusal?.clearStartRefusal()
    }

    /// Liest den Stand alle 250 ms, solange der Aufrufer nicht abbricht — reiner Dateilese-
    /// Versuch, kostet also nichts Nennenswertes. Endet automatisch mit `attemptEngineCall`.
    func pollProgress(engine: AppResetEngine) async {
        while !Task.isCancelled {
            if let state = try? await engine.status() {
                lastCompletedStep = state.lastCompletedStep
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Liest den Stand frisch und leitet die Phase daraus ab — nach JEDEM Engine-Aufruf, der
    /// nicht selbst schon einen Erfolg bedeutet (Fehlschlag von `run()`/`resumeIfNeeded()`, jeder
    /// Ausgang von `abandon()`). `isRunning == true` heißt weiterhin „braucht eine Entscheidung"
    /// (Wiederholen/Aufgeben) — sowohl bei einem gescheiterten Schritt als auch bei
    /// `markerClearFailed` (Marker bleibt formal laufend, siehe `AppResetEngine`-Doku).
    ///
    /// **Fail-closed-Invariante (B-738).** `thrown` ist der Fehler, der den Engine-Aufruf hat
    /// scheitern lassen. Läuft der frisch gelesene Marker NICHT (mehr) — etwa weil schon das
    /// Anlegen des Markers scheiterte und nie einer geschrieben wurde —, darf das NICHT als
    /// `.released` gelesen werden: Der Aufruf ist geworfen, also ist der Reset nicht fertig,
    /// unabhängig davon, was der Marker gerade sagt. `AppResetPhase.afterFailedEngineCall`
    /// trägt genau diese Ableitung.
    func refreshPhase(engine: AppResetEngine, thrown: AppResetError) async -> AppResetPhase {
        do {
            let state = try await engine.status()
            return AppResetPhase.afterFailedEngineCall(state: state, thrown: thrown)
        } catch {
            return .unreadableMarker
        }
    }
}

extension AppResetController {
    /// Prozess-Singletons immer; Import nur, wenn der Bootstrap eine Instanz hat;
    /// Download-Koordinator nur, wenn der Dienst schon gebaut ist (auch nach einem
    /// Hintergrund-Relaunch, der vor dem Reset ohne Zettel anlief — mit Zettel verweigert das
    /// Reset-Tor des Dienstes den Aufbau, B-897).
    static func makeParticipants(
        importFlowController: ImportFlowController?
    ) -> [any AppResetQuiesceParticipating] {
        var participants: [any AppResetQuiesceParticipating] = [
            SeriesDirectoryHealCoordinator.shared, SourceSwitchCoordinator.shared,
            PosterDiskStoreResetBarrier(),
            // B-907 PR 6: Widerruft laufende/wartende IntroDB-Download-Vorab-Abrufe beim Reset-Start.
            SegmentDownloadPrefetchResetBarrier(),
            // B-860: Der Geräteabgleich ist Prozess-Singleton und hört vor dem Reset auf zu schreiben.
            PresenceService.shared
        ]
        if let importFlowController { participants.append(importFlowController) }
        if let heroStore = CatalogHeroStore.registered { participants.append(heroStore) }
        if let trendingStore = TrendingRailStore.registered { participants.append(trendingStore) }
        #if os(iOS)
        if let coordinator = DownloadService.shared.coordinator {
            participants.append(coordinator)
        }
        #endif
        return participants
    }

    /// Erst den Koordinator, dann die System-Sitzungen — sonst legt der Koordinator
    /// abgebrochene Transfers neu an, bevor `run()` Dateien löscht.
    static func quiesceDownloadsIfPresent() async {
        // B-907 PR 6: Auch Notlöschen und gescheiterte Resets (bei denen `AppBootstrapView`
        // gemountet bleibt) widerrufen offene und wartende Download-Vorab-Abrufe sofort vor dem Download-Abbruch.
        SegmentDownloadPrefetchResetBridge.registered?.revokeAll()
        #if os(iOS)
        if let coordinator = DownloadService.shared.coordinator {
            await coordinator.cancelInFlightWork()
        }
        await DownloadService.shared.cancelAllBackgroundTransfers()
        // B-744: Die Playlist-Sitzung ist eine eigene Hintergrund-Sitzung und wird von den
        // Download-Pools nicht miterfasst. Der laufende Import wird zwar über den
        // `importFlowController` als Teilnehmer abgebrochen — ein Systemauftrag ohne lebenden
        // Aufrufer (Prozess war zwischendurch weg) bliebe davon aber unberührt und lieferte nach
        // dem Zurücksetzen eine Playlist zu einer Quelle, die es nicht mehr gibt.
        await PlaylistTransferService.shared.cancelAll()
        #endif
    }
}
