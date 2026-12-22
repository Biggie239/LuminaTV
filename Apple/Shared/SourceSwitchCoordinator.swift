import Foundation
import Observation
import SwiftData
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync

/// Ein Prozess-koordinierter, atomarer Quellenwechsel. `UserDefaults` wird erst geschrieben,
/// nachdem Kategorien, Home-Snapshot und dessen erste sichtbare Bildfläche bereit sind (B-710).
@MainActor @Observable
final class SourceSwitchCoordinator {
    static let shared = SourceSwitchCoordinator()
    private(set) var state = SourceSwitchState()
    private(set) var targetDisplayName: String?
    private(set) var errorMessage: String?
    /// Warum `request`/`retry` den Wechsel nicht begonnen hat. PR 3 liest das.
    private(set) var lastStartRefusal: ActivityQuiesced?
    private(set) var completionGeneration = 0
    private(set) var preparationGeneration = 0
    private(set) var windowProfileGeneration = 0
    private(set) var importActivityGeneration = 0
    private(set) var routeToSourcesGeneration = 0
    /// Spiegel der Zustandsmaschine: Wechselstart und Import-Abschluss mit Quellwechsel.
    var homeRevealGeneration: Int { state.homeRevealGeneration }
    /// Prüfungen in `SourceSwitchPreparation.swift`; Member deshalb intern (SE-0169).
    var previousSourceExists = true
    var categorySnapshots: [UUID: PreparedSourceCategories] = [:]
    @ObservationIgnored var categoryGenerations: [UUID: Int] = [:]
    @ObservationIgnored var pendingHomeArtwork: [UUID: Set<SourceSwitchArtworkRequest>] = [:]
    @ObservationIgnored var modelContainer: ModelContainer?
    /// B-876: die aktuelle Lese-Epoche (Sperrstand plus Katalog-Zähler) für Kategorielisten. Die
    /// App-Wurzel setzt sie auf das Modell; **bis dahin gilt „alles gesperrt"** (fail-closed) — eine
    /// ohne Sperrstand vorbereitete Liste wäre sonst ein Umweg um die Sperre.
    @ObservationIgnored var lockEpochProvider: @MainActor () -> ContentLockEpoch = {
        ContentLockEpoch(scope: ContentLockScope(snapshot: .lockEverything), catalog: 0)
    }
    @ObservationIgnored var operationID = UUID()
    @ObservationIgnored var preparationTask: Task<Void, Never>?
    @ObservationIgnored var imageTask: Task<Void, Never>?
    /// **Besitzer der Bild-Vorwärmung.** Nach Fristablauf kehrt die Bildstufe zurück, während
    /// diese Aufgabe noch läuft (B-710). Sie gehört deshalb dem Koordinator: Jeder neue Vorgang
    /// und jeder Abbruch räumt sie ab, damit kein herrenloser Nachlauf entsteht. Sie füllt
    /// ausschließlich den Bildspeicher und rührt weder Zustandsmaschine noch Commit an.
    @ObservationIgnored var imagePrefetchTask: Task<Void, Never>?
    @ObservationIgnored var restoreTimeoutTask: Task<Void, Never>?
    /// **Die laufende Übergabe-Messung** (B-788 PR 2) — `nil`, wenn gerade keine läuft.
    /// Ausdrücklich von der Beobachtung ausgenommen: Sie ist Diagnose, kein Anzeigezustand, und
    /// darf keinen einzigen Neuaufbau der Oberfläche auslösen.
    @ObservationIgnored var handoverTiming: SourceSwitchTimingRecorder?
    @ObservationIgnored var targetSnapshot: SourceSnapshot?
    @ObservationIgnored let windowRegistry = SourceSwitchWindowRegistry()
    @ObservationIgnored private var importRegistry = SourceSwitchActivityRegistry()
    @ObservationIgnored var sceneReadinessRegistry = SourceSwitchSceneReadinessRegistry()
    @ObservationIgnored var suppressesUnpreparedFallback = false
    @ObservationIgnored private var deferredTargetID: UUID?
    /// Die Quelle, für die gerade „Jetzt aktualisieren?" ansteht, und **einzige** Wahrheit über
    /// den Dialog — abgeleitet, nie gespiegelt, sonst erreichen die Rücknahmen unten den offenen
    /// Dialog nicht. Seit B-720 für eine leere Quelle, seit dem Umbau der Automatik (B-773/B-774)
    /// auch für eine zu alte: Beide Fälle stellen dieselbe Frage.
    var pendingRefreshOffer: SourceSnapshot?
    /// Für welche Quelle die Startseite in diesem Prozess zuletzt fertig aufgebaut gemeldet hat.
    /// Der Start-/Vordergrund-Auslöser fragt erst, wenn das die aktive Quelle ist
    /// (`AppRootView+AutoRefresh.swift`) — vorher stünde die Frage über einer leeren Fläche.
    private(set) var preparedHomeSourceID: UUID?
    /// Ob gerade überhaupt gefragt werden darf: `false`, solange Startbild, Onboarding oder
    /// Reset-Vollbild den Baum sperren (`EmptySourceRefreshDialog.swift` meldet das). Kein
    /// Anzeigezustand — gelesen wird nur an der Mutationsgrenze `applyAutomaticRefreshEvaluation`.
    @ObservationIgnored private(set) var isRefreshOfferPresentable = false
    private init() {}

