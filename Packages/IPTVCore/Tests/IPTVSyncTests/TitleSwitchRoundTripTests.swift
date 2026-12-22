#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// **Umschalt-Rundlauf** (B-908 P7-4, Plan §31.8 SA1, SA2 b, SA3, §31.2 D): Charakterisierung der gemeinsamen Leser gegen den
/// Nutzerschalter (SA2 a steht im seriellen Stamm, `TitleFavoriteSwitchTests`).
/// Der Schalter steht hier in einer eigenen `UserDefaults`-Suite (nichts Globales); das Lese-Tor ist über die Task-Naht
/// ausdrücklich gebunden (E39 a). Alle Titel und Kennungen sind erfunden.
@MainActor
@Suite struct TitleSwitchRoundTripTests {
    let world: TitleListWorld
    let suiteName = "titleSwitchRoundTrip.\(UUID().uuidString)"

    init() throws {
        world = try TitleListWorld()
        world.version("a", "Alpha")
        world.version("b", "Beta")
        world.version("c", "Gamma", key: "t:2")
        world.favorite("b")
        let progress = WatchProgress(
            streamID: "b", sourceID: world.source, kind: .vod, positionSeconds: 1800, durationSeconds: 6000, finished: false
        )
        TitleWorld.prefill(progress, key: "t:1")
        progress.updatedAt = Date(timeIntervalSince1970: 1_000_000)
        world.container.mainContext.insert(progress)
        try world.save()
    }

    // MARK: - Hilfen

    private func withSwitch<T>(_ body: (UserDefaults) async throws -> T) async rethrows -> T {
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        return try await body(defaults)
    }

    /// Die fünf Leser, **namentlich**: Fassungsstapel, Titelstand, Favoriten-Titelliste, Such-Titelliste und die Identitäten der
    /// eigenen Klammer (`TitleListAnchors.channels`). Jeder gibt eine Zeichenkette seines Ergebnisses zurück.
    private func readers(_ defaults: UserDefaults, gateOpen: Bool = true) async throws -> [String: String] {
        try world.save()
        let repository = ChannelCacheRepository.make(modelContainer: world.container)
        let source = world.source
        return try await TitleGroupingReadGate.$testOverride.withValue(gateOpen) {
            let mode = TitleListMode.current(defaults: defaults)
            let enabled = TitleGroupingUserSetting.isEnabled(in: defaults)
            var out: [String: String] = [:]
            let entry = TitleEntryRef.film(sourceID: source, streamID: "a")
            let deck = try await repository.titleVersionDeck(entry: entry, locks: .off, userEnabled: enabled)
            out["titleVersionDeck"] = deck.deck.map { $0.versions.map(\.streamID).joined(separator: ",") } ?? "ungrouped"
            out["Titelstand"] = "\(try await repository.titleStand(entry: entry, locks: .off, userEnabled: enabled))"
            let favorites = try await repository.favoriteTitleListing(kind: .vod, sourceID: source, locks: .off, mode: mode)
            out["Favoriten-Titelliste"] = "\(favorites)"
            let search = try await world.search(mode: mode)
            out["Such-Titelliste"] = search.movies.map(\.streamID).joined(separator: ",") + "|mark=\(search.hiddenMark != nil)"
            let anchors = try world.channels([.stored("a"), .stored("b"), .stored("c", "t:2")], mode: mode)
            out["Identitäten"] = anchors.identities.map { "\($0.key)=\($0.value.titleKey)" }.sorted().joined(separator: ",")
            return out
        }
    }

    /// Alle gespeicherten Zeilen, die ein Leser berühren könnte, als Zeichenkette (frischer Kontext, keine Zwischenspeicherung).
    private func fingerprint() throws -> String {
        let context = ModelContext(world.container)
        let channels = try context.fetch(FetchDescriptor<CachedChannel>(sortBy: [SortDescriptor(\.streamID)])).map {
            "\($0.streamID)|\($0.name)|\($0.titleKey)|\($0.groupTitle ?? "-")|\(String(describing: $0.generation))|\($0.importOrder)"
        }
        let progress = try context.fetch(FetchDescriptor<WatchProgress>(sortBy: [SortDescriptor(\.streamID)])).map {
            "\($0.streamID)|\($0.titleKey ?? "-")|\($0.positionSeconds)|\($0.finished)|\($0.hiddenFromContinueWatching)|\($0.updatedAt.timeIntervalSince1970)"
        }
        let favorites = try context.fetch(FetchDescriptor<FavoriteChannel>(sortBy: [SortDescriptor(\.channelStreamID)])).map {
            "\($0.channelStreamID)|\($0.titleKey ?? "-")|\($0.addedAt.timeIntervalSince1970)|\($0.seriesKey ?? "-")"
        }
        let metas = try context.fetch(FetchDescriptor<CachedSourceMeta>()).map {
            "\($0.titleKeyVersion(for: .vod))|\($0.titleKeyVersion(for: .series))"
        }
        return (channels + ["--"] + progress + ["--"] + favorites + ["--"] + metas).joined(separator: "\n")
    }

    // MARK: - SA1

