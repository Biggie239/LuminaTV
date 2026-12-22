#if DEBUG
import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P5b-3a (Fehlerklasse „Das Repository schreibt oder löscht nur über einen gültigen Ursprung“):
/// Ein Ursprung mit leerem Anker kommt durch den Deck-Abgleich (leer = leer), obwohl die Mitgliedsregel ihn nie als Mitglied
/// wertet. `on` legte dann Zeilen an, die der Stern nicht sieht, und `off` ließ sie stehen.
///
/// **Ursprungsformen mit leerem Anker:** (1) `.film` mit leerer Stream-Kennung, (2) `.series` (Xtream) mit leerer
/// Stream-Kennung, (3) `.directory` mit leerem Serienschlüssel (M3U). Die Bühne führt für jede Form eine Katalogzeile mit
/// leerem Anker und der Kennung des Titels, so dass das Deck ohne die Prüfung tatsächlich gelesen würde. Die Gruppe eines
/// Verzeichnisursprungs ist nach der Faltung entweder `nil` oder gefüllt und nie ein Ungültigkeitsgrund (`SeriesDirectoryRef`).
extension WatchProgressTitleStamp {
    @Suite("Titel-Favorit, ungültiger Schreibursprung (B-908 P5b-3a)") struct TitleFavoriteInvalidOrigin {
        /// Die Gruppe der Katalogzeile mit leerem Serienschlüssel (nur Verzeichnis).
        private static let emptyKeyGroup = "G-leer"

        /// Fügt der Bühne die Katalogzeile mit leerem Anker hinzu und liefert den ungültigen Ursprung dazu.
        private func addInvalidCatalogRow(_ bed: FavoriteBed) throws -> TitleEntryRef {
            let context = ModelContext(bed.container)
            switch bed.form {
            case .film, .xtream:
                context.insert(CachedChannel(
                    streamID: "", name: "Titel", groupTitle: "Frei", kind: bed.form.kind, sourceID: bed.source,
                    generation: bed.generation, titleKey: bed.key
                ))
            case .directory:
                context.insert(CachedSeries(
                    sourceID: bed.source, groupTitle: Self.emptyKeyGroup, seriesKey: "", displayTitle: "Serie",
                    importOrder: 0, generation: bed.generation, titleKey: bed.key
                ))
            }
            try context.save()
            return Self.invalidOrigin(bed)
        }

        private static func invalidOrigin(_ bed: FavoriteBed) -> TitleEntryRef {
            switch bed.form {
            case .film: .film(sourceID: bed.source, streamID: "")
            case .xtream: .series(sourceID: bed.source, streamID: "")
            case .directory: .directory(SeriesDirectoryRef(sourceID: bed.source, groupTitle: emptyKeyGroup, seriesKey: ""))
            }
        }

        @Test(arguments: TitleForm.allCases)
        func onMitLeeremAnkerLegtKeineZeileAnUndLiestNichtsGegenprobeGueltigerUrsprungLegtEineAn(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            let invalid = try addInvalidCatalogRow(bed)
            let reads = FavoriteReadLog()
            let bad = await bed.run { bed.ticket(.on, origin: invalid) }
            let outcome = try await bed.set(bad, probe: reads.probe)
            #expect(outcome == .rejected(.deck), "Ergebnis: \(outcome)")
            #expect(try bed.rows().isEmpty, "keine Zeile über einen leeren Anker")
            #expect(reads.all.isEmpty, "die Abweisung steht vor jeder Lesung")
            let again = await bed.run { bed.ticket(.on, origin: invalid) }
            #expect(try await bed.set(again) == .rejected(.deck), "auch ein zweites on legt keine zweite Zeile an")
            #expect(try bed.rows().isEmpty)

            // Gegenprobe: derselbe Katalog samt Zeile mit leerem Anker, gültiger Ursprung.
            #expect(try await bed.tap(.on) == .applied)
            #expect(try bed.rows().count == 1)
        }

        @Test(arguments: TitleForm.allCases)
        func offMitLeeremAnkerLoeschtKeineMitgliederGegenprobeGueltigerUrsprungLoeschtSie(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            let invalid = try addInvalidCatalogRow(bed)
            try bed.anchor("11")
            try bed.anchor("12")
            let before = try bed.snapshot()
            let reads = FavoriteReadLog()
            let bad = await bed.run { bed.ticket(.off, origin: invalid) }
            let outcome = try await bed.set(bad, probe: reads.probe)
            #expect(outcome == .rejected(.deck), "Ergebnis: \(outcome)")
            #expect(try bed.snapshot() == before, "die Mitglieder bleiben bitgleich")
            #expect(reads.all.isEmpty, "die Abweisung steht vor jeder Lesung")

            // Gegenprobe: gültiger Ursprung, sonst gleiche Daten.
            #expect(try await bed.tap(.off) == .applied)
            #expect(try bed.rows().isEmpty)
        }
    }
}
#endif
