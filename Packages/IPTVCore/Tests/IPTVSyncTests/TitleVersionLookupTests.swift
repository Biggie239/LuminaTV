import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P2: `TitleVersionLookup` und die Grenzliste des Plans (Abschnitt 7) für die Wege dieses
/// Pakets: Zeile 1 (Fassungsliste unter Sperre, mit M3U-Dublette), 21 („alles gesperrt"), 25
/// (gleiche Stream-Kennung mit verschiedenen Kennungen: Vertrag der zwei Schichten, §20.11 A4/A5).
@MainActor
@Suite struct TitleVersionLookupTests {
    private let source = UUID()
    private let generation = UUID()
    private let container: ModelContainer
    private let key = "t:42"

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
        container.mainContext.insert(meta)
    }

    private func row(
        _ id: String, group: String?, key: String? = nil, name: String = "Titel", order: Int = 0,
        generation: UUID? = nil, logoURL: String? = nil, streamURL: String? = nil
    ) {
        container.mainContext.insert(CachedChannel(
            streamID: id, name: name, logoURL: logoURL, groupTitle: group, streamURL: streamURL,
            kind: .vod, sourceID: source,
            importOrder: order, generation: generation ?? self.generation, titleKey: key ?? self.key
        ))
    }

    private func lockedGroups(_ groups: [String]) -> ContentLockSnapshot {
        .enforced(ContentLockList(
            lockedGroups: Set(groups.map { HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: $0) })
        )!)
    }

    private func versions(
        _ locks: ContentLockSnapshot = .off, hidden: Set<HiddenGroupKey> = [], key: String? = nil,
        reader: ChannelFetch.GenerationReader? = nil
    ) throws -> [String] {
        try container.mainContext.save()
        return try TitleVersionLookup.versions(
            in: ModelContext(container),
            scope: TitleVersionLookup.Scope(sourceID: source, kind: .vod, titleKey: key ?? self.key),
            hiddenKeys: hidden, locks: locks, generationReader: reader
        ).map(\.streamID)
    }

    // MARK: - Grundverhalten

    @Test func liefertDieFassungenInPlaylistReihenfolgeEineJeStreamKennung() throws {
        row("b", group: "Deutsch", order: 2)
        row("a", group: "Englisch", order: 1)
        row("a", group: "Weitere", order: 3)   // M3U-Dublette derselben Stream-Kennung
        row("x", group: "Deutsch", key: "t:43", order: 4)   // anderer Titel
        #expect(try versions() == ["a", "b"])
    }

    @Test func filterAusgeblendeteKategorieAnbieterMarkerUndPromoTitel() throws {
        row("frei", group: "Frei", order: 1)
        row("hidden", group: "Versteckt", order: 2)
        row("marker", group: "## Anbieter", order: 3)
        row("promo", group: "Frei", name: "#### Neu ab 2026 ####", order: 4)
        row("leer", group: "", order: 5)   // leerer Gruppentitel = „Ohne Gruppe", sichtbar
        let hidden: Set<HiddenGroupKey> = [HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "Versteckt")]
        #expect(try versions(hidden: hidden) == ["frei", "leer"])
    }

    @Test func deckelBeiVierundzwanzigUndSeitenwechsel() throws {
        // Mehr als eine Seite und mehr als der Deckel.
        for index in 0..<130 { row("s\(index)", group: "G", order: index) }
        let result = try versions()
        #expect(result.count == TitleVersionLookup.versionCap)
        #expect(result == (0..<24).map { "s\($0)" }, "Playlist-Reihenfolge, nicht Zufall")
    }

    @Test func gesperrteZeilenVorneVerdraengenFreieNichtAusDerAbfrage() throws {
        // Die ersten Seiten bestehen nur aus gesperrten Zeilen — die freie dahinter wird trotzdem gefunden.
        for index in 0..<150 { row("g\(index)", group: "Gesperrt", order: index) }
        row("frei", group: "Frei", order: 500)
        #expect(try versions(lockedGroups(["Gesperrt"])) == ["frei"])
    }

    @Test func ohneStempelOderMitLeererKennungGiltAlsNichtZusammengefasst() throws {
        row("a", group: "G", order: 1)
        row("u", group: "G", key: "", order: 2)
        #expect(try versions(key: "") == [], "leere Kennung wird nie abgefragt")
        let context = container.mainContext
        let meta = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        meta.setTitleKeyVersion(0, for: .vod)
        #expect(try versions() == [], "Stempel nicht aktuell: keine Fassungsgruppe")
    }

    @Test func nurDieSichtbareGenerationZaehlt() throws {
        row("neu", group: "G", order: 1)
        row("alt", group: "G", order: 2, generation: UUID())
        #expect(try versions() == ["neu"])
    }

    // MARK: - Grenzliste 1: Fassungsliste unter Sperre

    @Test func grenzliste1GesperrteKategorieErscheintNichtAlsFassung() throws {
        row("frei", group: "Frei", order: 1)
        row("gesperrt", group: "Gesperrt", order: 2)
        #expect(try versions(lockedGroups(["Gesperrt"])) == ["frei"])
        // Gegenprobe: ohne Sperre sind beide da.
        #expect(try versions(.off) == ["frei", "gesperrt"])
        #expect(try versions(.unlocked) == ["frei", "gesperrt"])
    }

    /// **Vertrag der zwei Schichten (Grenzliste 25, §20.11 A4/A5).** Dieselbe Stream-Kennung steht in
    /// einer freien Gruppe (mit der gesuchten Kennung) und in einer gesperrten Gruppe (mit einer
    /// ANDEREN Kennung, anderem Namen, Bild, Adresse und Kategorie). Die Liste urteilt je Zeile und
    /// zeigt die Fassung; ausgegeben werden aber **nur Felder der erlaubten Zeile**. Der Resolver
    /// (Eintrags-Urteil) sperrt genau dieses Ziel beim Öffnen.
    @Test func grenzliste25DatenDerFreienZeileSichtbarZielGesperrt() async throws {
        row("dublette", group: "Frei", name: "Freier Name", order: 1,
            logoURL: "http://frei.example/logo.png", streamURL: "http://frei.example/s")
        row("dublette", group: "Gesperrt", key: "n:anderer titel|2020", name: "Gesperrter Name", order: 2,
            logoURL: "http://gesperrt.example/logo.png", streamURL: "http://gesperrt.example/s")
        row("sauber", group: "Frei", order: 3)
        let locks = lockedGroups(["Gesperrt"])
        try container.mainContext.save()
        let found = try TitleVersionLookup.versions(
            in: ModelContext(container),
            scope: TitleVersionLookup.Scope(sourceID: source, kind: .vod, titleKey: key),
            hiddenKeys: [], locks: locks
        )
        #expect(found.map(\.streamID) == ["dublette", "sauber"])
        let first = try #require(found.first)
        #expect(first.name == "Freier Name")
        #expect(first.groupTitle == "Frei")
        #expect(first.logoURL == "http://frei.example/logo.png")
        #expect(first.streamURL == "http://frei.example/s")
        let everything = found.flatMap { [$0.name, $0.groupTitle, $0.logoURL, $0.streamURL] }.compactMap { $0 }
        #expect(everything.allSatisfy { !$0.contains("esperrt") }, "nichts aus der gesperrten Zeile")

        // Das Tor sperrt genau dieses Ziel; die saubere Fassung bleibt frei.
        let resolver = ContentLockResolver.make(modelContainer: container)
        let dublette = ContentLockTarget.channel(LockedChannelKey(sourceID: source, kind: .vod, streamID: "dublette"))
        let sauber = ContentLockTarget.channel(LockedChannelKey(sourceID: source, kind: .vod, streamID: "sauber"))
        #expect(await resolver.verdict(for: dublette, snapshot: locks) == .locked)
        #expect(await resolver.verdict(for: sauber, snapshot: locks) == .allowed)
        // Ohne greifende Sperre erscheint sie ebenfalls.
        #expect(try versions(.off) == ["dublette", "sauber"])
    }

    /// Resolver-Nachweis jenseits des Fassungs-Deckels (§20.11 A5): Auch wenn mehr als 24 freie
    /// Fassungen existieren und die gesperrte Dublette weit hinten steht, sperrt das Tor die Fassung.
    @Test func resolverSperrtDieDubletteAuchJenseitsDesDeckels() async throws {
        row("dublette", group: "Frei", order: 0)
        for index in 1..<40 { row("s\(index)", group: "Frei", order: index) }
        row("dublette", group: "Gesperrt", key: "n:anderer|2020", order: 900)
        let locks = lockedGroups(["Gesperrt"])
        let result = try versions(locks)
        #expect(result.count == TitleVersionLookup.versionCap)
        #expect(result.contains("dublette"), "die Liste urteilt je Zeile")
        let resolver = ContentLockResolver.make(modelContainer: container)
        let target = ContentLockTarget.channel(LockedChannelKey(sourceID: source, kind: .vod, streamID: "dublette"))
        #expect(await resolver.verdict(for: target, snapshot: locks) == .locked)
    }

    @Test func einzelGesperrterSenderFaelltHeraus() throws {
        row("frei", group: "G", order: 1)
        row("einzeln", group: "G", order: 2)
        let list = ContentLockList(
            lockedChannels: [LockedChannelKey(sourceID: source, kind: .vod, streamID: "einzeln")]
        )!
        #expect(try versions(.enforced(list)) == ["frei"])
    }

    // MARK: - Grenzliste 21: alles gesperrt

    @Test func grenzliste21AllesGesperrtLiefertLeerOhneAbfrage() throws {
        row("a", group: "G", order: 1)
        try container.mainContext.save()
        let reads = ReadCounter()
        let result = try TitleVersionLookup.versions(
            in: ModelContext(container),
            scope: TitleVersionLookup.Scope(sourceID: source, kind: .vod, titleKey: key),
            hiddenKeys: [], locks: .lockEverything,
            generationReader: { _, _ in reads.hit(); return self.generation }
        )
        #expect(result.isEmpty)
        #expect(reads.count == 0, "nicht einmal der Marker wird gelesen")
    }

    // MARK: - M3U-Serienverzeichnis

    @Test func serienverzeichnisFassungenFolgenDerKategorieSperre() throws {
        for (index, group) in ["Frei", "Gesperrt", "## Anbieter"].enumerated() {
            container.mainContext.insert(CachedSeries(
                sourceID: source, groupTitle: group, seriesKey: "k\(index)", displayTitle: "Serie (2020)",
                importOrder: index, generation: generation, titleKey: "n:serie|2020"
            ))
        }
        try container.mainContext.save()
        let serie = TitleVersionLookup.Scope(sourceID: source, kind: .series, titleKey: "n:serie|2020")
        let found = try TitleVersionLookup.seriesDirectoryVersions(
            in: ModelContext(container), scope: serie, hiddenKeys: [],
            locks: .enforced(ContentLockList(lockedGroups: [
                HiddenGroupKey(sourceID: source, kind: .series, groupTitle: "Gesperrt")
            ])!)
        )
        #expect(found.map(\.groupTitle) == ["Frei"])
        #expect(found.first?.titleKey == "n:serie|2020")
        #expect(try TitleVersionLookup.seriesDirectoryVersions(
            in: ModelContext(container), scope: serie, hiddenKeys: [], locks: .lockEverything
        ).isEmpty)
    }
}

/// Zählt Aufrufe der Marker-Lesung über Isolationsgrenzen hinweg.
private final class ReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func hit() { lock.withLock { value += 1 } }
}
