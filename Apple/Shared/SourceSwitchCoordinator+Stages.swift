import Foundation
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVSync

/// Die beiden Vorbereitungsstufen des Quellenwechsels — Kategorien und Bilder. Eigene Datei,
/// damit `SourceSwitchCoordinator.swift` unter der SwiftLint-Zeilengrenze bleibt; die dort
/// gelesenen Member sind deshalb intern (SE-0169).
extension SourceSwitchCoordinator {
    func startCategoryPreparation(operationID: UUID, target: SourceSnapshot) {
        // **Hier entsteht der Messzähler eines Wechselversuchs — und nur hier**.
        // Vorher hing er am `request`-Einstieg, und „Erneut versuchen" ging daran
        // vorbei: Ein geglückter zweiter Anlauf erschien in keiner Zeile. Das ist schlimmer als
        // eine fehlende Zahl, denn es wählt aus, welche Übergaben in der Messreihe landen.
        //
        // Der Zähler hängt jetzt an dem, was jeder Versuch tun MUSS, statt an dem Weg, über den
        // er hereinkam — ein künftiger dritter Startweg bekommt ihn ohne Zutun.
        //
        // **`== nil` ist die eigentliche Unterscheidung:** Startet sich diese Stufe wegen einer
        // Katalogänderung selbst neu (unten), ist es derselbe Versuch, und sein Zähler läuft
        // weiter — die Anläufe addieren sich. Jeder echte Neustart kommt dagegen hinter einem
        // Abräumen her, das den Zähler bereits gemeldet und geleert hat.
        if handoverTiming == nil {
            handoverTiming = SourceSwitchTimingRecorder(
                sourceID: target.id, kind: .quellenwechsel
            )
        }
        let container = modelContainer
        preparationTask = Task(name: "Quellenwechsel Kategorien") { [weak self] in
            guard let self, let container else { return }
            do {
                guard try await self.sourceExists(target.id, container: container) else {
                    guard operationID == self.operationID else { return }
                    try await self.failForMissingTarget(
                        container: container, operationID: operationID
                    )
                    return
                }
                let generation = DetailCatalogGeneration.shared.current(for: target.id)
                // B-788: Startet sich diese Stufe wegen einer Katalogänderung selbst neu,
                // addieren sich die Anläufe. Gefragt ist die Zeit, die insgesamt in die Stufe
                // ging — nicht die des letzten Anlaufs, der den Nutzer nichts extra gekostet hat.
                // B-876: Die Lese-Epoche wird einmal auf dem Hauptakteur gelesen; die Vorbereitung gilt nur
                // dafür. Importiert ein Lauf währenddessen, steigt der Zähler, und die Vorbereitung gilt
                // nicht mehr (`preparedCategories`).
                let epoch = self.lockEpochProvider()
                // B-908 P6-7c-2a: Die Betriebsart der Zahl wird mit der Epoche einmal auf dem Hauptakteur gelesen und reist als Schlüssel mit.
                let star = TitleStarMode(mode: TitleListMode.current, writeGate: TitleGroupingReleaseGate.snapshot)
                let prepared = try await self.handoverTiming.measuring(.kategorien) {
                    try await SourceSwitchPreparation.categories(
                        sourceID: target.id,
                        container: container,
                        epoch: epoch,
                        star: star
                    )
                }
                try Task.checkCancellation()
                guard operationID == self.operationID,
                      DetailCatalogGeneration.shared.current(for: target.id) == generation else {
                    if operationID == self.operationID {
                        self.startCategoryPreparation(operationID: operationID, target: target)
                    }
                    return
                }
                self.categorySnapshots[target.id] = prepared
                self.categoryGenerations[target.id] = generation
                try self.completeStage(.categories)
                self.startImagePreparationIfPossible(operationID: operationID)
            } catch is CancellationError {
                return
            } catch {
                guard operationID == self.operationID else { return }
                self.fail(String(localized: "Die Quelle konnte nicht vorbereitet werden."))
            }
        }
    }

