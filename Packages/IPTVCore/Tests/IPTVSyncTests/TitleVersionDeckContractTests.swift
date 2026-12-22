import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P4a, Grenzliste 29: Der Vertrag des Decks gegen das Eintrags-Urteil des Tors
/// (`ContentLockResolver`) — dieselben Fälle, beide Seiten. Eine Fassung steht genau dann im Deck, wenn
/// der Resolver sie freigibt: Dublette in gesperrter Kategorie, Einzelsperre, erkannte
/// Erwachsenen-Kategorie, Freigabe, fehlende Zeile, „alles gesperrt". **Geltungsbereich:** gespeicherte
/// Katalogzeilen und derselbe Sperrstand; Art und Stream-Kennung bilden zusammen den Schlüssel.
@MainActor
@Suite struct TitleVersionDeckContractTests: DeckTestWorld {
    let source = UUID()
    let generation = UUID()
    let container: ModelContainer
    let key = "t:1"

    init() throws {
        container = try Self.makeWorldContainer(source: source, generation: generation)
    }

    private let universe = ["a", "b", "d", "e", "x", "fehlt"]

    /// Die Bühne des Vertrags: ein freier Einstieg, eine Dublette in gesperrter Kategorie, ein einzeln
    /// gesperrter Stream, ein Stream einer erkannten Erwachsenen-Kategorie, ein nicht vorhandener Stream.
    func contractWorld() {
        row("a", group: "Frei", order: 1)
        row("b", group: "Frei", order: 2)
        row("d", group: "Frei", order: 3)
        row("d", group: "Gesperrt", order: 4)
        row("e", group: "Frei", order: 5)
        row("x", group: "Spezial", order: 6)
        groupRow("Spezial", count: 10, adult: 8)
    }

    func verdict(_ stream: String, _ locks: ContentLockSnapshot) async throws -> ContentLockVerdict {
        try container.mainContext.save()
        let target = ContentLockTarget.channel(LockedChannelKey(sourceID: source, kind: .vod, streamID: stream))
        return await ContentLockResolver.make(modelContainer: container).verdict(for: target, snapshot: locks)
    }

    /// Ein Stream steht genau dann im Deck, wenn der Resolver ihn freigibt (bei freiem Einstieg).
    @Test(arguments: [
        "dublette", "einzelsperre", "erwachsene", "freigabe", "alles"
    ])
    func vertragDeckGegenResolver(scenario: String) async throws {
        contractWorld()
        let locks: ContentLockSnapshot
        switch scenario {
        case "dublette": locks = enforced(locked: ["Gesperrt"])
        case "einzelsperre": locks = enforced(channels: ["e"])
        case "erwachsene": locks = enforced()
        case "freigabe": locks = enforced(locked: ["Gesperrt"], exempt: ["Spezial", "Gesperrt"])
        default: locks = .lockEverything
        }
        let result = try await deck("a", locks: locks)
        if scenario == "alles" {
            #expect(result == .entryExcluded)
            for stream in universe { #expect(try await verdict(stream, locks) == .locked, "\(stream)") }
            return
        }
        let inDeck = Set(ids(result) ?? [])
        for stream in universe {
            let allowed = try await verdict(stream, locks) == .allowed
            // „x" trägt eine andere Kennung als der Einstieg? Nein, dieselbe: er steht über das Urteil im Deck.
            let rowExists = stream != "fehlt"
            #expect(inDeck.contains(stream) == (allowed && rowExists), "\(scenario): \(stream)")
        }
    }

    @Test func vertragFehlendeZeileIstWederImDeckNochFreiBeimResolver() async throws {
        contractWorld()
        let locks = enforced(locked: ["Gesperrt"])
        #expect(try await verdict("fehlt", locks) == .locked, "fail-closed beim Resolver")
        #expect(Set(ids(try await deck("a", locks: locks)) ?? []).contains("fehlt") == false)
        #expect(try await deck("fehlt", locks: locks) == .ungrouped, "das Deck behauptet nichts über eine fehlende Zeile")
    }

    @Test func vertragEinstiegMitGesperrterDubletteIstBeiBeidenGesperrt() async throws {
        contractWorld()
        let locks = enforced(locked: ["Gesperrt"])
        #expect(try await verdict("d", locks) == .locked)
        #expect(try await deck("d", locks: locks) == .entryExcluded)
    }

    /// Dieselbe Stream-Kennung als Film und als Serie sind zwei Ziele: Die Sperre der Serienzeile trifft den
    /// Film nicht, bei Deck und Resolver gleich.
    @Test func vertragGleicheKennungAlsFilmUndSerieSperreTrifftNurDieSerie() async throws {
        row("a", group: "Frei", order: 1)
        row("b", group: "Frei", order: 2)
        container.mainContext.insert(CachedChannel(
            streamID: "a", name: "Serie", groupTitle: "SerieGesperrt", kind: .series, sourceID: source,
            importOrder: 1, generation: generation, titleKey: key
        ))
        let seriesKey = HiddenGroupKey(sourceID: source, kind: .series, groupTitle: "SerieGesperrt")
        let locks = ContentLockSnapshot.enforced(ContentLockList(
            locksRecognizedAdult: true, lockedGroups: [seriesKey], exemptGroups: [], lockedChannels: []
        )!)
        try container.mainContext.save()
        let resolver = ContentLockResolver.make(modelContainer: container)
        let film = ContentLockTarget.channel(LockedChannelKey(sourceID: source, kind: .vod, streamID: "a"))
        let series = ContentLockTarget.channel(LockedChannelKey(sourceID: source, kind: .series, streamID: "a"))
        #expect(await resolver.verdict(for: film, snapshot: locks) == .allowed)
        #expect(await resolver.verdict(for: series, snapshot: locks) == .locked)
        #expect(ids(try await deck("a", locks: locks)) == ["a", "b"], "die Serienzeile sperrt den Film nicht")
    }

    /// Eine leere und eine fehlende Kategorie werden gleich behandelt, bei Deck und Resolver.
    @Test(arguments: ["offen", "gesperrt", "leereGruppeGesperrt"])
    func vertragLeererUndFehlenderKategorieTitelSindGleich(scenario: String) async throws {
        row("n", group: nil, order: 1)
        row("e", group: "", order: 2)
        let locks: ContentLockSnapshot
        switch scenario {
        case "gesperrt": locks = enforced(locked: ["Gesperrt"])
        case "leereGruppeGesperrt": locks = enforced(locked: [""])
        default: locks = enforced()
        }
        let nilVerdict = try await verdict("n", locks)
        #expect(nilVerdict == (try await verdict("e", locks)), "\(scenario)")
        let result = try await deck("n", locks: locks)
        if nilVerdict == .allowed {
            #expect(ids(result) == ["n", "e"], "\(scenario)")
            #expect(ids(try await deck("e", locks: locks)) == ["n", "e"], "\(scenario)")
        } else {
            #expect(result == .entryExcluded, "\(scenario)")
            #expect(try await deck("e", locks: locks) == .entryExcluded, "\(scenario)")
        }
    }
}
