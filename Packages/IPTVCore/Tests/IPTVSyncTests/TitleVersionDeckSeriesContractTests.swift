import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P4c-1 (Plan §26.8 C1 bis C6, §26.15 A9): Der Vertrag des Decks gegen das Eintrags-Urteil des Tors
/// (`ContentLockResolver`) für **Xtream-Serien** (Art `.series`), dazu R1: Der Titelstand kennt keine Serieneinstiege.
@MainActor
@Suite struct TitleVersionDeckSeriesContractTests {
    let source = UUID()
    let generation = UUID()
    let container: ModelContainer
    let key = "t:1"

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        container.mainContext.insert(meta)
    }

    private let universe = ["a", "b", "d", "e", "x", "fehlt"]

    private func row(
        _ id: String, group: String?, order: Int = 0, kind: ChannelKind = .series, key: String? = nil, seriesKey: String? = nil
    ) {
        container.mainContext.insert(CachedChannel(
            streamID: id, name: "Serie", groupTitle: group, kind: kind, sourceID: source, seriesKey: seriesKey,
            importOrder: order, generation: generation, titleKey: key ?? self.key
        ))
    }

    private func key(_ title: String, kind: ChannelKind = .series) -> HiddenGroupKey {
        HiddenGroupKey(sourceID: source, kind: kind, groupTitle: title)
    }

    private func enforced(
        locked: Set<String> = [], exempt: Set<String> = [], channels: Set<String> = []
    ) -> ContentLockSnapshot {
        .enforced(ContentLockList(
            locksRecognizedAdult: true, lockedGroups: Set(locked.map { key($0) }), exemptGroups: Set(exempt.map { key($0) }),
            lockedChannels: Set(channels.map { LockedChannelKey(sourceID: source, kind: .series, streamID: $0) })
        )!)
    }

    private func verdict(_ stream: String, _ locks: ContentLockSnapshot) async throws -> ContentLockVerdict {
        try container.mainContext.save()
        let target = ContentLockTarget.channel(LockedChannelKey(sourceID: source, kind: .series, streamID: stream))
        return await ContentLockResolver.make(modelContainer: container).verdict(for: target, snapshot: locks)
    }

    private func deck(_ entry: String, locks: ContentLockSnapshot = .off) async throws -> TitleVersionDeckResult {
        try container.mainContext.save()
        let repository = ChannelCacheRepository.make(modelContainer: container)
        let ref = TitleEntryRef.series(sourceID: source, streamID: entry)
        return try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.titleVersionDeck(entry: ref, locks: locks, userEnabled: true)
        }
    }

    private func ids(_ result: TitleVersionDeckResult) -> [String]? { result.deck?.versions.map(\.streamID) }

    private func world() {
        row("a", group: "Frei", order: 1)
        row("b", group: "Frei", order: 2)
        row("d", group: "Frei", order: 3)
        row("d", group: "Gesperrt", order: 4)
        row("e", group: "Frei", order: 5)
        row("x", group: "Spezial", order: 6)
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .series, groupTitle: "Spezial", channelCount: 10, generation: generation, adultChannelCount: 8
        ))
    }

    /// C1 bis C5: Eine Fassung steht genau dann im Deck, wenn der Resolver sie freigibt.
    @Test(arguments: ["frei", "kategorie", "zweitzeile", "einzelsperre", "leereKategorie", "alles"])
    // swiftlint:disable:next cyclomatic_complexity
    func c1BisC5VertragDeckGegenResolver(scenario: String) async throws {
        world()
        let locks: ContentLockSnapshot
        switch scenario {
        case "kategorie": locks = enforced(locked: ["Frei"])
        case "zweitzeile": locks = enforced(locked: ["Gesperrt"])
        case "einzelsperre": locks = enforced(channels: ["e"])
        case "leereKategorie": locks = enforced(locked: [""])
        case "alles": locks = .lockEverything
        default: locks = enforced(locked: ["Gesperrt"], exempt: ["Spezial", "Gesperrt"])
        }
        if scenario == "leereKategorie" {
            // Eine leere und eine fehlende Kategorie sind derselbe Eimer (Deck und Resolver).
            row("n", group: nil, order: 7)
            row("l", group: "", order: 8)
            #expect(try await verdict("n", locks) == (try await verdict("l", locks)))
            let entry = try await deck("n", locks: locks)
            let free = try await verdict("n", locks) == .allowed
            #expect(free ? ids(entry)?.contains("l") == true : entry == .entryExcluded)
            return
        }
        let entryResult = try await deck("a", locks: locks)
        if scenario == "alles" {
            #expect(entryResult == .entryExcluded)
            for stream in universe { #expect(try await verdict(stream, locks) == .locked, "\(stream)") }
            return
        }
        if scenario == "kategorie" {
            #expect(try await verdict("a", locks) == .locked)
            #expect(entryResult == .entryExcluded)
            return
        }
        let inDeck = Set(ids(entryResult) ?? [])
        for stream in universe {
            let allowed = try await verdict(stream, locks) == .allowed
            #expect(inDeck.contains(stream) == (allowed && stream != "fehlt"), "\(scenario): \(stream)")
        }
    }

    /// C6: Dieselbe Kennung als Film und als Serie sind zwei Ziele; die Film-Sperre trifft die Serie nicht und umgekehrt.
    @Test func c6GleicheKennungAlsFilmUndSerieSperreTrifftNurIhreArt() async throws {
        row("a", group: "Frei", order: 1)
        row("b", group: "Frei", order: 2)
        row("a", group: "FilmGesperrt", order: 1, kind: .vod)
        let filmKey = key("FilmGesperrt", kind: .vod)
        let locks = ContentLockSnapshot.enforced(ContentLockList(
            locksRecognizedAdult: true, lockedGroups: [filmKey], exemptGroups: [], lockedChannels: []
        )!)
        try container.mainContext.save()
        let resolver = ContentLockResolver.make(modelContainer: container)
        let seriesTarget = ContentLockTarget.channel(LockedChannelKey(sourceID: source, kind: .series, streamID: "a"))
        #expect(await resolver.verdict(for: seriesTarget, snapshot: locks) == .allowed)
        #expect(ids(try await deck("a", locks: locks)) == ["a", "b"], "die Filmzeile sperrt die Serie nicht")
    }

    /// A9: Eine Zeile **mit** `seriesKey` (M3U-Zeile) liefert keinen Kandidaten und macht mit einer normalen Zeile
    /// desselben Streams die Zuordnung uneindeutig; ins Sperrurteil gehen alle Zeilen.
    @Test func a9MischfallZeileMitSeriesKeyUndNormaleZeile() async throws {
        row("a", group: "Frei", order: 1)
        row("b", group: "Frei", order: 2)
        row("x", group: "Frei", order: 3)
        row("x", group: "Gesperrt", order: 4, key: "", seriesKey: "sk")
        // Ohne Sperre: „x“ ist nicht eindeutig zugeordnet, also keine Fassung; der Einstieg „x“ gruppiert nicht.
        #expect(ids(try await deck("a")) == ["a", "b"])
        #expect(try await deck("x") == .ungrouped)
        // Mit Sperre der zweiten Gruppe: Das Urteil über „x“ umfasst auch die Zeile mit `seriesKey`.
        let locks = enforced(locked: ["Gesperrt"])
        #expect(try await verdict("x", locks) == .locked)
        #expect(try await deck("x", locks: locks) == .entryExcluded)
        #expect(ids(try await deck("a", locks: locks)) == ["a", "b"])
    }

    /// R1 (§26.2): Der Titelstand kennt keine Serieneinstiege — `.own` ohne Deck-Lesung und ohne Fortschrittsabruf.
    @Test func r1SerieneinstiegImTitelstandIstOwnOhneAbfrage() async throws {
        row("a", group: "Frei", order: 1)
        row("b", group: "Frei", order: 2)
        container.mainContext.insert(WatchProgress(
            streamID: "b", sourceID: source, kind: .series, positionSeconds: 900, durationSeconds: 1_800, finished: false
        ))
        try container.mainContext.save()
        let reads = DeckReadCounter()
        let fetched = DeckReadCounter()
        let repository = ChannelCacheRepository.make(modelContainer: container)
        let reading = try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.titleStand(
                entry: .series(sourceID: source, streamID: "a"), locks: .off, userEnabled: true,
                probe: .init(
                    deck: .init(attemptStarted: { reads.hit() }), progressFetched: { fetched.hit() }
                )
            )
        }
        #expect(reading == .own)
        #expect(reads.value == 0 && fetched.value == 0, "kein Zugriff unter der Fassade")
    }

    @Test func derSerienEinstiegTraegtArtQuelleUndKennung() {
        let entry = TitleEntryRef.series(sourceID: source, streamID: "s")
        #expect(entry.kind == .series && entry.channelStreamID == "s" && entry.sourceID == source)
        #expect(!entry.isFilm && TitleEntryRef.film(sourceID: source, streamID: "s").isFilm)
        #expect(entry != TitleEntryRef.film(sourceID: source, streamID: "s"))
    }
}
