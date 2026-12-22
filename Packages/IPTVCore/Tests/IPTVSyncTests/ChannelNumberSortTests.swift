import Testing
import Foundation
import SwiftData
import IPTVModels
import IPTVParsing
@testable import IPTVSync

/// B-893 PR 3: Live-Sender mit `tvg-chno` stehen zuerst, aufsteigend; danach die ohne Nummer
/// alphabetisch wie bisher. Gleiche Nummern ordnen sich untereinander alphabetisch.
///
/// **Seit B-903** gehört das zur Anbieter-Reihenfolge (`LiveChannelSortOrder.playlist`): Nutzer
/// nummerierter Playlists sehen dieselbe Liste wie vorher. A–Z und Z–A sind rein alphabetisch
/// und kennen keine Nummern.
@Suite struct ChannelNumberSortTests {
    private struct Fixture {
        let container: ModelContainer
        let repo: ChannelCacheRepository
        let sourceID: UUID
    }

    private func makeFixture(kind: SourceKind = .m3uURL) throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: kind, in: container)
        return Fixture(
            container: container, repo: ChannelCacheRepository.make(modelContainer: container),
            sourceID: sourceID
        )
    }

    private func live(_ id: String, _ name: String, _ number: Int?, group: String = "G") -> CachedChannelDTO {
        CachedChannelDTO(streamID: id, name: name, groupTitle: group, kind: .live, channelNumber: number)
    }

    private func names(
        _ fixture: Fixture, order: LiveChannelSortOrder = .playlist, limit: Int = 50, offset: Int = 0
    ) async throws -> [String] {
        try await fixture.repo.liveChannelPage(
            sourceID: fixture.sourceID, groupTitle: "G", order: order, limit: limit, offset: offset
        ).map(\.name)
    }

    private func vodNames(_ fixture: Fixture) async throws -> [String] {
        try await fixture.repo.channels(
            sourceID: fixture.sourceID, kind: .vod, groupTitle: "G", limit: 50
        ).map(\.name)
    }

    private func liveFlag(_ fixture: Fixture) throws -> Bool? {
        try ModelContext(fixture.container).fetch(FetchDescriptor<CachedSourceMeta>())
            .first?.liveHasChannelNumbers
    }

    // MARK: Deskriptoren

    @Test func geschlossenerSchalterLiefertDieBisherigenDeskriptoren() {
        // Ohne Nummern: Anbieter-Reihenfolge ab `importOrder`, A–Z/Z–A ab dem Titel; jede vollständig.
        for stamp in [true, false] {
            let titel = stamp ? SortDescriptor(\CachedChannel.sortTitle) : SortDescriptor(\CachedChannel.name)
            let titelRueckwaerts = stamp
                ? SortDescriptor(\CachedChannel.sortTitle, order: .reverse)
                : SortDescriptor(\CachedChannel.name, order: .reverse)
            #expect(ChannelCacheRepository.liveSortDescriptors(
                for: .playlist, usesSortTitle: stamp, usesChannelNumbers: false
            ) == [SortDescriptor(\CachedChannel.importOrder), SortDescriptor(\CachedChannel.name), SortDescriptor(\CachedChannel.streamID)])
            #expect(ChannelCacheRepository.liveSortDescriptors(
                for: .nameAsc, usesSortTitle: stamp, usesChannelNumbers: false
            ) == [titel, SortDescriptor(\CachedChannel.importOrder), SortDescriptor(\CachedChannel.streamID)])
            #expect(ChannelCacheRepository.liveSortDescriptors(
                for: .nameDesc, usesSortTitle: stamp, usesChannelNumbers: false
            ) == [titelRueckwaerts, SortDescriptor(\CachedChannel.importOrder, order: .reverse), SortDescriptor(\CachedChannel.streamID, order: .reverse)])
            // Offene Flagge ändert A–Z und Z–A nicht.
            for order in [LiveChannelSortOrder.nameAsc, .nameDesc] {
                #expect(
                    ChannelCacheRepository.liveSortDescriptors(
                        for: order, usesSortTitle: stamp, usesChannelNumbers: true
                    ) == ChannelCacheRepository.liveSortDescriptors(
                        for: order, usesSortTitle: stamp, usesChannelNumbers: false
                    )
                )
            }
        }
    }

    @Test func offenerSchalterStelltDieNummerVoran() {
        #expect(ChannelCacheRepository.liveSortDescriptors(
            for: .playlist, usesSortTitle: true, usesChannelNumbers: true
        ) == [
            SortDescriptor(\CachedChannel.channelSortNumber),
            SortDescriptor(\CachedChannel.sortTitle),
            SortDescriptor(\CachedChannel.importOrder),
            SortDescriptor(\CachedChannel.streamID)
        ])
    }

    // MARK: Reihenfolge

    @Test func gemischteGruppeNummerZuerstDannAlphabetisch() async throws {
        let fixture = try makeFixture()
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, [
            live("1", "Zeta", nil), live("2", "Zehn", 10), live("3", "Beta", 2),
            live("4", "Charlie", nil), live("5", "Alpha", 2), live("6", "Eins", 1)
        ])
        #expect(try await names(fixture) == ["Eins", "Alpha", "Beta", "Zehn", "Charlie", "Zeta"])
        #expect(try liveFlag(fixture) == true)
    }

    @Test func nameDescBleibtUnberuehrt() async throws {
        let fixture = try makeFixture()
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, [
            live("1", "Zeta", nil), live("2", "Alpha", 5), live("3", "Beta", 1)
        ])
        #expect(try await names(fixture, order: .nameDesc) == ["Zeta", "Beta", "Alpha"])
    }

    @Test func seitenSindStabilAuchBeiGleicherNummerUndGleichemTitel() async throws {
        let fixture = try makeFixture()
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, [
            live("1", "Same", 3), live("2", "Same", 3), live("3", "Same", 3), live("4", "Aaa", 3),
            live("5", "Bbb", nil), live("6", "Bbb", nil), live("7", "Ccc", 1)
        ])
        let ganz = try await fixture.repo.liveChannelPage(
            sourceID: fixture.sourceID, groupTitle: "G", order: .playlist, limit: 50, offset: 0
        ).map(\.streamID)
        var seiten: [String] = []
        for offset in [0, 3, 6] {
            seiten += try await fixture.repo.liveChannelPage(
                sourceID: fixture.sourceID, groupTitle: "G", order: .playlist, limit: 3, offset: offset
            ).map(\.streamID)
        }
        #expect(seiten == ganz)
        #expect(Set(seiten).count == 7)
        #expect(ganz.first == "7")
    }

    @Test func filmUndSerieSortierenWeiterAlphabetisch() async throws {
        let fixture = try makeFixture()
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, [
            live("1", "Live", 1),
            CachedChannelDTO(streamID: "2", name: "Zorro", groupTitle: "G", kind: .vod, channelNumber: 1),
            CachedChannelDTO(streamID: "3", name: "Anna", groupTitle: "G", kind: .vod, channelNumber: 9)
        ])
        #expect(try liveFlag(fixture) == true)
        #expect(try await vodNames(fixture) == ["Anna", "Zorro"])
        let context = ModelContext(fixture.container)
        let sortFlags = try ChannelFetch.sortFlags(sourceID: fixture.sourceID, kind: .vod, in: context)
        #expect(sortFlags.usesChannelNumbers == false)
        let seriesFlags = try ChannelFetch.sortFlags(sourceID: fixture.sourceID, kind: .series, in: context)
        #expect(seriesFlags.usesChannelNumbers == false)
    }

    @Test func zeilenMitNummerOhneFlaggeSortierenAlphabetisch() async throws {
        let fixture = try makeFixture()
        let context = ModelContext(fixture.container)
        for (id, name, number, position) in [("1", "Zeta", 1, 0), ("2", "Alpha", 9, 1)] {
            context.insert(CachedChannel(
                streamID: id, name: name, groupTitle: "G", kind: .live, sourceID: fixture.sourceID,
                channelNumber: number, importOrder: position
            ))
        }
        try context.save()
        // Ohne Flagge zählt die Nummer nicht: A–Z alphabetisch, Anbieter-Reihenfolge nach Position.
        #expect(try await names(fixture, order: .nameAsc) == ["Alpha", "Zeta"])
        #expect(try await names(fixture, order: .playlist) == ["Zeta", "Alpha"])
    }

    // MARK: Flagge

    @Test func flaggeLebenszyklus() async throws {
        let fixture = try makeFixture()
        // Gesetzt.
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, [live("1", "A", 4)])
        #expect(try liveFlag(fixture) == true)
        // Eine Lieferung ohne Nummern setzt sie zurück.
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, [live("1", "A", nil)])
        #expect(try liveFlag(fixture) == false)
        // Die Xtream-Stufe (kind-gescopt) setzt und löscht sie ebenfalls — nur für Live.
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, kind: .live, [live("1", "A", 4)])
        #expect(try liveFlag(fixture) == true)
        try await fixture.repo.replaceChannels(
            sourceID: fixture.sourceID, kind: .vod,
            [CachedChannelDTO(streamID: "v", name: "V", groupTitle: "G", kind: .vod)]
        )
        #expect(try liveFlag(fixture) == true, "ein Film-Umschwenk fasst die Live-Flagge nicht an")
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, kind: .live, [live("1", "A", nil)])
        #expect(try liveFlag(fixture) == false)
    }

    @Test func abgebrochenerImportAendertDieFlaggeNicht() async throws {
        let fixture = try makeFixture()
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, [live("1", "A", 4)])
        #expect(try liveFlag(fixture) == true)
        let repo = fixture.repo
        let sourceID = fixture.sourceID
        let dtos = [live("1", "A", nil), live("2", "B", nil)]
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await repo.replaceChannels(sourceID: sourceID, dtos)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try liveFlag(fixture) == true)
        #expect(try await names(fixture) == ["A"])
    }

    // MARK: Modell, Mapping, Snapshot

    @Test func modellTraegtDieVorgabeOhneNummer() {
        let ohne = CachedChannel(streamID: "1", name: "A")
        #expect(ohne.channelSortNumber == CachedChannel.noChannelNumber)
        #expect(ohne.channelNumber == nil)
        #expect(CachedChannel.noChannelNumber > TVGChannelNumber.maxValue)
        let mit = CachedChannel(streamID: "2", name: "B", channelNumber: 7)
        #expect(mit.channelSortNumber == 7 && mit.channelNumber == 7)
    }

    /// Bestandszeilen erben bei der Lightweight-Migration den Vorgabewert des Schemas — dasselbe
    /// Verfahren wie bei `importOrder`. Ein echter Alt-Store lässt sich nicht bauen (das Schema
    /// kennt die Spalte schon); belegt wird deshalb, dass der Vorgabewert am Schema selbst steht.
    @Test func schemaTraegtDenVorgabewert() throws {
        let schema = Schema([CachedChannel.self])
        let entity = try #require(schema.entities.first { $0.name == "CachedChannel" })
        let attribute = try #require(entity.attributes.first { $0.name == "channelSortNumber" })
        #expect(attribute.defaultValue as? Int == CachedChannel.noChannelNumber)
    }

    @Test func mappingSchreibtDieNummerNurFuerLive() {
        let live = ParsedM3UItem(name: "Sport", url: "http://h/s.ts", channelNumber: 5)
        #expect(ImportMapping.m3uItem(live).channelNumber == 5)
        let film = ParsedM3UItem(name: "Film", url: "http://h/movie/u/p/1.mp4", channelNumber: 5)
        #expect(ImportMapping.m3uItem(film).kind == .vod)
        #expect(ImportMapping.m3uItem(film).channelNumber == nil)
        #expect(ImportMapping.m3uItem(ParsedM3UItem(name: "Sport", url: "http://h/s.ts")).channelNumber == nil)
    }

    @Test func snapshotKopiertDieNummerUndDekodiertAlteSnapshots() throws {
        let kanal = CachedChannel(streamID: "1", name: "A", sourceID: UUID(), channelNumber: 12)
        let snapshot = CachedChannelSnapshot(copying: kanal)
        #expect(snapshot.channelNumber == 12)
        #expect(CachedChannelSnapshot(copying: CachedChannel(streamID: "2", name: "B")).channelNumber == nil)

        let data = try JSONEncoder().encode(snapshot)
        #expect(try JSONDecoder().decode(CachedChannelSnapshot.self, from: data).channelNumber == 12)

        // Ein vor B-893 PR 3 gespeicherter Snapshot kennt den Schlüssel nicht.
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "channelNumber")
        let alt = try JSONSerialization.data(withJSONObject: json)
        let dekodiert = try JSONDecoder().decode(CachedChannelSnapshot.self, from: alt)
        #expect(dekodiert.channelNumber == nil)
        #expect(dekodiert.streamID == "1")
    }
}
