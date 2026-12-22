#if DEBUG
import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P5b-3a („Reset mit bereits gespeichertem Tipp“, Plan §29.23.5): Die Tests in `TitleFavoriteSeriesReset`
/// öffnen den Reset **vor** dem Speichern des Tipps und belegen die Abweisung. Hier ist der Tipp **vor** dem Löschweg durch
/// (`.applied`), und die Zeile wird danach in einem frischen Kontext als fehlend nachgewiesen (Abweisung und nachträgliches
/// Räumen sind getrennte Ausgänge, Grenzliste 16 bis 19). Beide Serienformen.
///
/// Ein Fall eines fehlgeschlagenen Resets: Endzustand und Ablehnung des Folgetipps je Scope.
struct FailedResetVariant: Sendable, CustomTestStringConvertible {
    let scope: AppResetScope
    /// Bleibt die gespeicherte Zeile des Tipps stehen (der Räumschritt liegt hinter dem fehlschlagenden)?
    let rowSurvives: Bool
    /// Der Folgetipp: bei stehender Zeile `off` (löschte sie, wenn er durchkäme), sonst `on`.
    let intent: TitleFavoriteTicket.Intent
    let followUp: TitleFavoriteOutcome.Rejection
    var testDescription: String { "\(scope)" }

    static let all = [
        FailedResetVariant(scope: .own(broadcastWipesDeviceState: false), rowSurvives: false, intent: .on, followUp: .deck),
        FailedResetVariant(scope: .ownLocal, rowSurvives: true, intent: .off, followUp: .reset)
    ]
}

