import Foundation
import Testing
@testable import IPTVSync

@Suite struct AppResetPlanTests {
    @Test func remainingWithoutProgressIsTheFullSequence() {
        #expect(AppResetPlan.remaining(after: nil) == AppResetPlan.legacySteps)
        #expect(AppResetPlan.next(after: nil) == .deleteSynced)
    }

    @Test func remainingAfterEachStepDropsExactlyTheCompletedPrefix() {
        var completed: AppResetStep?
        for step in AppResetPlan.legacySteps {
            #expect(AppResetPlan.next(after: completed) == step)
            completed = step
        }
        #expect(AppResetPlan.remaining(after: .sweep).isEmpty)
        #expect(AppResetPlan.next(after: .sweep) == nil)
        // Ein Marker der Vorversion endet auf `deleteUserDefaults` — der nachgereichte
        // Nachfege-Schritt muss dort noch anstehen, nicht als „fertig" gelten.
        #expect(AppResetPlan.next(after: .deleteUserDefaults) == .sweep)
    }

    @Test func sequenceMatchesTheDocumentedOrder() {
        #expect(AppResetPlan.steps == [
            .deleteSynced,
            .deleteLocal,
            .deleteFiles,
            .deleteKeychain,
            .deleteUserDefaults,
            .sweep
        ])
    }

    // --- B-743: die drei Scopes ---

    /// Der eigene Lauf hängt den Broadcast **hinten** an. Die Reihenfolge ist der Vertrag aus
    /// Entscheid 6: „Aufgeben" muss heißen, dass anderswo nichts passiert ist.
    @Test func ownScopeBroadcastsLast() {
        let folge = AppResetPlan.steps(for: .own(broadcastWipesDeviceState: true))
        #expect(folge == AppResetPlan.legacySteps + [.deletePresenceZone, .deleteParentalControl, .broadcast])
        #expect(folge.last == .broadcast)
    }

    /// B-860: Die Präsenz-Zone fällt nur im eigenen Cloud-Lauf, und zwar nach dem Nachfegen und
    /// vor dem Broadcast. Kein anderer Scope kennt den Schritt.
    @Test func onlyTheOwnCloudRunDeletesThePresenceZoneAndBeforeTheBroadcast() {
        let own = AppResetPlan.steps(for: .own(broadcastWipesDeviceState: false))
        let zone = own.firstIndex(of: .deletePresenceZone)
        let sweep = own.firstIndex(of: .sweep)
        let broadcast = own.firstIndex(of: .broadcast)
        #expect(zone != nil && sweep != nil && broadcast != nil)
        #expect(sweep! < zone! && zone! < broadcast!)
        #expect(!AppResetPlan.steps(for: .ownLocal).contains(.deletePresenceZone))
        #expect(!AppResetPlan.steps(for: .remoteFull(number: 1)).contains(.deletePresenceZone))
        #expect(!AppResetPlan.steps(for: .remoteCleanup(number: 1)).contains(.deletePresenceZone))
        #expect(!AppResetPlan.steps(for: nil).contains(.deletePresenceZone))
    }

    /// Die Rohwerte stehen im Marker auf der Platte und sind ein Vertrag: Ein umbenannter Fall
    /// machte den Fortschritt eines Nutzers unlesbar, der beim Update mitten im Reset steckt.
    /// Neue Fälle kommen hier **additiv** dazu, bestehende werden nie angefasst.
    @Test func theRawValuesOfTheStepsAreAStableContract() {
        let erwartet: [AppResetStep: String] = [
            .disableCloudSync: "disableCloudSync",
            .deleteLocalKeychain: "deleteLocalKeychain",
            .deleteUserDefaultsKeepingSyncDisabled: "deleteUserDefaultsKeepingSyncDisabled",
            .eraseLocalStores: "eraseLocalStores",
            .deleteSynced: "deleteSynced",
            .deleteLocal: "deleteLocal",
            .deleteFiles: "deleteFiles",
            .deleteKeychain: "deleteKeychain",
            .deleteUserDefaults: "deleteUserDefaults",
            .sweep: "sweep",
            .broadcast: "broadcast",
            .deleteCatalogCaches: "deleteCatalogCaches",
            .deleteCatalogFiles: "deleteCatalogFiles",
            .deleteOrphanedKeychain: "deleteOrphanedKeychain",
            .deleteSourceScopedDefaults: "deleteSourceScopedDefaults",
            .deletePresenceZone: "deletePresenceZone",
            .deleteParentalControl: "deleteParentalControl"
        ]
        #expect(Set(erwartet.keys) == Set(AppResetStep.allCases))
        for (step, rohwert) in erwartet {
            #expect(step.rawValue == rohwert)
        }
    }

    /// B-803: Der Standardweg leert ausschließlich dieses Gerät. Die Reihenfolge ist
    /// sicherheitskritisch: Erst wird der nächste Start von CloudKit getrennt, dann werden
    /// lokale Bestände entfernt und der Store zuletzt lokal verworfen.
    @Test func ownLocalScopeIsCloudFreeAndDisablesSyncFirst() {
        let folge = AppResetPlan.steps(for: .ownLocal)

        #expect(folge == [
            .disableCloudSync,
            .deleteFiles,
            .deleteLocalKeychain,
            .deleteUserDefaultsKeepingSyncDisabled,
            .eraseLocalStores,
            .deleteParentalControl
        ])
        #expect(!folge.contains(.deleteSynced))
        #expect(!folge.contains(.deleteKeychain))
        #expect(!folge.contains(.broadcast))
        #expect(!folge.contains(.sweep))
    }

    /// Ein ferngesteuerter Lauf erzeugt **nie** eine neue Nachricht — sonst entstünde eine
    /// Kaskade über alle Geräte.
    @Test func remoteScopesNeverBroadcast() {
        #expect(!AppResetPlan.steps(for: .remoteFull(number: 7)).contains(.broadcast))
        #expect(!AppResetPlan.steps(for: .remoteCleanup(number: 7)).contains(.broadcast))
    }

    /// Die volle Fernwirkung ist genau der eigene Lauf ohne Broadcast.
    @Test func remoteFullMatchesTheLegacySequence() {
        #expect(AppResetPlan.steps(for: .remoteFull(number: 3)) == AppResetPlan.legacySteps)
    }

    /// Die Aufräum-Variante fasst Downloads und allgemeine Einstellungen nicht an. Belegt über
    /// die ABWESENHEIT der breiten Schritte, nicht nur über die Anwesenheit der schmalen —
    /// `deleteLocal` löschte auch die Downloads, `deleteUserDefaults` die ganze Domain.
    @Test func remoteCleanupOmitsTheBroadSteps() {
        let folge = AppResetPlan.steps(for: .remoteCleanup(number: 3))
        #expect(!folge.contains(.deleteLocal))
        #expect(!folge.contains(.deleteFiles))
        #expect(!folge.contains(.deleteKeychain))
        #expect(!folge.contains(.deleteUserDefaults))
        #expect(folge == [
            .deleteSynced,
            .deleteCatalogCaches,
            .deleteCatalogFiles,
            .deleteOrphanedKeychain,
            .deleteSourceScopedDefaults,
            .sweep
        ])
    }

    /// Ein Altmarker (Scope `nil`) darf nicht broadcasten: Wer beim Update mitten im Reset
    /// steckte, hat den Schalter nie gesehen.
    @Test func legacyMarkerWithoutScopeDoesNotBroadcast() {
        #expect(AppResetPlan.steps(for: nil) == AppResetPlan.legacySteps)
        #expect(AppResetPlan.next(after: .sweep, scope: nil) == nil)
    }

    /// Fortsetzen mitten im Lauf muss den Scope beachten — sonst hörte ein eigener Lauf nach
    /// dem Nachfegen auf und die Nachricht ginge nie raus.
    @Test func resumingRespectsTheScope() {
        let own = AppResetScope.own(broadcastWipesDeviceState: false)
        #expect(AppResetPlan.next(after: .sweep, scope: own) == .deletePresenceZone)
        #expect(AppResetPlan.next(after: .deletePresenceZone, scope: own) == .deleteParentalControl)
        #expect(AppResetPlan.next(after: .deleteParentalControl, scope: own) == .broadcast)
        #expect(AppResetPlan.next(after: .sweep, scope: .remoteFull(number: 1)) == nil)
        #expect(AppResetPlan.next(after: .deleteCatalogFiles, scope: .remoteCleanup(number: 1))
            == .deleteOrphanedKeychain)
    }

    /// Ein Schritt, den der Scope gar nicht kennt, darf nicht als „Präfix erledigt" gelten.
    /// Sonst übersprünge ein ferngesteuerter Aufräumlauf nach einem fremden Markerstand
    /// stillschweigend seine eigenen Schritte.
    @Test func unknownStepForAScopeYieldsTheFullSequence() {
        #expect(AppResetPlan.remaining(after: .deleteLocal, scope: .remoteCleanup(number: 1))
            == AppResetPlan.steps(for: .remoteCleanup(number: 1)))
    }

    /// Jeder Schritt des Alphabets kommt in mindestens einem Scope vor — ein Fall, den kein
    /// Plan ausführt, wäre toter Vertrag im Marker.
    @Test func everyStepBelongsToAtLeastOneScope() {
        let alle = Set(
            AppResetPlan.steps(for: .ownLocal)
                + AppResetPlan.steps(for: .own(broadcastWipesDeviceState: true))
                + AppResetPlan.steps(for: .remoteFull(number: 1))
                + AppResetPlan.steps(for: .remoteCleanup(number: 1))
        )
        #expect(alle == Set(AppResetStep.allCases))
    }
}
