import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P4c-2 (Plan §26.8 D10 bis D12, §26.15 A5 und A9): der Verzeichnis-Deck-Leser
/// (`ChannelCacheRepository.seriesDirectoryDeck`): der Vertrag gegen das Gruppen-Urteil des Tors
/// (`ContentLockTarget.group`).
@MainActor
@Suite struct SeriesDirectoryDeckContractTests: DirectoryDeckWorld {
    let source = UUID()
    let generation = UUID()
    let container: ModelContainer
    let key = "n:serie|2020"

    init() throws {
        container = try Self.makeWorldContainer(source: source, generation: generation)
    }

    // MARK: - D10: Vertrag gegen das Gruppen-Urteil des Tors

    @Test(arguments: ["frei", "gesperrt", "erkanntFrei", "erkanntGesperrt", "alles", "keineGruppe"])
    func d10VertragDeckGegenGruppenUrteilDesTors(scenario: String) async throws {
        let groups: [String?] = ["Frei", "Gesperrt", "Spezial", nil]
        for (index, group) in groups.enumerated() { dir("s\(index)", group: group, order: index) }
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .series, groupTitle: "Spezial", channelCount: 10, generation: generation,
            adultChannelCount: 8
        ))
        let locks: ContentLockSnapshot
        switch scenario {
        case "gesperrt": locks = enforced(locked: ["Gesperrt"])
        case "erkanntFrei": locks = enforced(exempt: ["Spezial"])
        case "erkanntGesperrt": locks = enforced()
        case "alles": locks = .lockEverything
        case "keineGruppe": locks = enforced(locked: [""])
        default: locks = .off
        }
        for (index, group) in groups.enumerated() {
            let gate = try await verdict(group, locks)
            let result = try await deck("s\(index)", group: group, locks: locks)
            if gate == .locked {
                #expect(result == .entryExcluded, "\(scenario): Gruppe \(group ?? "-") gesperrt, Deck muss ausschließen")
                continue
            }
            let inDeck = Set(result.deck?.versions.compactMap(\.groupTitle) ?? [])
            #expect(result.deck != nil, "\(scenario): Gruppe \(group ?? "-") frei")
            for other in groups.compactMap({ $0 }) {
                let otherAllowed = try await verdict(other, locks) == .allowed
                #expect(inDeck.contains(other) == otherAllowed, "\(scenario): \(other)")
            }
            let hasNone = result.deck?.versions.contains { $0.groupTitle == nil } ?? false
            #expect(hasNone == (try await verdict(nil, locks) == .allowed), "\(scenario): ohne Gruppe")
        }
    }

    @Test func gesperrteGruppeSchliesstAuchBeiVeraltetemStempelAus() async throws {
        dir("a", group: "Gesperrt", order: 1)
        dir("b", group: "Frei", order: 2)
        try meta().seriesDirectoryTitleKeyVersion = 0
        #expect(try await deck("a", group: "Gesperrt", locks: enforced(locked: ["Gesperrt"])) == .entryExcluded)
        #expect(try await deck("b", group: "Frei", locks: enforced(locked: ["Gesperrt"])) == .ungrouped)
    }

    /// A9, Verzeichnisfall: Kanalzeilen der Art `.series` (Xtream oder M3U-Folgen) mit derselben Kennung
    /// ändern weder Deck noch Urteil; das Tor der Seite ist die Gruppe der Verzeichniszeile.
    @Test func a9KanalzeilenDerSerieAendernDasVerzeichnisDeckNicht() async throws {
        dir("a", group: "Frei", order: 1)
        dir("b", group: "Frei", order: 2)
        container.mainContext.insert(CachedChannel(
            streamID: "ep1", name: "Folge", groupTitle: "Gesperrt", kind: .series, sourceID: source,
            seriesKey: "a", importOrder: 1, generation: generation, titleKey: key
        ))
        container.mainContext.insert(CachedChannel(
            streamID: "x", name: "Serie", groupTitle: "Gesperrt", kind: .series, sourceID: source,
            importOrder: 2, generation: generation, titleKey: key
        ))
        let locks = enforced(locked: ["Gesperrt"])
        #expect(try await verdict("Frei", locks) == .allowed)
        #expect(ids(try await deck("a", group: "Frei", locks: locks)) == ["Frei/a", "Frei/b"])
    }

    @Test func nurDieQuelleDesEinstiegsZaehlt() async throws {
        let other = UUID()
        dir("a", group: "G", order: 1)
        container.mainContext.insert(CachedSeries(
            sourceID: other, groupTitle: "G", seriesKey: "a", displayTitle: "Fremd", importOrder: 1,
            generation: generation, titleKey: key
        ))
        #expect(ids(try await deck("a", group: "G")) == ["G/a"])
    }

    @Test func einVerzeichnisEinstiegHatKeineStreamKennungUndLiestKeinKanalDeck() async throws {
        let entry = TitleEntryRef.directory(ref("a", group: "G"))
        #expect(entry.channelStreamID == nil && entry.kind == .series && !entry.isFilm && entry.sourceID == source)
        #expect(entry != TitleEntryRef.series(sourceID: source, streamID: "a"))
        try container.mainContext.save()
        let repository = ChannelCacheRepository.make(modelContainer: container)
        let calls = DeckReadCounter()
        let result = try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.titleVersionDeck(
                entry: entry, locks: .off, userEnabled: true, probe: .init(attemptStarted: { calls.hit() })
            )
        }
        #expect(result == .ungrouped && calls.value == 0)
        let stand = try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.titleStand(entry: entry, locks: .off, userEnabled: true)
        }
        #expect(stand == .own)
    }
}