extension WatchProgressTitleStamp {
    @Suite("Titel-Favorit Serie, Reset nach gespeichertem Tipp (B-908 P5b-3a)") struct TitleFavoriteSeriesResetAfterSave {
        private func environment(_ form: TitleForm) throws -> (env: ResetTestEnvironment, bed: FavoriteBed) {
            let env = try ResetTestEnvironment()
            try env.seed()
            let bed = try FavoriteBed(
                container: env.container, source: env.sourceID, withSource: false, quiesce: env.quiesce, form: form
            )
            return (env, bed)
        }

        // MARK: - Tipp vor dem Reset gespeichert: der Löschweg räumt die bereits gespeicherte Zeile

        /// Ausgangslage dieser Tests: Der Tipp ist **vor** jedem Reset durch (`.applied`); seine Zeile wird einzeln erkannt
        /// (Kennung), nicht über die Anzahl, damit die Alt-Zeile der Ausgangslage sie nicht verdeckt.
        private func savedTip(_ bed: FavoriteBed) async throws -> UUID {
            let before = Set(try bed.rows().map(\.id))
            #expect(try await bed.tap(.on) == .applied, "der Tipp ist vor dem Reset gespeichert")
            let created = Set(try bed.rows().map(\.id)).subtracting(before)
            return try #require(created.first)
        }

        /// Ob die Zeile `id` in einem **frischen** Kontext des Containers noch steht.
        private func rowExists(_ id: UUID, in container: ModelContainer) throws -> Bool {
            try ModelContext(container).fetch(FetchDescriptor<FavoriteChannel>()).contains { $0.id == id }
        }

        @Test(arguments: [
            AppResetScope.own(broadcastWipesDeviceState: false), .remoteFull(number: 1), .remoteCleanup(number: 1)
        ], TitleForm.series)
        func tr2gEinBereitsGespeicherterTippWirdVonDenLoeschlaeufenGeraeumt(_ scope: AppResetScope, _ form: TitleForm) async throws {
            let (env, bed) = try environment(form)
            let tip = try await savedTip(bed)
            let engine = env.makeEngine(cursorStore: MemoryResetSignalCursorStore())
            let quiesce = env.quiesce
            try await ActivityQuiesce.$current.withValue(quiesce) { try await engine.run(scope: scope) }
            #expect(try !rowExists(tip, in: env.container), "\(scope): die gespeicherte Zeile des Tipps ist frisch gelesen weg")
            #expect(try env.syncedCount() == 0)
        }

        @Test(arguments: TitleForm.series)
        func tr2hEinBereitsGespeicherterTippWirdVomLokalenResetUeberEraseLocalStoresGeraeumt(_ form: TitleForm) async throws {
            let (env, bed) = try environment(form)
            let tip = try await savedTip(bed)
            let engine = env.makeEngine(storeEraser: ModelContainerReset(container: env.container))
            let quiesce = env.quiesce
            try await ActivityQuiesce.$current.withValue(quiesce) { try await engine.run(scope: .ownLocal) }
            #expect(try !rowExists(tip, in: env.container), ".ownLocal: die Zeile verschwindet über eraseLocalStores")
            #expect(!AppResetPlan.steps(for: .ownLocal).contains(.deleteSynced), "nicht über die Abdeckung")
        }

        /// **Endzustand eines fehlgeschlagenen Resets mit bereits gespeichertem Tipp** (am Code ermittelt, nicht angenommen):
        /// Er hängt davon ab, ob der Räumschritt der Zeile **vor** oder **hinter** dem fehlschlagenden Schritt liegt. `.own`
        /// (`deleteSynced` vor `deleteFiles`): Die Zeile ist weg, der Folgetipp endet mit `.deck` (Katalog geräumt). `.ownLocal`
        /// (`eraseLocalStores` hinter `deleteFiles`): Der Lauf bricht vor dem Räumen ab, die Zeile **bleibt** stehen, ein
        /// Folgetipp `off` lehnt mit `.reset` ab und löscht sie nicht. In beiden Fällen bleibt die Sperre auf `.resetIncomplete`.
        /// Produktionsverhalten unverändert.
        @Test(arguments: FailedResetVariant.all, TitleForm.series)
        func tr2iEinFehlgeschlagenerResetMitGespeichertemTippLaesstDieSperreUndDenEndzustandJeNachSchritt(
            _ variant: FailedResetVariant, _ form: TitleForm
        ) async throws {
            let (env, bed) = try environment(form)
            let tip = try await savedTip(bed)
            let engine = env.makeEngine(
                files: FailingFileCleaner(), storeEraser: RecordingStoreEraser(), cursorStore: MemoryResetSignalCursorStore()
            )
            let quiesce = env.quiesce
            await #expect(throws: AppResetError.self) {
                try await ActivityQuiesce.$current.withValue(quiesce) { try await engine.run(scope: variant.scope) }
            }
            #expect(try rowExists(tip, in: env.container) == variant.rowSurvives, "\(variant.scope): Endzustand der Zeile")
            #expect(env.quiesce.blockReason == .resetIncomplete)
            let again = await bed.run { bed.ticket(variant.intent) }
            let outcome = try await bed.set(again)
            #expect(outcome == .rejected(variant.followUp), "danach kommt kein Schreibvorgang durch: \(outcome)")
            #expect(try rowExists(tip, in: env.container) == variant.rowSurvives, "der Folgetipp ändert die Zeile nicht")
        }

        /// **Reichweite wie `tr2e`:** Der Tipp ist vor dem Notlöschen gespeichert; belegt ist der Aufruf des Löschdienstes für die
        /// Store-Dateien (Journal `storeFiles`), nicht das Verschwinden echter Dateien (der In-Memory-Store bleibt stehen).
        @Test(arguments: TitleForm.series)
        func tr2jDasNotloeschenNachGespeichertemTippRuftDenLoeschdienstFuerDieStoreDateienAuf(_ form: TitleForm) async throws {
            let harness = try EmergencyHarness(marker: EmergencyHarness.runningMarker())
            let bed = try FavoriteBed(quiesce: harness.quiesce, form: form)
            #expect(try await bed.tap(.on) == .applied, "der Tipp ist vor dem Notlöschen gespeichert")
            let wipe = harness.makeWipe()
            let quiesce = harness.quiesce
            try await ActivityQuiesce.$current.withValue(quiesce) { try await wipe.run(policy: EmergencyHarness.keepsWithPIN) }
            #expect(harness.journal.entries.contains("storeFiles"), "der Löschdienst für die Store-Dateien wurde aufgerufen")
        }
    }
}
#endif
