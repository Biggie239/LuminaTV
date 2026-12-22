#if DEBUG
import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P5b-3a (Plan §29.23.5 TB1 bis TB4, Korrekturen D3 und D4): Die Titelmutation gegen die beiden Migrationsstufen
/// (P5b-M) und gegen eine Zustellung, die am Tor vorbei schreibt.
///
/// **Drei Fälle (D4):** (1) reguläres Xtream bleibt ein Stream-Favorit, Stufe 1 und 2 finden keinen Serienschlüssel (TB3b);
/// (2) reguläres M3U: `off` kann eine migrierte Zeile mit Rückverweis erfassen (TB1, TB2); (3) inkonsistentes Xtream
/// (ein Katalog mit Serienschlüssel an einer Xtream-Serienzeile): Stufe 1, dann Stufe 2 schreiben die Zeile um, sie ist danach
/// kein Mitglied mehr (TB3a). TB4a bis TB4c sind **lokale Charakterisierung** des Restfensters aus E8 (Plan §29.23.1), keine
/// Wächter, und sagen nichts über CloudKit.
///
/// **Ordnung am Tor** (TB1, TB2): ein fremder Halter, dann die Aufrufe in fester Folge; belegt über `state(sourceID:)`, nie
/// über Zeit. Die Suite hängt im seriellen Stamm der Stempel-Suiten.
extension WatchProgressTitleStamp {
    @Suite("Titel-Favorit Serie, Migration und Zustellung (B-908 P5b-3a)") struct TitleFavoriteSeriesBorder {
        // MARK: - Hilfen

        /// Wartet, bis genau `count` Aufrufer am Nutzerdatentor der Quelle warten.
        private func awaitWaiting(_ count: Int, source: UUID) async {
            for _ in 0..<5_000 {
                if await SourceWriteGate.syncedUserData.state(sourceID: source).waiting == count { return }
                try? await Task.sleep(for: .milliseconds(1))
            }
            Issue.record("am Tor warten nicht \(count) Aufrufer")
        }

        /// Ein Katalogeintrag, den die Migration auflöst (`kind .series` mit Serienschlüssel).
        private func catalogEpisode(_ bed: FavoriteBed, stream: String, seriesKey: String, group: String) throws {
            let context = ModelContext(bed.container)
            context.insert(CachedChannel(
                streamID: stream, name: "Folge", groupTitle: group, kind: .series, sourceID: bed.source,
                seriesKey: seriesKey, generation: bed.generation
            ))
            try context.save()
        }

        private func setBackReference(_ id: UUID, _ stream: String, in bed: FavoriteBed) throws {
            let context = ModelContext(bed.container)
            let row = try #require(try context.fetch(FetchDescriptor<FavoriteChannel>()).first { $0.id == id })
            row.migratedFromStreamID = stream
            try context.save()
        }

        /// Die Bühne der M3U-Serie mit gesperrter Gruppe „G12“, einer migrierten Zeile (Rückverweis „E1“, Anker „G11“) und
        /// einer gewöhnlichen Mitgliedszeile auf „G11“. Der Katalog führt „E1“ jetzt in „G12“: Stufe 2 zöge die Zeile dorthin.
        private func migratedWorld() throws -> (bed: FavoriteBed, migrated: UUID) {
            let source = UUID()
            let bed = try FavoriteBed(
                source: source, lock: FavoriteBed.locked(versions: ["12"], form: .directory, source: source), form: .directory
            )
            let migrated = try bed.anchor("11")
            try setBackReference(migrated, "E1", in: bed)
            try bed.anchor("11")
            try catalogEpisode(bed, stream: "E1", seriesKey: FavoriteBed.directoryKey, group: FavoriteBed.group(of: "12"))
            return (bed, migrated)
        }

        // MARK: - TB1, TB2: Stufe 2 gegen die Mutation, am Tor

        @Test func tb1Stufe2VorDerMutationZiehtDieMitgliedszeileAufEineGesperrteGruppeUndOffLaesstSieBitgleich() async throws {
            let (bed, migrated) = try migratedWorld()
            let repository = FavoriteRepository.make(modelContainer: bed.container)
            let before = try #require(try bed.snapshot().first { $0.id == migrated })
            let ticket = await bed.run { bed.ticket(.off, stream: "11") }
            let holder = await bed.holdGate()
            let stage2 = Task { try await repository.refreshMigratedSeriesFavorites(sourceID: bed.source) }
            await awaitWaiting(1, source: bed.source)
            let mutation = Task { try await bed.set(ticket) }
            await awaitWaiting(2, source: bed.source)
            await holder.release.open()
            _ = try await holder.task.value
            #expect(try await stage2.value == 1, "Stufe 2 war zuerst am Tor und hat die Zeile umgezogen")
            #expect(try await mutation.value == .applied, "die gewöhnliche Mitgliedszeile ist gelöscht")

            let rows = try bed.snapshot()
            #expect(rows.map(\.id) == [migrated], "nur die umgezogene Zeile bleibt")
            let after = try #require(rows.first)
            #expect(after.group == FavoriteBed.group(of: "12"), "frisch gelesen: Der neue Anker liegt außerhalb des freien Decks")
            #expect(after.stream == before.stream && after.source == before.source && after.kind == before.kind)
            #expect(after.key == before.key && after.seriesKey == before.seriesKey && after.addedAt == before.addedAt)
            #expect(after.migratedFrom == "E1", "bitgleich bis auf den Umzug, den Stufe 2 geschrieben hat")
        }

        @Test func tb2MutationVorStufe2LaesstStufe2KeineZeileNeuErzeugen() async throws {
            let (bed, _) = try migratedWorld()
            let repository = FavoriteRepository.make(modelContainer: bed.container)
            let ticket = await bed.run { bed.ticket(.off, stream: "11") }
            let holder = await bed.holdGate()
            let mutation = Task { try await bed.set(ticket) }
            await awaitWaiting(1, source: bed.source)
            let stage2 = Task { try await repository.refreshMigratedSeriesFavorites(sourceID: bed.source) }
            await awaitWaiting(2, source: bed.source)
            await holder.release.open()
            _ = try await holder.task.value
            #expect(try await mutation.value == .applied, "beide Mitgliedszeilen, auch die migrierte, sind gelöscht")
            #expect(try await stage2.value == 0, "Stufe 2 findet keinen Kandidaten mehr")
            #expect(try bed.rows().isEmpty, "keine Zeile entsteht neu")
        }

        // MARK: - TB3: Stufe 1 an der Xtream-Form

        /// Inkonsistenter Katalog (D4, dritter Fall): Der Favorit „11“ war ein regulärer Stream-Favorit und Mitglied. Ein
        /// späterer Import führt die Folge „11“ mit Serienschlüssel; sie verlässt damit das Deck der Xtream-Serie. Stufe 1
        /// schreibt die Stream-Zeile um (Anker leer, Rückverweis gesetzt), danach zieht Stufe 2 sie auf ein geändertes Ziel.
        /// In beiden Zuständen ist sie kein Mitglied des Decks, und `off` lässt sie bitgleich.
        @Test func tb3aStufe1UndStufe2SchreibenEineXtreamZeileUmUndSieIstKeinMitgliedMehr() async throws {
            let bed = try FavoriteBed(form: .xtream)
            let repository = FavoriteRepository.make(modelContainer: bed.container)
            let row = try bed.anchor("11")
            let before = try await bed.favoriteDeck(entry: "11")
            #expect(TitleFavoriteMembership.isFavorite(rows: try bed.rows(), deck: before), "vorher ein Mitglied")
            let context = ModelContext(bed.container)
            for channel in try context.fetch(FetchDescriptor<CachedChannel>()) where channel.streamID == "11" {
                channel.seriesKey = "serie-x"
            }
            try context.save()

            #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: bed.source) == 1, "Stufe 1 schreibt um")
            let rewritten = try #require(try bed.snapshot().first { $0.id == row })
            #expect(rewritten.stream.isEmpty && rewritten.seriesKey == "serie-x" && rewritten.migratedFrom == "11")
            let deck = try await bed.favoriteDeck(entry: "12")
            #expect(!TitleFavoriteMembership.isFavorite(rows: try bed.rows(), deck: deck), "kein Mitglied mehr")
            #expect(try await bed.tap(.off, stream: "12") == .unchanged)
            #expect(try bed.snapshot() == [rewritten], "off lässt die umgeschriebene Zeile bitgleich")

            // Zweiter Lauf, geändertes Ziel: Der Katalog führt die Folge jetzt unter anderem Schlüssel und anderer Gruppe.
            let again = ModelContext(bed.container)
            for channel in try again.fetch(FetchDescriptor<CachedChannel>()) where channel.streamID == "11" {
                channel.seriesKey = "serie-y"
                channel.groupTitle = "Neu"
            }
            try again.save()
            #expect(try await repository.refreshMigratedSeriesFavorites(sourceID: bed.source) == 1, "Stufe 2 zieht auf das neue Ziel")
            let moved = try #require(try bed.snapshot().first { $0.id == row })
            #expect(moved.seriesKey == "serie-y" && moved.group == "Neu" && moved.stream.isEmpty)
            let deckAfter = try await bed.favoriteDeck(entry: "12")
            #expect(!TitleFavoriteMembership.isFavorite(rows: try bed.rows(), deck: deckAfter))
            #expect(try await bed.tap(.off, stream: "12") == .unchanged)
            #expect(try bed.snapshot() == [moved], "auch nach dem zweiten Lauf bitgleich")
        }

        @Test func tb3bEineXtreamZeileOhneSerienschluesselImKatalogBleibtStreamFavoritUndOffLoeschtSie() async throws {
            let bed = try FavoriteBed(form: .xtream)
            let repository = FavoriteRepository.make(modelContainer: bed.container)
            try bed.anchor("11")
            #expect(try await repository.migrateLegacyEpisodeFavorites(sourceID: bed.source) == 0, "Stufe 1 findet nichts")
            #expect(try await repository.refreshMigratedSeriesFavorites(sourceID: bed.source) == 0)
            let deck = try await bed.favoriteDeck()
            #expect(TitleFavoriteMembership.isFavorite(rows: try bed.rows(), deck: deck))
            #expect(try await bed.tap(.off) == .applied)
            #expect(try bed.rows().isEmpty)
        }

        // MARK: - TB4: Zustellung am Tor vorbei (lokale Charakterisierung)

        /// Der Zweitkontext quittiert seinen Eingriff: Abfrage, Änderung und Speichern gelingen, und der Datensatz wird danach in
        /// einem frischen Kontext bestätigt. Ein Fehler oder ein ausbleibender Eingriff steht als Eintrag im Protokoll (nie still).
        private static func secondContext(_ log: FavoriteTestLog, _ work: () throws -> Bool) {
            do { log.add(try work() ? "bestätigt" : "unbestätigt") } catch { log.add("Fehler: \(error)") }
        }

        /// Der Datensatz `id`, frisch aus einem neuen Kontext gelesen (als Wert, nicht als Modell eines beendeten Kontexts).
        private static func freshRow(_ id: UUID, in bed: FavoriteBed) throws -> FavoriteBed.RowValue? {
            try ModelContext(bed.container).fetch(FetchDescriptor<FavoriteChannel>()).first { $0.id == id }.map(FavoriteBed.RowValue.init)
        }

        /// **Restfenster E8, kein Wächter:** Ein zweiter Kontext ändert nach der Mitgliederlesung den Anker der Mitgliedszeile.
        /// Beobachtet wird das lokale Verhalten (wie Durchstich K auf einem Datei-Store): Das Löschen gewinnt, das Speichern
        /// wirft nicht. Wirft es, ist das ein Stopp (Plan §29.23.13), nicht dieser Test zu ändern.
        @Test(arguments: TitleForm.series) func tb4aEinNachDerLesungGeaenderterAnkerDasLoeschenGewinnt(_ form: TitleForm) async throws {
            let disk = try FavoriteDiskBed(form: form)
            defer { disk.tearDown() }
            let bed = disk.bed
            let row = try bed.anchor("11")
            let log = FavoriteTestLog()
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterMembers = {
                Self.secondContext(log) {
                    let context = ModelContext(bed.container)
                    guard let other = try context.fetch(FetchDescriptor<FavoriteChannel>()).first(where: { $0.id == row }) else {
                        return false
                    }
                    other.seriesKey = "anker-fremd"
                    other.seriesGroupTitle = "Anderswo"
                    other.channelStreamID = ""
                    try context.save()
                    // Frisch bestätigen: genau dieser Datensatz trägt jetzt den fremden Anker.
                    let fresh = try Self.freshRow(row, in: bed)
                    return fresh?.seriesKey == "anker-fremd" && fresh?.group == "Anderswo" && fresh?.stream == ""
                }
            }
            let outcome = try await bed.tap(.off, probe: probe)
            #expect(log.all == ["bestätigt"], "der Zweitkontext hat den Anker nachweislich verschoben: \(log.all)")
            #expect(outcome == .applied, "das Speichern wirft nicht")
            #expect(try bed.rows().isEmpty, "das Löschen gewinnt gegen den fremd geänderten Anker")
        }

        @Test(arguments: TitleForm.series) func tb4bEineNachDerLesungEingefuegteFremdeMitgliedszeileBleibtNachOffStehen(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            try bed.anchor("11")
            let log = FavoriteTestLog()
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterMembers = {
                Self.secondContext(log) {
                    let inserted = try bed.anchor("12")
                    return try Self.freshRow(inserted, in: bed) != nil
                }
            }
            let outcome = try await bed.tap(.off, probe: probe)
            #expect(log.all == ["bestätigt"], "der Zweitkontext hat die Zeile nachweislich eingefügt: \(log.all)")
            #expect(outcome == .applied)
            #expect(try bed.anchors() == ["12"], "gelöscht wird nur, was gelesen wurde")
        }

        @Test(arguments: TitleForm.series) func tb4cEineNachDerLesungGeloeschteMitgliedszeileLaesstOffOhneFehlzustandEnden(_ form: TitleForm) async throws {
            let bed = try FavoriteBed(form: form)
            let first = try bed.anchor("11")
            try bed.anchor("12")
            let log = FavoriteTestLog()
            var probe = FavoriteRepository.TitleFavoriteProbe()
            probe.afterMembers = {
                Self.secondContext(log) {
                    let context = ModelContext(bed.container)
                    guard let row = try context.fetch(FetchDescriptor<FavoriteChannel>()).first(where: { $0.id == first }) else {
                        return false
                    }
                    context.delete(row)
                    try context.save()
                    // Frisch bestätigen: genau dieser Datensatz ist weg.
                    return try Self.freshRow(first, in: bed) == nil
                }
            }
            let outcome = try await bed.tap(.off, probe: probe)
            #expect(log.all == ["bestätigt"], "der Zweitkontext hat die Zeile nachweislich vorher gelöscht: \(log.all)")
            #expect(outcome == .applied)
            #expect(try bed.rows().isEmpty)
            #expect(try await bed.tap(.on) == .applied, "kein Fehlzustand: der nächste Tipp läuft normal")
            #expect(try bed.rows().count == 1)
        }
    }
}

#endif
