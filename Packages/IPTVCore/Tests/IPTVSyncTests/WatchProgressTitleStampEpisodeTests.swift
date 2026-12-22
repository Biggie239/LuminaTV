import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// ST7, ST13, A2 und A7: Xtream- und M3U-Folgen, Belegregel der Folgenliste, gesamte vorhandene Identität.
extension WatchProgressTitleStamp {
    @Suite struct Folgen: StampTestBed {
    // MARK: - ST7: Xtream-Folge

    @Test func st7aXtreamFolgeMitElternserieStempeltKennungPaarUndElternserie() async throws {
        let world = try xtreamWorld()
        try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
        #expect(try fields(world, "501") == Fields(key: world.key, season: 2, episode: 3, parent: "P1"))
    }

    @Test func st7bXtreamFolgeOhneElternserieStempeltNichts() async throws {
        let world = try xtreamWorld()
        try await play(world, "501", .series, claim: claim(episode: "501", parent: nil, in: world))
        #expect(try fields(world, "501") == .none)
        #expect(try position(world, "501") == 100)
    }

    @Test func st7cElternserieMitZweiKennungenStempeltNichts() async throws {
        let world = try xtreamWorld()
        try world.channel("P1", kind: .series, key: "t:zweite")
        try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
        #expect(try fields(world, "501") == .none)
    }

    @Test func st7dElternserieOhneKatalogzeileStempeltNichts() async throws {
        let world = try TitleWorld(kind: .xtream)
        try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
        #expect(try fields(world, "501") == .none)
    }

    // MARK: - A7: Belegregel der Folgenliste

    @Test func a7KeineGespeicherteListeWiderspricht() async throws {
        let world = try xtreamWorld()
        try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
        #expect(try fields(world, "501").key == world.key)
    }