    /// SA1 (Charakterisierung): Rundlauf aus, an, aus über **fünf** gemeinsame Leser, die die Betriebsart oder `userEnabled` des
    /// Schalters erhalten (Fassungsstapel, Titelstand, Favoriten-Titelliste, Such-Titelliste, Identitäten der eigenen Klammer).
    /// Bewiesen ist: Aus ist bei diesen Lesern wertgleich zu „Lese-Tor zu“, an gleicht dem Stand davor, an und aus unterscheiden
    /// sich, und die **ausgewählten Felder** von Katalogzeilen, Fortschritt, Favoriten und Stempel bleiben unverändert. **Nicht**
    /// bewiesen ist die Anbindung der App-Aufrufer (Bühne, Trend, Top Shelf, Raster, Zähler) an den Schalter und die Bitgleichheit
    /// vollständiger Zeilen. Rot, wenn einer dieser Leser eine der verglichenen Felder schreibt.
    @Test func sa1RundlaufAusAnAusIstWertgleichUndSchreibtNichts() async throws {
        let before = try fingerprint()
        try await withSwitch { defaults in
            TitleGroupingUserSetting.setEnabled(true, in: defaults)
            let closedGate = try await readers(defaults, gateOpen: false)
            TitleGroupingUserSetting.setEnabled(true, in: defaults)
            let on = try await readers(defaults)
            TitleGroupingUserSetting.setEnabled(false, in: defaults)
            let off = try await readers(defaults)
            TitleGroupingUserSetting.setEnabled(true, in: defaults)
            let onAgain = try await readers(defaults)
            TitleGroupingUserSetting.setEnabled(false, in: defaults)
            let offAgain = try await readers(defaults)

            #expect(Set(on.keys) == ["titleVersionDeck", "Titelstand", "Favoriten-Titelliste", "Such-Titelliste", "Identitäten"])
            for name in on.keys.sorted() {
                #expect(off[name] == closedGate[name], "\(name): aus ist wertgleich zu „Lese-Tor zu“")
                #expect(on[name] != off[name], "\(name): an und aus unterscheiden sich")
                #expect(onAgain[name] == on[name], "\(name): an gleicht dem Stand davor")
                #expect(offAgain[name] == off[name], "\(name): aus gleicht dem ersten Aus")
            }
        }
        let after = try fingerprint()
        #expect(after == before, "kein Leser hat eine Zeile geändert")
    }

    // MARK: - SA2

    /// SA2 (b), Charakterisierung (E19 a): „Aus Weiterschauen entfernen“ ist ein Unterdrücker in der Faltung. Bei „an“ verbraucht
    /// er die Identität des Titels, die ältere offene Fassung erscheint nicht; bei „aus“ gibt es keine Identität, und die anderen
    /// Fassungen erscheinen wieder; bei erneutem „an“ fehlen sie wieder. Die gespeicherten Zeilen bleiben bitgleich.
    @Test func sa2bAusWeiterschauenEntfernenFaltetNurBeiAn() async throws {
        let before = try fingerprint()
        try await withSwitch { defaults in
            // Jüngster zuerst: Fassung a ist „entfernt“ (Unterdrücker), Fassung b ist offen.
            let rows: [(stream: String, state: TitleContinueFold.State)] = [("a", .done), ("b", .open)]
            @MainActor func cards(_ enabled: Bool) async throws -> [String] {
                TitleGroupingUserSetting.setEnabled(enabled, in: defaults)
                let mode = TitleGroupingReadGate.$testOverride.withValue(true) { TitleListMode.current(defaults: defaults) }
                let reading = try await TitleGroupingReadGate.$testOverride.withValue(true) { () async throws -> TitleListAnchors.Reading in
                    try world.channels([.stored("a"), .stored("b")], mode: mode)
                }
                var folder = TitleContinueFold.Folder()
                return rows.compactMap { folder.take(identity: reading.identities[$0.stream], state: $0.state) ? $0.stream : nil }
            }
            let firstOn = try await cards(true)
            let off = try await cards(false)
            let secondOn = try await cards(true)
            #expect(firstOn.isEmpty, "an: der entfernte Titel fehlt mit allen Fassungen")
            #expect(off == ["b"], "aus: die andere Fassung erscheint wieder")
            #expect(secondOn.isEmpty, "wieder an: sie fehlt wieder")
        }
        let after = try fingerprint()
        #expect(after == before)
    }

    // MARK: - SA3

    /// SA3: Die Flächen laden beim Wechsel neu (Bestand), ohne zu schreiben: Der Schalter erreicht die Lesebetriebsart nur über
    /// `TitleListMode.current` (Lese-Tor und Schalter, jeweils einmal gelesen). Ein Wechsel ändert das Ergebnis, nicht die
    /// Zeilen; die Betriebsart „an“ trägt das Tor der Lesung mit (Schlüssel der Läufe).
    @Test func sa3BetriebsartFolgtDemSchalterOhneZuSchreiben() async throws {
        let before = try fingerprint()
        withSwitchSync { defaults in
            TitleGroupingReadGate.$testOverride.withValue(true) {
                TitleGroupingUserSetting.setEnabled(true, in: defaults)
                let on = TitleListMode.current(defaults: defaults)
                TitleGroupingUserSetting.setEnabled(false, in: defaults)
                let off = TitleListMode.current(defaults: defaults)
                #expect(on.isGrouping && !off.isGrouping)
                #expect(on.gate == off.gate, "dasselbe Tor, nur der Schalter wechselt")
            }
            TitleGroupingReadGate.$testOverride.withValue(false) {
                TitleGroupingUserSetting.setEnabled(true, in: defaults)
                #expect(!TitleListMode.current(defaults: defaults).isGrouping, "Lese-Tor zu: auch bei „an“ nicht gebündelt")
            }
        }
        let after = try fingerprint()
        #expect(after == before)
    }

    private func withSwitchSync(_ body: (UserDefaults) -> Void) {
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        body(defaults)
    }
}
#endif
