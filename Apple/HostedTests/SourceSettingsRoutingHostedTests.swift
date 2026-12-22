import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-733 PR 5, Blocker 1 + Nachtrag T1/T2 (PR 5, Punkt
/// „Hosted-Test beweist nicht, was sein Kommentar behauptet"): Diese Tests leben hier (nicht im
/// Paket), weil `ImportProgressScreen.shouldOfferSourceSettings` und `AppRouter` zur App gehören,
/// nicht zu `IPTVCore`.
///
/// **Was dieser Test WIRKLICH zeigt, nicht mehr:** T1 prüft die Wahrheitstabelle von
/// `shouldOfferSourceSettings` (heute nur noch für den iOS-Aufrufer `PhoneImportProgressScreen`
/// relevant — der tvOS-Knopf entfällt seit Nutzerentscheid 2026-08-22, s.
/// `ImportProgressScreen+Actions.swift`). T2 prüft, dass `AppRouter.openSourceSettings` allein,
/// OHNE dass irgendeine View je erschienen ist, Quellen-ID und Tab-Auswahl setzt. Beide Tests
/// instanziieren weder `SettingsView` noch `TVSettingsSplitView` und sehen deren `.task(id:)`-
/// Konsum nie — sie können eine Kollision zweier Navigatoren am selben `.task(id:)` prinzipiell nicht aufdecken.
///
/// **Das tvOS-Ziel wird hier nicht gehostet:** `IPTVCore-HostedTests` baut mit `SDKROOT =
/// iphoneos` (s. `project.pbxproj`) und importiert `@testable IPTVPlayer_iOS` — dieser gesamte
/// Testkörper läuft ausschließlich im iOS-Simulator. Ein früherer `#if os(tvOS)`-Zweig in T2 prüfte
/// deshalb nie etwas: Er wurde in diesem Testziel nie kompiliert, unabhängig vom tvOS-Knopf. Seit
/// dessen Entfall ist `AppRouter.pendingSourceEditID` auf tvOS zusätzlich auch produktiv von
/// niemandem mehr gelesen (s. `TVSettingsSplitView.swift`) — der tote Testzweig ist deshalb aus
/// zwei unabhängigen Gründen entfernt, nicht nur wegen fehlender Kompilierung.
///
/// **B-737 ergänzt T3:** `AppRouter.openAddSource()`/`consumeAddSourceRequest(isImportPresented:)`
/// für den Direkteinstieg aus `HomeContent.emptyState`. Dieselbe Grenze wie bei T2 gilt auch hier —
/// weder `SettingsView` noch `TVSettingsSplitView` werden gehostet, deshalb prüft T3 nur die reine
/// Router-Logik (Anfrage setzen, Einmaligkeit, Import-Guard, Verfallsregel, Vorrang bei Gleichstand
/// mit `pendingSourceEditID`). Die tvOS-Dreierregel (Bereichswahl, Pfad-Ersatz, Verdrahtung) und das
/// Feuern von `SettingsView` beim allerersten Erscheinen bleiben Sache des tvOS-/iOS-Builds und der
/// Geräteabnahme (Plan B-737 §6/§7).
///
/// **`@MainActor` am ganzen Suite-Typ (B-776).** Die Prüflinge gehören zur UI-Schicht und sind
/// dort am Main Actor isoliert — `ImportProgressScreen.shouldOfferSourceSettings` ebenso wie
/// `AppRouter`. Ein nicht isolierter Test rief sie synchron auf und erzeugte je Aufruf eine
/// Warnung; die Isolation hier bildet die tatsächliche Aufrufumgebung ab, statt sie zu umgehen.
@Suite @MainActor struct SourceSettingsRoutingHostedTests {
    // MARK: - T1: Wahrheitstabelle für `shouldOfferSourceSettings`

    private func summary(epgSkipped: Bool, epgSkipReason: ImportSummary.EPGSkipReason?) -> ImportSummary {
        ImportSummary(channelCount: 10, programmeCount: 0, epgSkipped: epgSkipped, epgSkipReason: epgSkipReason)
    }

    @Test func offersSourceSettingsWhenNoAddressInPlaylist() {
        let result = ImportProgressScreen.shouldOfferSourceSettings(
            for: summary(epgSkipped: true, epgSkipReason: .noAddressInPlaylist)
        )
        #expect(result)
    }

    @Test func offersSourceSettingsWhenCustomAddressMissingOnDevice() {
        let result = ImportProgressScreen.shouldOfferSourceSettings(
            for: summary(epgSkipped: true, epgSkipReason: .customAddressMissingOnDevice)
        )
        #expect(result)
    }

    @Test func doesNotOfferSourceSettingsForUnusableAddress() {
        let result = ImportProgressScreen.shouldOfferSourceSettings(
            for: summary(epgSkipped: true, epgSkipReason: .unusableAddress)
        )
        #expect(!result)
    }

    @Test func doesNotOfferSourceSettingsWithoutAReason() {
        let result = ImportProgressScreen.shouldOfferSourceSettings(
            for: summary(epgSkipped: true, epgSkipReason: nil)
        )
        #expect(!result)
    }

    /// Der Fall, der leicht durchrutscht (Nachtrag T1): ein Grund kann gesetzt sein, ohne dass
    /// tatsächlich übersprungen wurde.
    @Test func doesNotOfferSourceSettingsWhenNotSkippedEvenWithAReason() {
        for reason: ImportSummary.EPGSkipReason? in [
            .noAddressInPlaylist, .customAddressMissingOnDevice, .unusableAddress, nil,
        ] {
            let result = ImportProgressScreen.shouldOfferSourceSettings(
                for: summary(epgSkipped: false, epgSkipReason: reason)
            )
            #expect(!result, "epgSkipped == false darf den Knopf nie anbieten (Grund: \(String(describing: reason)))")
        }
    }

    // MARK: - T2: `AppRouter.openSourceSettings` setzt Quellen-ID und Tab-Auswahl (iOS)

    /// Vorher setzte `dismissAndOpenSourceSettings()` nur ein Feld am `ImportFlowController`, das
    /// ausschließlich `SettingsView` (iOS) las — und selbst dort nur per `.onChange`, das beim
    /// allerersten Öffnen der Einstellungen in dieser Sitzung (der Regelfall)
    /// nichts auslöste. Der Zustand liegt jetzt am `router`, der unabhängig von jeder
    /// Settings-Ansicht existiert — dieser Test belegt, dass der Aufruf allein (ohne dass
    /// irgendeine View je erschienen ist) den vollständigen Zielzustand für den iOS-Weg setzt: die
    /// Quellen-ID UND den Tab-/More-Wechsel. **Er zeigt NICHT**, dass `SettingsView` diesen
    /// Zustand tatsächlich konsumiert — dafür müsste `SettingsView` selbst gehostet werden, was
    /// dieser Test bewusst nicht tut (s. Datei-Doku).
    @MainActor
    @Test func openSourceSettingsSetsThePendingIDAndSwitchesToSettingsViaMore() {
        let router = AppRouter()
        let sourceID = UUID()
        #expect(router.pendingSourceEditID == nil)

        router.openSourceSettings(sourceID: sourceID)

        #expect(router.pendingSourceEditID == sourceID)
        #expect(router.selectedTab == .more)
        #expect(router.shouldOpenSettingsFromMore)
    }

    // MARK: - T-Befund2: `SettingsSourcesPage.resolvePendingSourceEdit` löscht die Kennung nur bei Fund

    /// Prüft die reine Kernregel des Fixes, OHNE `SettingsView` selbst
    /// zu hosten — genau die Grenze, die die Datei-Doku oben für T2 beschreibt, gilt auch hier:
    /// `SettingsView` bräuchte einen laufenden `ModelContext`, `AppRouter` und weitere
    /// Environment-Objekte in einer echten View-Hierarchie, um `.task(id:)`/`.onChange` überhaupt
    /// feuern zu lassen. Die ausgelagerte `static func` ist dagegen ohne Hosting direkt aufrufbar
    /// und trägt die eigentliche Korrektur: die Kennung bleibt erhalten, solange die Quelle fehlt.
    @MainActor
    @Test func resolvePendingSourceEditKeepsIDWhenSourcesStillEmpty() {
        let pendingID = UUID()
        let result = SettingsSourcesPage.resolvePendingSourceEdit(pendingID: pendingID, sources: [])
        #expect(result.source == nil)
        #expect(result.remainingPendingID == pendingID)
    }

    @MainActor
    @Test func resolvePendingSourceEditKeepsIDWhenSourceNotYetPresent() {
        let pendingID = UUID()
        let otherSource = Source(kind: .m3uURL, displayName: "Andere Quelle")
        let result = SettingsSourcesPage.resolvePendingSourceEdit(pendingID: pendingID, sources: [otherSource])
        #expect(result.source == nil)
        #expect(result.remainingPendingID == pendingID)
    }

    @MainActor
    @Test func resolvePendingSourceEditClearsIDOnceSourceIsFound() {
        let target = Source(kind: .xtream, displayName: "Zielquelle")
        let result = SettingsSourcesPage.resolvePendingSourceEdit(pendingID: target.id, sources: [target])
        #expect(result.source === target)
        #expect(result.remainingPendingID == nil)
    }

    @MainActor
    @Test func resolvePendingSourceEditIsNoOpWithoutAPendingID() {
        let existing = Source(kind: .m3uURL, displayName: "Vorhandene Quelle")
        let result = SettingsSourcesPage.resolvePendingSourceEdit(pendingID: nil, sources: [existing])
        #expect(result.source == nil)
        #expect(result.remainingPendingID == nil)
    }

    // MARK: - T3 (B-737): `AppRouter.openAddSource()` + `consumeAddSourceRequest(isImportPresented:)`

    /// Plan §6, Punkt 1: wählt auf iOS/iPadOS denselben Mehr-/Einstellungen-Weg wie `openSettings()`
    /// und hinterlegt zusätzlich die Add-Anfrage.
    @MainActor
    @Test func openAddSourceSetsTheRequestAndSwitchesToSettingsViaMore() {
        let router = AppRouter()
        #expect(!router.isAddSourceRequested)

        router.openAddSource()

        #expect(router.isAddSourceRequested)
        #expect(router.selectedTab == .more)
        #expect(router.shouldOpenSettingsFromMore)
    }

    /// Plan §6, Punkt 2: der erste Konsum navigiert und löscht die Anfrage, ein zweiter Konsum
    /// direkt danach findet nichts mehr vor.
    @MainActor
    @Test func consumeAddSourceRequestFiresOnceThenReturnsFalse() {
        let router = AppRouter()
        router.openAddSource()

        let first = router.consumeAddSourceRequest(isImportPresented: false)
        #expect(first)
        #expect(!router.isAddSourceRequested)

        let second = router.consumeAddSourceRequest(isImportPresented: false)
        #expect(!second)
    }

    /// Plan §6, Punkt 3: das normale `openSettings()` (z. B. aus `catalogEmptyState` oder anderen
    /// Aufrufern) erzeugt keine Add-Anfrage.
    @MainActor
    @Test func openSettingsDoesNotCreateAnAddSourceRequest() {
        let router = AppRouter()

        router.openSettings()

        #expect(!router.isAddSourceRequested)
    }

    /// Plan §3.6: ein Konsumversuch unter einem offenen Import-Vollbild verwirft die Anfrage,
    /// statt sie fürs nächste Erscheinen der Shell aufzuheben (der Fehler aus B-733 PR 5).
    @MainActor
    @Test func consumeAddSourceRequestDiscardsUnderImportOverlay() {
        let router = AppRouter()
        router.openAddSource()

        let result = router.consumeAddSourceRequest(isImportPresented: true)

        #expect(!result)
        #expect(!router.isAddSourceRequested, "verfallene Anfrage darf nicht auf das nächste Erscheinen warten")
    }

    /// Plan §3.7: Vorrang bei Gleichstand — eine bereits gesetzte Add-Anfrage verfällt, sobald
    /// danach eine Quellenbearbeitung angefordert wird, statt beide gleichzeitig aktiv zu lassen.
    @MainActor
    @Test func openSourceSettingsDiscardsAPendingAddSourceRequest() {
        let router = AppRouter()
        router.openAddSource()
        #expect(router.isAddSourceRequested)

        router.openSourceSettings(sourceID: UUID())

        #expect(!router.isAddSourceRequested)
        #expect(router.pendingSourceEditID != nil)
    }

    /// Plan §3.7, umgekehrte Reihenfolge: `openAddSource()` überschreibt eine bereits laufende
    /// Quellenbearbeitung nicht — die Add-Anfrage wird dann gar nicht erst gesetzt.
    @MainActor
    @Test func openAddSourceDoesNotOverwriteAPendingSourceEdit() {
        let router = AppRouter()
        let sourceID = UUID()
        router.openSourceSettings(sourceID: sourceID)

        router.openAddSource()

        #expect(!router.isAddSourceRequested)
        #expect(router.pendingSourceEditID == sourceID)
    }

    /// Die reine Entscheidungsregel selbst (Plan §6): navigate/discard/none je nach den beiden
    /// Eingaben, ohne Seiteneffekt und ohne einen Konsumenten zu hosten.
    @MainActor
    @Test func resolveAddSourceRequestOutcomes() {
        #expect(AppRouter.resolveAddSourceRequest(isRequested: false, isImportPresented: false) == .none)
        #expect(AppRouter.resolveAddSourceRequest(isRequested: false, isImportPresented: true) == .none)
        #expect(AppRouter.resolveAddSourceRequest(isRequested: true, isImportPresented: false) == .navigate)
        #expect(AppRouter.resolveAddSourceRequest(isRequested: true, isImportPresented: true) == .discard)
    }
}