    @Test func a7BestaetigendeListeStempelt() async throws {
        let world = try xtreamWorld()
        try storeList(world, json: WatchProgressTitleStamp.list(#"{"id":501,"episodeNum":3,"season":2}"#))
        try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
        #expect(try fields(world, "501") == Fields(key: world.key, season: 2, episode: 3, parent: "P1"))
    }

    @Test(arguments: [
        ("andere Nummern", Optional(WatchProgressTitleStamp.list(#"{"id":501,"episodeNum":4,"season":2}"#)), 1),
        ("Folge fehlt in der Liste", Optional(WatchProgressTitleStamp.list(#"{"id":999,"episodeNum":3,"season":2}"#)), 1),
        ("mehrdeutige Folgen-Kennung", Optional(WatchProgressTitleStamp.list(
            #"{"id":501,"episodeNum":3,"season":2},{"id":501,"episodeNum":3,"season":2}"#
        )), 1),
        ("beschädigte Liste", Optional("{kaputt"), 1),
        ("fremde Nutzlast-Version", Optional(WatchProgressTitleStamp.list(#"{"id":501,"episodeNum":3,"season":2}"#)), 2)
    ])
    func a7WiderspruchOderZweifelVerhindertDenStempel(_ name: String, _ json: String?, _ version: Int) async throws {
        let world = try xtreamWorld()
        try storeList(world, json: try #require(json), version: version)
        try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
        #expect(try fields(world, "501") == .none, "\(name): kein Stempel")
        #expect(try position(world, "501") == 100, "\(name): der Fortschritt wird trotzdem gespeichert")
    }

    @Test func a7AuchEineAelterWiderspruechlicheListeVerhindertDenStempel() async throws {
        let world = try xtreamWorld()
        try storeList(
            world, json: WatchProgressTitleStamp.list(#"{"id":501,"episodeNum":9,"season":2}"#),
            fetchedAt: Date(timeIntervalSinceNow: -60 * 60 * 24 * 90)
        )
        try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
        #expect(try fields(world, "501") == .none)
    }

    // MARK: - A2: gesamte vorhandene Identität

    @Test func a2TeilbelegungErgibtKeinGemischtesPaar() async throws {
        let world = try xtreamWorld()
        try world.progress("501", kind: .series, season: 1)
        try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
        #expect(try fields(world, "501") == Fields(key: nil, season: 1, episode: nil, parent: nil), "kein 1/3")
        #expect(try position(world, "501") == 100)
    }

    @Test func a2VollesPaarEinerAnderenFolgeWirdNichtErgaenzt() async throws {
        let world = try xtreamWorld()
        try world.progress("501", kind: .series, season: 1, episode: 1)
        try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
        #expect(try fields(world, "501") == Fields(key: nil, season: 1, episode: 1, parent: nil))
    }

    @Test func a2WiederverwendeteStreamIDMitAlterKennungWirdNichtUeberschriebenUndNichtErgaenzt() async throws {
        let world = try xtreamWorld()
        try world.progress("501", kind: .series, key: "t:alte-serie", season: 2, episode: 3)
        try await play(world, "501", .series, position: 777, claim: claim(episode: "501", parent: "P1", in: world))
        #expect(try fields(world, "501") == Fields(key: "t:alte-serie", season: 2, episode: 3, parent: nil), "Elternserie nicht ergänzt")
        #expect(try position(world, "501") == 777)
    }

    @Test func a2WidersprechendeElternserieWirdNichtErgaenzt() async throws {
        let world = try xtreamWorld()
        try world.progress("501", kind: .series, parent: "P9")
        try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
        #expect(try fields(world, "501") == Fields(key: nil, season: nil, episode: nil, parent: "P9"))
    }

    @Test func a2FilmMitFremdemFolgenpaarWirdNichtErgaenzt() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        try world.progress("11", kind: .vod, season: 1, episode: 2)
        try await play(world, "11", .vod, claim: claim(in: world))
        #expect(try fields(world, "11") == Fields(key: nil, season: 1, episode: 2, parent: nil))
    }

    @Test func a2DuplikateEinerAbweichendenZeileStempelnKeine() async throws {
        let world = try xtreamWorld()
        try world.progress("501", kind: .series)
        try world.progress("501", kind: .series, key: "t:fremd")
        try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
        let keys = try world.progressRows().filter { $0.streamID == "501" }.map(\.titleKey)
        #expect(keys.contains("t:fremd") && keys.contains(nil), "kein Duplikat wird ergänzt, solange eines widerspricht")
        #expect(try world.progressRows().allSatisfy { $0.seasonNumber == nil })
    }

    // MARK: - ST13, ST14: M3U-Folge, Download

    @Test func st13M3UFolgeUeberDieVerzeichniszeile() async throws {
        let world = try m3uWorld()
        try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world))
        #expect(try fields(world, "e1") == Fields(key: world.key, season: 2, episode: 3, parent: nil))
    }

    /// Zwei Schreibweisen desselben Textes: SQLite vergleicht Bytes, Swift kanonisch. „é“ als ein Zeichen (NFC) und als „e“ plus
    /// Akzent (NFD) sind für Swift gleich, für einen Store-Vorfilter verschieden.
    private static let nfc = "caf\u{E9}"
    private static let nfd = "cafe\u{301}"

    /// Die widersprechende Verzeichniszeile liegt **nur in der anderen Kodierung**: Der Abspiel-Stempel sieht sie (Zuordnung in
    /// Swift) und stempelt nichts. Mit einem Text-Prädikat im Store fände er sie nicht.
    @Test(arguments: ["Serienschlüssel", "Gruppe"])
    func st13cM3UWiderspruchInAndererKodierungStempeltNichts(_ name: String) async throws {
        #expect(Self.nfc == Self.nfd && Array(Self.nfc.utf8) != Array(Self.nfd.utf8))
        let world = try TitleWorld()
        let seriesKey = name == "Serienschlüssel" ? Self.nfc : "serie"
        let group = name == "Gruppe" ? Self.nfc : "Frei"
        try world.channel("e1", kind: .series, group: group, key: "", seriesKey: seriesKey, season: 2, episode: 3)
        try world.directory(seriesKey: seriesKey, group: group)
        try world.directory(
            seriesKey: name == "Serienschlüssel" ? Self.nfd : "serie", group: name == "Gruppe" ? Self.nfd : "Frei",
            key: "t:anderes"
        )
        try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world))
        #expect(try fields(world, "e1") == .none, "\(name): Widerspruch nur in der anderen Kodierung")
        #expect(try position(world, "e1") == 100, "der Fortschritt wird gespeichert")
    }

    /// Gegenprobe: Trägt die andere Kodierung dieselbe Kennung, gibt es keinen Widerspruch und der Stempel greift.
    @Test func st13dM3UGleicheKennungInAndererKodierungStempelt() async throws {
        let world = try TitleWorld()
        try world.channel("e1", kind: .series, group: Self.nfc, key: "", seriesKey: Self.nfc, season: 2, episode: 3)
        try world.directory(seriesKey: Self.nfc, group: Self.nfc)
        try world.directory(seriesKey: Self.nfd, group: Self.nfd)
        try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world))
        #expect(try fields(world, "e1") == Fields(key: world.key, season: 2, episode: 3, parent: nil))
    }

    /// Ändert die Meta-Zeile der Quelle (Generation oder Verzeichnisstempel) mitten im Ablauf.
    private static func changeMeta(_ world: TitleWorld, _ change: @Sendable @escaping (CachedSourceMeta) -> Void) -> @Sendable () -> Void {
        let container = world.container
        let source = world.source
        return {
            let context = ModelContext(container)
            for meta in (try? context.fetch(FetchDescriptor<CachedSourceMeta>())) ?? [] where meta.sourceID == source { change(meta) }
            try? context.save()
        }
    }

    /// Bühne mit gültigem Beleg in der aktiven Generation **und** in einer zweiten (`other`), die der Test mitten im Ablauf aktiviert.
    private func twoGenerationWorld() throws -> (world: TitleWorld, other: UUID) {
        let world = try m3uWorld()
        let other = UUID()
        let context = ModelContext(world.container)
        context.insert(CachedChannel(
            streamID: "e1", name: "Titel", groupTitle: "Frei", kind: .series, sourceID: world.source, seriesKey: "serie",
            seasonNumber: 2, episodeNumber: 3, generation: other, titleKey: ""
        ))
        context.insert(CachedSeries(
            sourceID: world.source, groupTitle: "Frei", seriesKey: "serie", displayTitle: "Serie", generation: other,
            titleKey: world.key
        ))
        try context.save()
        return (world, other)
    }

    /// Das Verzeichnis wird vor dem Tor gelesen; **wechselt die Generation zwischen Lesung und Schreibstelle**,
    /// gibt es keinen Stempel (das Verzeichnis gehört zur alten Generation), der Fortschritt bleibt erhalten.
    @Test func st13eGenerationswechselZwischenLesungUndTorStempeltNichts() async throws {
        let (world, other) = try twoGenerationWorld()
        let change = Self.changeMeta(world) { $0.setActiveChannelGeneration(other, for: .series) }
        try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(afterDirectoryPrepared: change)) {
            try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world))
        }
        #expect(try fields(world, "e1") == .none)
        #expect(try position(world, "e1") == 100, "der Fortschritt wird gespeichert")
    }

    /// Wechselt der Verzeichnisstempel zwischen Lesung und Schreibstelle, gibt es keinen Stempel.
    @Test func st13fStempelwechselZwischenLesungUndTorStempeltNichts() async throws {
        let world = try m3uWorld()
        let change = Self.changeMeta(world) { $0.seriesDirectoryTitleKeyVersion = 0 }
        try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(afterDirectoryPrepared: change)) {
            try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world))
        }
        #expect(try fields(world, "e1") == .none)
        #expect(try position(world, "e1") == 100, "der Fortschritt wird gespeichert")
    }