    /// Meldet, ob der Baum bedienbar ist. Ein Angebot überlebt keine Sperre: Erscheint ein
    /// Reset-Vollbild über dem offenen Dialog, wird es zurückgenommen statt aufgehoben — nach
    /// einem Zurücksetzen gäbe es die angebotene Quelle womöglich nicht mehr.
    func setRefreshOfferPresentable(_ isPresentable: Bool) {
        isRefreshOfferPresentable = isPresentable
        if !isPresentable { dismissRefreshOffer() }
    }

    /// **B-906 PR A:** `authorization` ist Pflicht (kein Vorgabewert) und gilt nur für
    /// `.sourceManagement`. Nutzer-Wechsel tragen die Berechtigung des offenen Tors; der Abgleich und
    /// der verschobene Wechsel nach einem Import laufen als `.system` (Folge einer bereits
    /// freigegebenen Aktion oder eines Abgleichs, nie ein neues Ziel). Die Prüfung steht vor jeder
    /// Änderung, auch vor dem Merken eines verschobenen Ziels.
    func request(
        authorization: ParentalSensitiveAuthorization,
        target: SourceSnapshot,
        committedSourceID: UUID?,
        container: ModelContainer
    ) {
        guard authorization.permits(.sourceManagement) else { return }
        guard !recordResetRefusal() else { return }
        guard !importRegistry.hasActiveScene else {
            deferredTargetID = target.id
            modelContainer = container
            return
        }
        deferredTargetID = nil
        dismissRefreshOffer()
        guard target.id != effectiveSourceID(committedSourceID: committedSourceID) else { return }
        cancelPreparationWork()
        PosterImagePreheater.shared.clearRememberedFailures()
        ChannelLogoStore.shared.clearRememberedFailures()
        operationID = UUID()
        suppressesUnpreparedFallback = false
        preparationGeneration += 1
        sceneReadinessRegistry.begin(generation: preparationGeneration)
        state.begin(from: committedSourceID, to: target.id)
        targetDisplayName = target.displayName
        errorMessage = nil
        previousSourceExists = true
        modelContainer = container
        targetSnapshot = target
        categorySnapshots.removeAll()
        categoryGenerations.removeAll()
        pendingHomeArtwork.removeAll()
        startCategoryPreparation(operationID: operationID, target: target)
    }