    func startImagePreparationIfPossible(operationID: UUID) {
        guard imageTask == nil,
              state.phase == .preparing(.home),
              sceneReadinessRegistry.isReady,
              let targetID = state.targetSourceID else { return }
        let generation = preparationGeneration
        imageTask = Task(name: "Quellenwechsel Bilder") { [weak self] in
            guard let self else { return }
            do {
                guard self.preparationGenerationIsValid(
                    targetID: targetID, operationID: operationID, generation: generation
                ) else { return }
                try self.completeStage(.home)
                let merged = SourceSwitchPreparation.normalizedImages(
                    Set(self.pendingHomeArtwork.values.joined())
                )
                // Höchstens die Frist warten; danach kehrt die Stufe auch bei laufender
                // Vorwärmung zurück. `canCommit` unten bleibt vollständig.
                await self.handoverTiming.measuring(.bilder) {
                    await self.awaitVisibleImages(merged)
                }
                try Task.checkCancellation()
                guard try await self.canCommit(
                    targetID: targetID, operationID: operationID, generation: generation
                ) else {
                    if operationID == self.operationID { self.cancelImageStage() }
                    return
                }
                try self.completeStage(.images)
                ActiveSourceStore.setStoredID(targetID)
                self.recordCompletion()
                try await Task.sleep(for: .milliseconds(600))
                guard operationID == self.operationID else { return }
                // Erst das Vollbild fallen lassen, dann zählen (B-720): Sonst hinge das Overlay bei
                // JEDEM Wechsel an einer Abfrage, deren Antwort fast immer „nicht leer" lautet. Die
                // Leerheitsprüfung selbst steckt seit B-773/B-774 in `AutoRefreshPolicy.plan` —
                // derselbe Entscheider bedient hier UND den Start-/Vordergrund-Auslöser
                // (`AppRootView`, Plan §3.3).
                let candidate = self.finishSwitch(targetID: targetID)
                let evaluation = await self.automaticRefreshPlan(
                    source: candidate, sourceID: targetID, container: self.modelContainer, trigger: .sourceSwitch
                )
                guard operationID == self.operationID, let candidate else { return }
                self.applyAutomaticRefreshEvaluation(evaluation, source: candidate)
            } catch is CancellationError {
                return
            } catch {
                guard operationID == self.operationID, self.sceneReadinessRegistry.isCurrent(
                    generation: generation
                ) else { return }
                self.fail(String(localized: "Die Quelle konnte nicht vorbereitet werden."))
            }
        }
    }

    /// Bricht alle laufende Vorbereitung ab. Aufgerufen von jedem Abbruch- und Neustartweg.
    func cancelPreparationWork() {
        // B-788: Der gemeinsame Abräumweg — jeder Neustart, jeder dazwischenkommende Import und
        // jeder Reset läuft hier durch. Er meldet neutral `abgebrochen`; wer einen genaueren
        // Grund kennt (`fail`), hat vorher gemeldet und gewinnt durch die Einmaligkeit.
        handoverTiming?.report(outcome: .abgebrochen)
        handoverTiming = nil
        preparationTask?.cancel()
        cancelImageStage()
        restoreTimeoutTask?.cancel()
        preparationTask = nil
        restoreTimeoutTask = nil
    }

    /// **Einziger Ort, an dem ein Neustart oder Abbruch die Bildstufe abräumt.** Beide Griffe
    /// gehören zusammen: die sichtbare Stufe und die Vorwärmung, die den Fristablauf überlebt.
    /// Getrennte Teilmengen ließen hier schon einen Neustartpfad ohne Abbruch der Vorwärmung.
    func cancelImageStage() {
        imageTask?.cancel()
        imagePrefetchTask?.cancel()
        imageTask = nil
        imagePrefetchTask = nil
    }
}