    /// Wechselt der Stempel **während** der Lesung vor dem Tor, ist die Lesung kein Beleg.
    @Test func st13gStempelwechselWaehrendDerLesungStempeltNichts() async throws {
        let world = try m3uWorld()
        let change = Self.changeMeta(world) { $0.seriesDirectoryTitleKeyVersion = 0 }
        try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(afterDirectoryRead: change)) {
            try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world))
        }
        #expect(try fields(world, "e1") == .none)
        #expect(try position(world, "e1") == 100, "der Fortschritt wird gespeichert")
    }

    /// Wechselt die Generation **während** der Lesung vor dem Tor, wird neu gelesen (`readConsistently`); der Stempel gilt dann
    /// nur mit dem Verzeichnis der neuen Generation, hier mit gleichem Beleg.
    @Test func st13hGenerationswechselWaehrendDerLesungLiestNeu() async throws {
        let (world, other) = try twoGenerationWorld()
        let flipped = ManagedFlag()
        let change = Self.changeMeta(world) { $0.setActiveChannelGeneration(other, for: .series) }
        try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(afterDirectoryRead: {
            if flipped.setOnce() { change() }
        })) {
            try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world))
        }
        #expect(try fields(world, "e1") == Fields(key: world.key, season: 2, episode: 3, parent: nil))
    }

    @Test(arguments: ["andere Kennung", "andere Nummern", "Verzeichniszeile fehlt"])
    func st13bM3UFolgeOhneBelegStempeltNichts(_ name: String) async throws {
        let world: TitleWorld
        switch name {
        case "andere Kennung": world = try m3uWorld(directoryKey: "t:anderes")
        case "andere Nummern": world = try m3uWorld(season: 1, number: 1)
        default:
            world = try TitleWorld()
            try world.channel("e1", kind: .series, key: "", seriesKey: "serie", season: 2, episode: 3)
        }
        try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world))
        #expect(try fields(world, "e1") == .none, "\(name)")
        #expect(try position(world, "e1") == 100)
    }

        // MARK: - A-2: Folgenliste in derselben Klammer

        @Test func a2ListeStempelAendertSichNachDerListenlesung() async throws {
            let world = try xtreamWorld()
            try storeList(world, json: WatchProgressTitleStamp.list(#"{"id":501,"episodeNum":3,"season":2}"#))
            let container = world.container
            let before = StampOutageCounter.shared.value(sourceID: world.source)
            let source = world.source
            try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(afterList: {
                let context = ModelContext(container)
                for meta in (try? context.fetch(FetchDescriptor<CachedSourceMeta>())) ?? [] where meta.sourceID == source {
                    meta.setTitleKeyVersion(0, for: .series)
                }
                try? context.save()
            })) {
                try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
            }
            #expect(StampOutageCounter.shared.value(sourceID: world.source) == before + 1)
            #expect(try fields(world, "501") == .none, "vier leere Identitätsfelder")
            #expect(try position(world, "501") == 100, "der Fortschritt wird gespeichert")
        }

        @Test func a2ListeMarkerWechseltNachDerListenlesung() async throws {
            let world = try xtreamWorld()
            try storeList(world, json: WatchProgressTitleStamp.list(#"{"id":501,"episodeNum":3,"season":2}"#))
            let reads = DeckReadCounter()
            // Der Marker steht vor der Lesung auf A und danach auf B: Die Klammer wird nie stabil.
            let (markerA, markerB) = (UUID(), UUID())
            try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(generationReader: { _, _ in
                reads.hit()
                return reads.value % 2 == 1 ? markerA : markerB
            })) {
                try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
            }
            #expect(try fields(world, "501") == .none)
            #expect(try position(world, "501") == 100)
        }
    }
}

/// Einmal-Schalter für Prüfnähte (Haken laufen `@Sendable`).
private final class ManagedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    /// `true` nur beim ersten Aufruf.
    func setOnce() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
