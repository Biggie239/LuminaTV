import Foundation
import Testing
import IPTVModels
@testable import IPTVPlayer_iOS

/// B-782 PR 3 — **Wann der sichtbare Kopf den Speicher erneut fragt**.
///
/// **Was diese Suite prüft und was nicht.** Sie prüft die eine Hälfte, die im eigenen Code liegt:
/// dass sich die Aufgaben-Identität bei jeder Eingabe ändert, die den Kopf verändern kann. Die
/// andere Hälfte — dass `.task(id:)` bei geänderter Identität neu läuft — ist SwiftUIs Zusage und
/// wird hier nicht nachgebaut.
///
/// **Warum das eine eigene Suite verdient.** Der Store unterschied diese Fälle in PR #488 bereits
/// korrekt; die Lücke saß in der Ansicht, die ihn nie erneut fragte. Ein korrekter Datenweg hinter
/// einem Bildschirm, der stehen bleibt, ist von einem falschen Datenweg nicht zu unterscheiden.
@Suite("CatalogHeroHeader · Aufgaben-Identität")
struct CatalogHeroTaskIDHostedTests {
    private let sourceID = UUID()

    private func taskID(
        kind: String = "vod",
        hiddenGroupIDs: [String] = [],
        isTabSelected: Bool = true,
        credentialGeneration: Int = 0
    ) -> CatalogHeroTaskID {
        CatalogHeroTaskID(
            sourceID: sourceID,
            kind: kind,
            hiddenGroupIDs: hiddenGroupIDs,
            isTabSelected: isTabSelected,
            configuration: CatalogHeroConfiguration(
                credentialGeneration: credentialGeneration
            ),
            titleList: nil
        )
    }

    @Test("Ohne Änderung bleibt die Identität gleich — sonst baute der Kopf bei jedem Zeichnen neu")
    func unchangedInputsKeepTheIdentity() {
        #expect(taskID() == taskID())
    }

    // MARK: - Der TMDB-Wert

    // B-796: Die drei Tests für Haupt-, Bild- und Informations-Schalter standen hier bis zum
    // 2026-09-06. Sie sind mit den Schaltern entfallen, nicht ausgeschaltet worden — die Werte,
    // die sie durch `CatalogHeroConfiguration` schickten, gibt es nicht mehr.

    /// Der zentrale Schlüssel trifft Sekunden nach dem Start ein. Ohne diesen Wert bliebe ein
    /// bereits geöffneter Katalog-Tab bis zum nächsten Quellenwechsel ohne Trend-Töpfe — dieselbe
    /// Lehre, die B-780 für die Startseite gezogen hat.
    @Test("Eine neue Schluessel-Generation aendert die Identitaet")
    func aNewCredentialGenerationChangesTheIdentity() {
        #expect(taskID(credentialGeneration: 0) != taskID(credentialGeneration: 1))
    }

    /// Beide Richtungen: Der Schlüssel kann auch wieder verschwinden.
    @Test("Auch der Wegfall eines Schluessels aendert die Identitaet")
    func aRemovedCredentialAlsoChangesTheIdentity() {
        #expect(taskID(credentialGeneration: 2) != taskID(credentialGeneration: 3))
    }

    // MARK: - Die übrigen Eingaben

    @Test("Art, Ausblendungen und Tab-Zustand aendern die Identitaet")
    func theRemainingInputsChangeTheIdentity() {
        #expect(taskID(kind: "vod") != taskID(kind: "series"))
        #expect(taskID(hiddenGroupIDs: []) != taskID(hiddenGroupIDs: ["a|vod|Action"]))
        // Rückkehr in den Tab (und Verlassen) stößt die Aufgabe neu an; eine neue Trendliste tut es
        // nicht mehr — der Kopf wird still erneuert und erscheint erst beim nächsten Öffnen.
        #expect(taskID(isTabSelected: false) != taskID(isTabSelected: true))
    }

    /// Die Reihenfolge der Ausblendungen darf nicht zählen — sie kommt aus einer `Set`. Sonst baute
    /// der Kopf neu, weil dieselben Kategorien in anderer Reihenfolge ankamen.
    ///
    /// **Der erste Entwurf dieses Tests verglich dieselbe Liste mit sich selbst** und bewies damit
    /// gar nichts. Erst der Vergleich gegen die UMGEKEHRTE Liste prüft die Zusage —
    /// und er läuft nur, weil die Sortierung seither im Initializer liegt und nicht mehr bei der
    /// Aufrufstelle.
    @Test("Die Reihenfolge der Ausblendungen zaehlt nicht")
    func hiddenGroupOrderDoesNotCount() {
        let sortiert = ["a|vod|Action", "a|vod|Doku"]
        #expect(taskID(hiddenGroupIDs: sortiert) == taskID(hiddenGroupIDs: sortiert.reversed()))
    }
}