    func homeDidPrepare(
        sceneID: UUID,
        generation: Int,
        sourceID: UUID,
        artwork: Set<SourceSwitchArtworkRequest>
    ) {
        // Nur bei Änderung schreiben: Die Meldung kommt nach jedem Neuaufbau der Reihen, und jeder
        // Schreibzugriff weckte sonst die Beobachter.
        if preparedHomeSourceID != sourceID { preparedHomeSourceID = sourceID }
        // B-788: Die Startseite steht. Das beendet die `nachImport`-Klammer — und **nur** sie:
        // Der Wechselweg endet an seinem eigenen Abschluss, weil er danach noch auf Bilder wartet.
        // Diese Meldung kommt nach JEDEM Neuaufbau der Reihen; der Zähler nimmt nur den ersten an,
        // und die Quellenprüfung verhindert, dass ein Aufbau für eine andere Quelle sie beendet.
        if let laufende = handoverTiming, laufende.kind == .nachImport, laufende.belongs(to: sourceID) {
            laufende.report(outcome: .fertig)
            handoverTiming = nil
        }
        if isPreparing, sourceID == state.targetSourceID {
            let didPublish = sceneReadinessRegistry.publish(
                sceneID: sceneID, generation: generation
            )
            guard didPublish else { return }
            pendingHomeArtwork[sceneID] = artwork
            startImagePreparationIfPossible(operationID: operationID)
            return
        }
        // Nach einem Fehlschlag zählt nur noch, dass die bisherige Startseite wieder steht.
        // Bilder werden dafür nicht erneut vorgeladen; sie stammen aus dem laufenden Cache.
        guard isRestorable, sourceID == state.previousSourceID else { return }
        guard sceneReadinessRegistry.publish(sceneID: sceneID, generation: generation) else {
            return
        }
        finishReturnIfReady()
    }

    func retry() {
        guard !recordResetRefusal() else { return }
        guard let targetID = state.targetSourceID,
              let target = targetSnapshot,
              let container = modelContainer,
              state.phase == .failed else { return }
        state.retry()
        errorMessage = nil
        PosterImagePreheater.shared.clearRememberedFailures()
        ChannelLogoStore.shared.clearRememberedFailures()
        operationID = UUID()
        preparationGeneration += 1
        sceneReadinessRegistry.begin(generation: preparationGeneration)
        categorySnapshots[targetID] = nil
        pendingHomeArtwork.removeAll()
        modelContainer = container
        startCategoryPreparation(operationID: operationID, target: target)
    }

    /// Overlay erst schließen, wenn die bisherige Startseite wieder steht.
    func returnToPreviousSource() {
        cancelPreparationWork()
        guard previousSourceExists, state.previousSourceID != nil,
              !sceneReadinessRegistry.isReady, state.beginRestore() else {
            finishReturn()
            return
        }
        startRestoreTimeout()
    }

    /// Gelöschte aktive Quelle: vorbereiteter Wechsel. Erste Quelle nach leerer Installation nicht.
    func reconcile(
        storedRawID: String,
        sources: [SourceSnapshot],
        container: ModelContainer
    ) {
        guard !importRegistry.hasActiveScene else { return }
        guard !isPresented else {
            reconcilePresentedSwitch(sources: sources)
            return
        }
        let storedID = UUID(uuidString: storedRawID)
        guard !suppressesUnpreparedFallback || sources.isEmpty else { return }
        let resolvedID = ActiveSourceResolver.resolve(storedID: storedID, among: sources)
        guard storedID != resolvedID else { return }
        guard let resolvedID,
              let target = sources.first(where: { $0.id == resolvedID }) else {
            ActiveSourceStore.setStoredID(nil)
            suppressesUnpreparedFallback = false
            // B-730: Ohne Quelle bliebe eine offene Detailseite sichtbar und bedienbar, mit
            // leerer App dahinter. `reset` allein genügt nicht — es rührt die Generation
            // nicht an, an der die Stack-Identität hängt.
            state.revealHomeRoot()
            state.reset(committedSourceID: nil)
            return
        }
        if storedRawID.isEmpty {
            commitAfterImport(authorization: .system(.firstSourceReconciliation), sourceID: target.id)
        } else {
            request(
                authorization: .system(.activeSourceReconciliation),
                target: target, committedSourceID: storedID, container: container
            )
            previousSourceExists = false
        }
    }

