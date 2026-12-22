import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-742: Das Anlege-Formular fror die App vollständig ein — dauerhaft 100 % CPU, auf iPhone und
/// iPad, unabhängig davon, ob man über die Startseite oder über die Einstellungen kam.
///
/// **Die Ursache war die `@Query` der Metadaten-Zeile, nicht ihr Ergebnis.** Der Vorgängerstand
/// baute sie im Konstruktor der View mit einem `#Predicate` auf die bearbeitete Quelle
/// (B-733 PR 5, Punkt 7). SwiftUI erzeugt die View-Struktur bei jeder Aktualisierung der
/// Elternansicht neu und ruft damit auch den Konstruktor erneut auf — jedes Mal mit einem frisch
/// gebauten Predicate. Als gepushtes Ziel aus dem Einstellungs-`Form` erzwang das einen
/// Renderdurchgang, der sich selbst nachbestellte.
///
/// **Der Beleg ist ein Ein-Variablen-Bisect im Simulator, nicht dieser Test:** Bei sonst
/// identischem Stand hängt die App mit `Query(filter: #Predicate …)` und hängt nicht mit
/// `Query(sort: …)`. Ein Platzhalter anstelle des gesamten Formularinhalts hängt ebenfalls, ein
/// schlichter `Text` als Navigationsziel nicht.
///
/// **Was dieser Test wirklich zeigt, nicht mehr:** Er sichert die Auswahlregel ab, die seit dem
/// Wegfall des Predicates in Swift passiert — dass im Anlege-Modus keine Zeile gilt und im
/// Bearbeiten-Modus genau die zuletzt aktualisierte Zeile der bearbeiteten Quelle. Eine
/// Endlosschleife kann er nicht beobachten; er startet keine SwiftUI-Ansicht.
/// `@MainActor`, weil `CachedSourceMeta` als `@Model` nicht `Sendable` ist und die geprüfte
/// Auswahlregel an der View hängt — sie darf den Hauptaktor nicht verlassen (ADR 0002).
@MainActor
@Suite struct SourceEditViewQueryIdentityHostedTests {
    private func snapshot(id: UUID) -> SourceSnapshot {
        SourceSnapshot(
            id: id,
            kind: .m3uURL,
            displayName: "Testanbieter B",
            credentialRef: nil,
            createdAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test("Im Anlege-Modus gilt keine Metadaten-Zeile")
    func addModeHasNoMetadata() {
        let zeilen = [CachedSourceMeta(sourceID: UUID(), lastRefreshedAt: Date())]

        #expect(SourceEditView.metadata(from: zeilen, for: .add) == nil)
    }

    @Test("Im Bearbeiten-Modus zählt nur die bearbeitete Quelle")
    func editModeIgnoresOtherSources() {
        let bearbeitet = UUID()
        let fremd = CachedSourceMeta(sourceID: UUID(), lastRefreshedAt: Date(timeIntervalSince1970: 900))
        let eigen = CachedSourceMeta(sourceID: bearbeitet, lastRefreshedAt: Date(timeIntervalSince1970: 100))

        let treffer = SourceEditView.metadata(from: [fremd, eigen], for: .edit(snapshot(id: bearbeitet)))

        #expect(treffer === eigen)
    }

    @Test("Bei mehreren Zeilen derselben Quelle gewinnt die zuletzt aktualisierte")
    func editModePrefersNewestRow() {
        let bearbeitet = UUID()
        let alt = CachedSourceMeta(sourceID: bearbeitet, lastRefreshedAt: CachedSourceMeta.neverRefreshed)
        let neu = CachedSourceMeta(sourceID: bearbeitet, lastRefreshedAt: Date(timeIntervalSince1970: 500))

        let treffer = SourceEditView.metadata(from: [alt, neu], for: .edit(snapshot(id: bearbeitet)))

        #expect(treffer === neu)
    }

    @Test("Ohne passende Zeile bleibt das Ergebnis leer")
    func editModeWithoutMatchingRow() {
        let zeilen = [CachedSourceMeta(sourceID: UUID(), lastRefreshedAt: Date())]

        #expect(SourceEditView.metadata(from: zeilen, for: .edit(snapshot(id: UUID()))) == nil)
    }

    @Test("Die EPG-Herkunft kommt aus der Zeile mit Programm-Marker, nicht aus der jüngsten (B-939)")
    func originComesFromTheMarkerRow() {
        let bearbeitet = UUID()
        let alt = CachedSourceMeta(
            sourceID: bearbeitet, lastRefreshedAt: Date(timeIntervalSince1970: 100), activeProgrammeGeneration: UUID()
        )
        alt.epgOriginRaw = "header"
        let neu = CachedSourceMeta(sourceID: bearbeitet, lastRefreshedAt: Date(timeIntervalSince1970: 500))

        let treffer = SourceEditView.programmeMetadata(from: [alt, neu], for: .edit(snapshot(id: bearbeitet)))

        #expect(treffer === alt)
        #expect(treffer?.epgOriginRaw == "header")
        #expect(SourceEditView.programmeMetadata(from: [alt, neu], for: .add) == nil)
    }
}
