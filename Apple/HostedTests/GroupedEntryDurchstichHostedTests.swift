import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P4e-1 (Plan §28.8 E1): der Durchstich ohne Attrappen am Leser. Wahl „B“ geschrieben über den echten
/// Schreiber, danach liest der echte Leser des gruppierten Einstiegs und die Vorauswahl der App öffnet B.
@MainActor
@Suite struct GroupedEntryDurchstichHostedTests {
    @Test func e1WahlBZurueckTippOeffnetB() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let (sourceID, generation) = (UUID(), UUID())
        let context = ModelContext(container)
        let source = Source(kind: .m3uURL, displayName: "Test")
        source.id = sourceID
        context.insert(source)
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        context.insert(meta)
        for (index, id) in ["a", "b"].enumerated() {
            context.insert(CachedChannel(
                streamID: id, name: "Film \(id)", groupTitle: "Frei", kind: .vod, sourceID: sourceID,
                importOrder: index, generation: generation, titleKey: "t:1"
            ))
        }
        try context.save()
        let candidates = GroupedEntryCandidates.film(["a", "b"].map {
            CachedChannelSnapshot(streamID: $0, name: "Film \($0)", groupTitle: "Frei", kind: .vod, sourceID: sourceID, titleKey: "t:1")
        })
        let previous = UserDefaults.standard.object(forKey: TitleGroupingReadGate.debugKey) as? Bool
        defer { TitleGroupingReadGate.setDebugOverride(previous) }
        TitleGroupingReadGate.setDebugOverride(true)

        func landing() async -> String? {
            guard let result = await GroupedEntryReading.live(container: container, locks: .off, candidates: candidates),
                  case .channel(let row)? = GroupedEntryPick.resolve(result, preferredLanguages: [])
            else { return nil }
            return row.streamID
        }
        #expect(await landing() == "a", "ohne gemerkte Fassung: Position")
        try await TitleVersionChoiceStore.make(modelContainer: container).remember(
            scope: .init(sourceID: sourceID, kind: .vod, titleKey: "t:1"), anchor: .stream("b"), chosenAt: Date()
        )
        #expect(await landing() == "b", "nach der Wahl von B öffnet der Tipp B")
        TitleGroupingReadGate.setDebugOverride(false)
        #expect(await landing() == nil, "Tor zu: kein Ziel aus dem Leser")
    }

    /// Der Fall aus der Sichtprüfung: M3U-Film in zwei Gruppen („Filme“, „Movies EN“), der Bühnenplatz trägt nur
    /// die Fassung „Filme“. Gewählt wird über den echten Schreibweg der Seite (`VersionRemembering.live`), danach liest
    /// der echte Leser mit dem **einzelnen** Kandidaten: Er muss die gemerkte Fassung liefern.
    @Test func m3uFilmInZweiGruppenGemerkteFassungGewinntBeiEinzelnemKandidaten() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let (sourceID, generation) = (UUID(), UUID())
        let context = ModelContext(container)
        let source = Source(kind: .m3uURL, displayName: "Test")
        source.id = sourceID
        context.insert(source)
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        context.insert(meta)
        for (index, group) in ["Filme", "Movies EN"].enumerated() {
            context.insert(CachedChannel(
                streamID: "s\(index)", name: "Moonlit Platform (2020)", groupTitle: group, kind: .vod, sourceID: sourceID,
                importOrder: index, generation: generation, titleKey: "t:moonlit"
            ))
        }
        try context.save()
        let previous = UserDefaults.standard.object(forKey: TitleGroupingReadGate.debugKey) as? Bool
        defer { TitleGroupingReadGate.setDebugOverride(previous) }
        TitleGroupingReadGate.setDebugOverride(true)
        let stagePlace = GroupedEntryCandidates.film([CachedChannelSnapshot(
            streamID: "s0", name: "Moonlit Platform (2020)", groupTitle: "Filme", kind: .vod, sourceID: sourceID,
            titleKey: "t:moonlit"
        )])
        // Die Wahl „Movies EN“ über den Schreibweg der Seite.
        VersionRemembering.live(
            container, .init(sourceID: sourceID, kind: .vod, titleKey: "t:moonlit"), .stream("s1"), Date(),
            TitleGroupingReadGate.snapshot
        )
        var written = false
        for _ in 0..<10_000 where !written {
            written = ((try? ModelContext(container).fetchCount(FetchDescriptor<TitleVersionChoice>())) ?? 0) == 1
            if !written { await Task.yield() }
        }
        #expect(written, "der Schreiber hat unter dem Debug-Tor geschrieben")
        // Kippt der Nutzerschalter nach dem Tipp, gilt die beim Tipp erfasste Betriebsart; der Leser
        // rechnet ihn nicht erneut mit.
        let defaults = UserDefaults.standard
        let previousSetting = defaults.object(forKey: TitleGroupingUserSetting.key) as? Bool
        TitleGroupingUserSetting.setEnabled(false)
        defer { previousSetting.map { TitleGroupingUserSetting.setEnabled($0) } ?? TitleGroupingUserSetting.reset() }
        let result = try #require(await GroupedEntryReading.live(container: container, locks: .off, candidates: stagePlace))
        guard case .channels(_, let remembered, _) = result else { Issue.record("erwartet: Deck"); return }
        #expect(remembered == "s1", "Scope und Anker beim Schreiben und Lesen stimmen überein")
        guard case .channel(let row)? = GroupedEntryPick.resolve(result, preferredLanguages: ["de-DE"]) else {
            Issue.record("erwartet: Ziel"); return
        }
        #expect(row.streamID == "s1", "die gemerkte Fassung gewinnt vor Sprache und Position")
    }
}