    /// Einziger Weg in den Fehlerzustand — und damit der einzige Ort, der ein schon geschriebenes Ziel zurücknimmt. Aufrufer setzen vorher `previousSourceExists`.
    func fail(_ message: String) {
        guard state.phase != .restoringPrevious else { return }
        // B-788: VOR dem Abräumen melden. Der Abräumweg darunter kennt seinen Anlass nicht und
        // würde `abgebrochen` schreiben; weil der Zähler nur den ersten Abschluss annimmt,
        // gewinnt hier der spezifischere Ausgang, ohne dass der gemeinsame Weg eine
        // Fallunterscheidung braucht.
        handoverTiming?.report(outcome: .fehlgeschlagen)
        cancelPreparationWork()
        errorMessage = message
        if let persisted = state.fail(previousExists: previousSourceExists) {
            ActiveSourceStore.setStoredID(UUID(uuidString: persisted))
        }
        guard state.phase == .failed else { return }
        preparationGeneration += 1
        sceneReadinessRegistry.begin(generation: preparationGeneration)
    }

    // Schreibzugriff auf Zustandsmaschine, Abschlusszähler und Zielfelder bleibt in dieser Datei;
    // die ausgelagerten Stufen gehen über diese drei Durchreichen, statt die Setter zu öffnen.

    func completeStage(_ stage: SourceSwitchState.Stage) throws {
        _ = try state.complete(stage)
    }

    func recordCompletion() {
        completionGeneration += 1
        // B-788: Hier steht die neue Startseite. Die 600 ms, die das Vollbild danach noch liegen
        // bleibt (`startImagePreparationIfPossible`), sind bewusst NICHT enthalten — sie sind eine
        // feste Konstante und keine gemessene Wartezeit; mitgezählt verschöben sie jeden Vergleich
        // um denselben Betrag und täuschten eine Kostenstelle vor, die keine ist.
        handoverTiming?.report(outcome: .fertig)
        handoverTiming = nil
    }

    /// Schließt den geglückten Wechsel ab und gibt die Zielquelle für das B-720-Leer-Angebot
    /// zurück. Die **Vorwärmung läuft hier bewusst weiter** — sie füllt nur noch den Bildspeicher
    /// und wird vom nächsten Vorgang abgeräumt; sie abzubrechen verschenkte fertige Poster.
    func finishSwitch(targetID: UUID) -> SourceSnapshot? {
        let candidate = targetSnapshot
        state.reset(committedSourceID: targetID)
        targetDisplayName = nil
        targetSnapshot = nil
        imageTask = nil
        return candidate
    }

    private func recordResetRefusal() -> Bool {
        ResetGate.recordRefusal(&lastStartRefusal)
    }

}

/// B-728: Teilnehmer der Reset-Engine — eigene Erweiterung, damit die Klasse selbst nicht über
/// die SwiftLint-Zeilengrenze wächst.
extension SourceSwitchCoordinator: AppResetQuiesceParticipating {
    /// Bricht die laufende Vorbereitung ab und schließt das Wechsel-Overlay. Die Reset-Engine
    /// ruft das als Teilnehmer, damit kein Kategorien-/Bild-Schreiben das Nachfegen überholt.
    /// Setzt den Zustand direkt zurück, ohne die Restore-/Fehleranzeige-Semantik von
    /// `returnToPreviousSource`/`fail` auszulösen oder umzubauen — beide bleiben unverändert.
    func clearStartRefusal() {
        lastStartRefusal = nil
    }

