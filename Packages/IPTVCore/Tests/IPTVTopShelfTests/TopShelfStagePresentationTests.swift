import Foundation
import Testing
import IPTVModels
@testable import IPTVTopShelf

/// B-747 PR 3: Datei → Abschnitte. Die einzige Entscheidung, die die Erweiterung trifft.
@Suite struct TopShelfStagePresentationTests {
    private let quelle = UUID()

    /// Zwei verschiedene Verweise: einer „existiert", einer nicht.
    private let vorhanden = TopShelfImageFile(
        name: TopShelfImageFile.name(for: URL(string: "https://anbieter.example/da.jpg")!)
    )!
    private let fehlend = TopShelfImageFile(
        name: TopShelfImageFile.name(for: URL(string: "https://anbieter.example/weg.jpg")!)
    )!

    private func vorhandenPruefer(_ dateien: Set<TopShelfImageFile>) -> (TopShelfImageFile) -> Bool {
        { dateien.contains($0) }
    }

    private func eintrag(
        _ streamID: String,
        section: TopShelfStageEntry.Section,
        bild: TopShelfImageFile? = nil
    ) -> TopShelfStageEntry {
        TopShelfStageEntry(
            section: section,
            title: "Backrooms",
            imageFile: bild ?? vorhanden,
            progress: section == .continueWatching ? 0.4 : nil,
            link: TopShelfDeepLink(kind: .vod, sourceID: quelle, streamID: streamID)!
        )!
    }

    /// Beide Abschnitte gefuellt: Weiterschauen steht oben.
    @Test func bothSectionsKeepTheirOrder() {
        let datei = TopShelfStageFile(generatedAt: .now, entries: [
            eintrag("c1", section: .continueWatching),
            eintrag("d1", section: .discover),
        ])
        let abschnitte = TopShelfStagePresentation.sections(from: datei, imageExists: { _ in true })
        #expect(abschnitte.map(\.section) == [.continueWatching, .discover])
        #expect(abschnitte.first?.entries.map(\.link.streamID) == ["c1"])
    }

    /// Nur Entdecken gefuellt — frisch installiert, nichts angefangen. Es entsteht KEIN leerer
    /// Weiterschauen-Abschnitt mit Ueberschrift und nichts darunter.
    @Test func anEmptySectionIsLeftOutEntirely() {
        let datei = TopShelfStageFile(generatedAt: .now, entries: [
            eintrag("d1", section: .discover),
        ])
        let abschnitte = TopShelfStagePresentation.sections(from: datei, imageExists: { _ in true })
        #expect(abschnitte.map(\.section) == [.discover])
    }

    /// Nur Weiterschauen gefuellt — die andere Richtung, damit die Regel nicht nur zufaellig
    /// fuer den ersten Abschnitt gilt.
    @Test func theOtherSectionCanBeMissingToo() {
        let datei = TopShelfStageFile(generatedAt: .now, entries: [
            eintrag("c1", section: .continueWatching),
        ])
        #expect(TopShelfStagePresentation.sections(from: datei, imageExists: { _ in true }).map(\.section) == [.continueWatching])
    }

    /// Leere Datei ⇒ keine Abschnitte. Die Erweiterung liefert daraufhin `nil`, und das System
    /// zeigt das statische Buehnenbild.
    @Test func anEmptyFileYieldsNoSections() {
        #expect(TopShelfStagePresentation.sections(from: .empty(generatedAt: .now), imageExists: { _ in true }).isEmpty)
    }

    /// Kein Abschnitt kommt jemals leer heraus.
    @Test func noSectionIsEverEmpty() {
        let datei = TopShelfStageFile(generatedAt: .now, entries: [
            eintrag("c1", section: .continueWatching),
            eintrag("d1", section: .discover),
        ])
        for abschnitt in TopShelfStagePresentation.sections(from: datei, imageExists: { _ in true }) {
            #expect(!abschnitt.entries.isEmpty)
        }
    }

    /// B-868: Ein Eintrag ohne vorhandene Bilddatei fällt weg — die übrigen bleiben.
    @Test func anEntryWithoutItsImageFileIsLeftOut() {
        let datei = TopShelfStageFile(generatedAt: .now, entries: [
            eintrag("c1", section: .continueWatching),
            eintrag("c2", section: .continueWatching, bild: fehlend),
            eintrag("d1", section: .discover),
        ])
        let abschnitte = TopShelfStagePresentation.sections(
            from: datei, imageExists: vorhandenPruefer([vorhanden])
        )
        #expect(abschnitte.map(\.section) == [.continueWatching, .discover])
        #expect(abschnitte.first?.entries.map(\.link.streamID) == ["c1"])
    }

    /// Ein Abschnitt, dessen Einträge alle ohne Bild sind, entsteht gar nicht erst.
    @Test func aSectionWithoutAnyImageFileIsLeftOutEntirely() {
        let datei = TopShelfStageFile(generatedAt: .now, entries: [
            eintrag("c1", section: .continueWatching, bild: fehlend),
            eintrag("d1", section: .discover),
        ])
        let abschnitte = TopShelfStagePresentation.sections(
            from: datei, imageExists: vorhandenPruefer([vorhanden])
        )
        #expect(abschnitte.map(\.section) == [.discover])
    }

    /// „Caches geleert": keine Bilddatei da ⇒ keine Abschnitte ⇒ Erweiterung liefert `nil`.
    @Test func withoutAnyImageFileThereAreNoSections() {
        let datei = TopShelfStageFile(generatedAt: .now, entries: [
            eintrag("c1", section: .continueWatching),
            eintrag("d1", section: .discover),
        ])
        #expect(TopShelfStagePresentation.sections(from: datei, imageExists: { _ in false }).isEmpty)
    }

    /// Die Verfallsfrist haengt an der Datei, nicht am Abschnitt — die Erweiterung setzt sie an
    /// jede Kachel.
    @Test func theStaleAfterDateComesFromTheFile() {
        let jetzt = Date(timeIntervalSince1970: 1_788_000_000)
        let datei = TopShelfStageFile(generatedAt: jetzt, entries: [
            eintrag("c1", section: .continueWatching),
        ])
        #expect(datei.staleAfter == jetzt.addingTimeInterval(TopShelfStageFile.entryLifetime))
        #expect(datei.staleAfter > jetzt)
    }
}