    func cancelInFlightWork() async {
        clearStartRefusal()
        cancelPreparationWork()
        guard isPresented else { return }
        let previous = previousSourceExists ? state.previousSourceID : nil
        state.reset(committedSourceID: previous)
        targetDisplayName = nil
        targetSnapshot = nil
        errorMessage = nil
        dismissRefreshOffer()
    }
}

extension SourceSwitchCoordinator {
    func registerWindow(id: UUID) {
        guard sceneReadinessRegistry.register(sceneID: id) else { return }
        windowProfileGeneration += 1
        invalidateHomeCollectionIfPreparing()
    }

    /// Hintergrund-Fenster bleiben in der Größenliste, zählen aber nicht zur Bereitschaftsrunde.
    func setWindowActive(id: UUID, isActive: Bool) {
        let changed = sceneReadinessRegistry.setActive(isActive, sceneID: id)
        guard changed else { return }
        if isActive {
            windowProfileGeneration += 1
            invalidateHomeCollectionIfPreparing()
        } else {
            syncPreparationToQuorum()
        }
    }

    func updateWindowProfile(id: UUID, width: CGFloat, height: CGFloat, displayScale: CGFloat) {
        let wasRegistered = sceneReadinessRegistry.register(sceneID: id)
        let profileChanged = windowRegistry.update(
            id: id, width: width, height: height, displayScale: displayScale
        )
        if wasRegistered || profileChanged {
            windowProfileGeneration += 1
            invalidateHomeCollectionIfPreparing()
        }
    }

    func removeWindowProfile(id: UUID) {
        let wasRegistered = sceneReadinessRegistry.remove(sceneID: id)
        let profileRemoved = windowRegistry.remove(id: id)
        pendingHomeArtwork[id] = nil
        if wasRegistered || profileRemoved { windowProfileGeneration += 1 }
        syncPreparationToQuorum()
    }

    /// Import-Vollbild übernimmt den Wert, ohne ein zweites Overlay.
    ///
    /// **B-906 PR A:** `authorization` ist Pflicht und gilt nur für `.sourceManagement`. Die zwei
    /// Nutzeraktionen („Als aktive Quelle verwenden" nach tvOS-Formular und Kopplung) tragen eine frisch
    /// gebildete Bereichsberechtigung; der automatische Erstquellenabgleich (`reconcile`) läuft als
    /// ausdrücklich benanntes `.system(.firstSourceReconciliation)`. Die Prüfung steht vor jeder Änderung.
    func commitAfterImport(authorization: ParentalSensitiveAuthorization, sourceID: UUID) {
        guard authorization.permits(.sourceManagement) else { return }
        cancelPreparationWork()
        // B-788: Der Weg der ERSTEN Quelle. Anders als beim Wechsel gibt es hier keine
        // Vorbereitungsstufen — dieser Aufruf setzt nur den Wert, und die Startseite baut sich
        // danach auf dem gewöhnlichen Weg auf. Gemessen wird deshalb genau das: von hier bis zu
        // der Meldung der Startseite, dass sie steht. Genau dieser Fall ist „das Erste, was ein
        // neuer Nutzer erlebt" aus B-788.
        handoverTiming = SourceSwitchTimingRecorder(sourceID: sourceID, kind: .nachImport)
        operationID = UUID()
        suppressesUnpreparedFallback = false
        // Exakter Abgleich gegen den bisher gespeicherten Wert, keine Vermutung über die Absicht
        // des Imports: Nur ein echter Quellwechsel darf den Home-Stack abräumen. Sonst poppte
        // jeder Nachimport derselben Quelle eine offene Detailseite weg.
        let previouslyActive = UserDefaults.standard.string(forKey: ActiveSourceStore.defaultsKey)
        ActiveSourceStore.setStoredID(sourceID)
        if previouslyActive != sourceID.uuidString { state.revealHomeRoot() }
        state.reset(committedSourceID: sourceID)
        targetDisplayName = nil
        targetSnapshot = nil
        errorMessage = nil
        dismissRefreshOffer()
        completionGeneration += 1
    }

    func setImportPresented(_ isPresented: Bool, sceneID: UUID) {
        if importRegistry.setActive(isPresented, sceneID: sceneID) {
            importActivityGeneration += 1
        }
        if isPresented {
            dismissRefreshOffer()
        }
        guard isPresented, self.isPresented else { return }
        // Das Import-Vollbild übernimmt die Anzeige; auf den Wiederaufbau dahinter warten wir nicht.
        if state.phase == .restoringPrevious {
            finishReturn()
            return
        }
        guard isPreparing || state.phase == .ready, let targetID = state.targetSourceID else { return }
        if isPreparing {
            cancelPreparationWork()
            operationID = UUID()
        }
        // Steht der Zielwert schon dauerhaft — fertig oder in einem Neustart danach —, bleibt er. Sonst gilt weiter die bisherige Quelle, und das Ziel wartet auf den Import.
        if state.targetWasCommitted {
            state.reset(committedSourceID: targetID)
        } else {
            deferredTargetID = targetID
            state.reset(committedSourceID: state.previousSourceID)
        }
        targetDisplayName = nil
        targetSnapshot = nil
        errorMessage = nil
    }

    func resumeDeferredSwitch(
        sources: [SourceSnapshot],
        committedSourceID: UUID?,
        container: ModelContainer
    ) {
        guard !importRegistry.hasActiveScene, let targetID = deferredTargetID else { return }
        deferredTargetID = nil
        guard let target = sources.first(where: { $0.id == targetID }) else { return }
        // Das Ziel war schon freigegeben, als es wegen des Imports zurückgestellt wurde.
        request(
            authorization: .system(.deferredSwitchResume),
            target: target, committedSourceID: committedSourceID, container: container
        )
    }
}

extension SourceSwitchCoordinator {
    /// Overlay schließen. Ohne tragfähige Quelle übernehmen die Einstellungen.
    func finishReturn() {
        let previous = previousSourceExists ? state.previousSourceID : nil
        restoreTimeoutTask?.cancel()
        restoreTimeoutTask = nil
        suppressesUnpreparedFallback = previous == nil
        state.reset(committedSourceID: previous)
        targetDisplayName = nil
        targetSnapshot = nil
        errorMessage = nil
        dismissRefreshOffer()
        if previous == nil { routeToSourcesGeneration += 1 }
    }

    func finishReturnIfReady() {
        guard state.phase == .restoringPrevious, sceneReadinessRegistry.isReady else { return }
        finishReturn()
    }

    /// Sicherheitsnetz: Ein hängender Wiederaufbau darf den Nutzer nicht im Overlay einsperren.
    func startRestoreTimeout() {
        restoreTimeoutTask?.cancel()
        restoreTimeoutTask = Task(name: "Quellenwechsel Rückweg") { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled, self.state.phase == .restoringPrevious else { return }
            self.finishReturn()
        }
    }

    func restartAfterCatalogChange(operationID: UUID) {
        guard operationID == self.operationID,
              let target = targetSnapshot else { return }
        cancelImageStage()
        categorySnapshots[target.id] = nil
        categoryGenerations[target.id] = nil
        pendingHomeArtwork.removeAll()
        preparationGeneration += 1
        sceneReadinessRegistry.begin(generation: preparationGeneration)
        state.restartPreparation()
        startCategoryPreparation(operationID: operationID, target: target)
    }

    func invalidateHomeCollectionIfPreparing() {
        // Auch `.ready`: Das Overlay steht noch. Ein neues Fenster muss Home nachholen.
        guard isPreparing || state.phase == .ready else { return }
        cancelImageStage()
        pendingHomeArtwork.removeAll()
        preparationGeneration += 1
        sceneReadinessRegistry.begin(generation: preparationGeneration)
        state.restartHomePreparation()
    }
}
