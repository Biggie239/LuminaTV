import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P4e-1 (Plan §28.8): der Leser des gruppierten Einstiegs (`ChannelCacheRepository.groupedEntry`), Film und
/// Xtream-Serie. Die Deck-Leser selbst sind unverändert; hier steht, was der Leser darüber legt: die Mitgliedschaft
/// aller Kandidaten, die gemerkte Zeile nur als Mitglied des Decks, die Downloads und jeder Ergebnisfall.
@MainActor
@Suite struct GroupedEntryReaderTests: DeckTestWorld {
    let source = UUID()
    let generation = UUID()
    let container: ModelContainer
    let key = "t:1"

    init() throws {
        container = try Self.makeWorldContainer(source: source, generation: generation)
    }

    // MARK: Hilfen

    /// Die Zeilen der Kandidaten (Playlist-Reihenfolge der Ids), wie sie die Trend-Auflösung liefern würde.
    private func rows(_ ids: [String], locks: ContentLockSnapshot = .off) async throws -> [CachedChannelSnapshot] {
        let all = try #require(try await deck(ids[0], locks: locks).deck?.versions)
        return ids.compactMap { id in all.first { $0.streamID == id } }
    }

    private func read(
        _ candidates: GroupedEntryCandidates, locks: ContentLockSnapshot = .off, enabled: Bool = true,
        open: Bool = true, downloads: Bool = false, probe: ChannelCacheRepository.GroupedEntryProbe = .init()
    ) async throws -> GroupedEntryResult {
        try container.mainContext.save()
        let repository = ChannelCacheRepository.make(modelContainer: container)
        return try await TitleGroupingReadGate.$testOverride.withValue(open) {
            try await repository.groupedEntry(
                candidates: candidates, locks: locks, userEnabled: enabled, wantsDownloads: downloads, probe: probe
            )
        }
    }

    private func remember(_ anchor: String, at seconds: TimeInterval = 1, kind: ChannelKind = .vod, key: String? = nil) {
        container.mainContext.insert(TitleVersionChoice(
            sourceID: source, kind: kind, titleKey: key ?? self.key, anchorStreamID: anchor,
            chosenAt: Date(timeIntervalSince1970: 1_000_000 + seconds)
        ))
    }

    private func finishedDownload(_ streamID: String, status: DownloadAttemptStatus = .completed) {
        let download = OfflineDownload(streamID: streamID, sourceID: source, kind: .vod, displayTitle: "T")
        let attempt = DownloadAttempt(downloadID: download.id, status: status)
        download.attempts = [attempt]
        download.currentAttemptID = attempt.attemptID
        container.mainContext.insert(download)
    }

    private func twoVersions() {
        row("a", group: "Frei", order: 1)
        row("b", group: "Frei", order: 2)
    }

    // MARK: G1 bis G3

    @Test func g1ZweiFreieFassungenGleicherKennung() async throws {
        twoVersions()
        let result = try await read(.film(try await rows(["a", "b"])))
        guard case .channels(let deck, let remembered, let downloaded) = result else {
            Issue.record("erwartet: Deck"); return
        }
        #expect(deck.versions.map(\.streamID) == ["a", "b"])
        #expect(remembered == nil && downloaded.isEmpty)
    }

    @Test func g2GemerkterAnkerKommtZurueck() async throws {
        twoVersions()
        remember("b")
        guard case .channels(_, let remembered, _) = try await read(.film(try await rows(["a", "b"]))) else {
            Issue.record("erwartet: Deck"); return
        }
        #expect(remembered == "b")
    }

    @Test func g3FremdeKennungImKandidatenkreisErgibtUngrouped() async throws {
        twoVersions()
        row("c", group: "Frei", order: 3, key: "t:fremd")
        let mixed = try await rows(["a", "b"]) + (try await deck("c").deck?.versions.filter { $0.streamID == "c" } ?? [])
        #expect(mixed.count == 3)
        #expect(try await read(.film(mixed)) == .ungrouped, "ein Kandidat mit anderer Kennung steht nicht im Deck")
    }

    // MARK: G4, G4b, G5

    /// Eine Zweitzeile derselben Kennung in gesperrter Kategorie schließt den Stream aus dem Deck (N3): Der
    /// Kandidat steht dann nicht im Deck, und die Gruppierung entfällt.
    @Test func g4ZweitzeileInGesperrterKategorieErgibtUngrouped() async throws {
        twoVersions()
        row("b", group: "Gesperrt", order: 3)
        let both = try await rows(["a", "b"])
        #expect(both.count == 2)
        #expect(try await read(.film(both), locks: enforced(locked: ["Gesperrt"])) == .ungrouped)
        #expect(try await read(.film(both)) != .ungrouped, "Gegenprobe: ohne Sperre gruppiert der Leser")
    }

    /// Eine gemerkte Fassung, die inzwischen gesperrt ist, verlässt den Leser nicht und wirkt nicht; nach dem
    /// Entsperren ist sie wieder da (die Zeile blieb).
    @Test func g4bGemerkteFassungGesperrtDannEntsperrt() async throws {
        row("a", group: "Frei", order: 1)
        row("b", group: "Frei", order: 2)
        row("g", group: "Gesperrt", order: 3)
        remember("g")
        let locked = enforced(locked: ["Gesperrt"])
        let candidates = try await rows(["a", "b"])
        guard case .channels(_, let whileLocked, _) = try await read(.film(candidates), locks: locked) else {
            Issue.record("erwartet: Deck"); return
        }
        #expect(whileLocked == nil, "die gesperrte gemerkte Fassung ist im Ergebnis nicht zu erkennen")
        let withoutRow = try await read(.film(candidates), locks: locked)
        container.mainContext.delete(try #require(try container.mainContext.fetch(FetchDescriptor<TitleVersionChoice>()).first))
        #expect(try await read(.film(candidates), locks: locked) == withoutRow, "Ergebnis gleich dem ohne Zeile")
        remember("g")
        guard case .channels(let deck, let afterUnlock, _) = try await read(.film(try await rows(["a", "b", "g"]))) else {
            Issue.record("erwartet: Deck"); return
        }
        #expect(afterUnlock == "g" && deck.versions.map(\.streamID).contains("g"))
    }

    @Test func g5AllesGesperrtOhneAbfrageUndErsterKandidatAusgeschlossen() async throws {
        twoVersions()
        let candidates = try await rows(["a", "b"])
        let calls = DeckReadCounter()
        let everything = try await read(
            .film(candidates), locks: .lockEverything, probe: .init(deck: .init(generationReader: countingReader(calls)))
        )
        #expect(everything == .entryExcluded, "Vertrag: kein Deck, nie eine Freigabe")
        #expect(calls.value == 0, "„alles gesperrt“ antwortet ohne Abfrage")
        // Erster Kandidat nach dem strengen Urteil gesperrt: `.entryExcluded`, auch wenn andere frei wären.
        row("x", group: "Frei", order: 4)
        row("x", group: "Gesperrt", order: 5)
        let withLockedFirst = try await rows(["x", "a"])
        #expect(try await read(.film(withLockedFirst), locks: enforced(locked: ["Gesperrt"])) == .entryExcluded)
    }

    // MARK: G6, G7, G9, G10

    @Test func g6StempelVeraltetErgibtUngrouped() async throws {
        twoVersions()
        let candidates = try await rows(["a", "b"])
        let meta = try #require(try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion - 1, for: .vod)
        #expect(try await read(.film(candidates)) == .ungrouped)
    }

    @Test func g7AusgeblendeteKategorieSchliesstFassungenAus() async throws {
        twoVersions()
        row("c", group: "Versteckt", order: 3)
        let candidates = try await rows(["a", "b"])
        hide("Versteckt")
        guard case .channels(let deck, _, _) = try await read(.film(candidates)) else {
            Issue.record("erwartet: Deck"); return
        }
        #expect(deck.versions.map(\.streamID) == ["a", "b"], "die Ausblendung gilt im Leser")
    }

    @Test func g9GleicheKennungAlsFilmUndAlsSerieSindZweiTitel() async throws {
        twoVersions()
        // Eine Serien-Zeile mit derselben Kennung: Der Film-Leser sieht sie nicht, die Serien-Mitgliedschaft
        // der Film-Kandidaten bleibt unberührt.
        container.mainContext.insert(CachedChannel(
            streamID: "a", name: "Titel", groupTitle: "Frei", kind: .series, sourceID: source,
            importOrder: 9, generation: generation, titleKey: key
        ))
        let meta = try #require(try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
        let candidates = try await rows(["a", "b"])
        remember("zz", kind: .series)
        guard case .channels(let deck, let remembered, _) = try await read(.film(candidates)) else {
            Issue.record("erwartet: Deck"); return
        }
        #expect(deck.versions.map(\.streamID) == ["a", "b"])
        #expect(remembered == nil, "die Zeile der Art „Serie“ gehört nicht zum Film")
        // Als Xtream-Serie getippt, sind die Film-Zeilen keine Kandidaten.
        #expect(try await read(.xtreamSeries(candidates)) == .ungrouped)
    }

    @Test func g10AndereQuelleErgibtUngrouped() async throws {
        twoVersions()
        let candidates = try await rows(["a", "b"])
        let other = UUID()
        let foreign = CachedChannelSnapshot(
            streamID: "b", name: "Titel", groupTitle: "Frei", kind: .vod, sourceID: other, titleKey: key
        )
        #expect(try await read(.film([candidates[0], foreign])) == .ungrouped)
    }

    // MARK: G11, G12, G13

    /// Downloads zählen nur auf Wunsch, nur fertige und nur als Fassungen des Decks (eine nicht im Deck stehende
    /// gesperrte Fassung bleibt wirkungslos); online gibt es keinen Abruf.
    @Test func g11DownloadsNurVonDeckFassungenUndNurAufWunsch() async throws {
        twoVersions()
        row("g", group: "Gesperrt", order: 3)
        finishedDownload("b")
        finishedDownload("g")
        finishedDownload("a", status: .downloading)
        let candidates = try await rows(["a", "b"])
        let hits = Mutex(0)
        let probe = ChannelCacheRepository.GroupedEntryProbe(beforeDownloadsRead: { hits.withLock { $0 += 1 } })
        guard case .channels(_, _, let online) = try await read(
            .film(candidates), locks: enforced(locked: ["Gesperrt"]), downloads: false, probe: probe
        ) else { Issue.record("erwartet: Deck"); return }
        #expect(online.isEmpty && hits.withLock { $0 } == 0, "online kein Abruf")
        guard case .channels(_, _, let offline) = try await read(
            .film(candidates), locks: enforced(locked: ["Gesperrt"]), downloads: true, probe: probe
        ) else { Issue.record("erwartet: Deck"); return }
        #expect(offline == ["b"], "fertig und im Deck; „g“ ist gesperrt, „a“ lädt noch")
        #expect(hits.withLock { $0 } == 1, "höchstens ein Abruf")
    }

    @Test func g12ToreOderSchalterZuNullZugriffe() async throws {
        twoVersions()
        let candidates = try await rows(["a", "b"])
        let hits = Mutex(0)
        let probe = ChannelCacheRepository.GroupedEntryProbe(
            deck: .init(attemptStarted: { hits.withLock { $0 += 1 } }),
            beforeRememberedRead: { hits.withLock { $0 += 1 } }, beforeDownloadsRead: { hits.withLock { $0 += 1 } }
        )
        #expect(try await read(.film(candidates), open: false, downloads: true, probe: probe) == .ungrouped)
        #expect(try await read(.film(candidates), enabled: false, downloads: true, probe: probe) == .ungrouped)
        #expect(hits.withLock { $0 } == 0, "weder Deck-Leser noch gemerkte Zeile noch Downloads")
        _ = try await read(.film(candidates), downloads: true, probe: probe)
        #expect(hits.withLock { $0 } == 3, "Gegenprobe: offen liest Deck, gemerkte Zeile und Downloads")
    }

    @Test func g13DoppelteZeilenDieJuengsteGilt() async throws {
        twoVersions()
        remember("a", at: 1)
        remember("b", at: 5)
        remember("a", at: 3)
        guard case .channels(_, let remembered, _) = try await read(.film(try await rows(["a", "b"]))) else {
            Issue.record("erwartet: Deck"); return
        }
        #expect(remembered == "b")
    }

    /// Q1 (Plan §28.8/28.9): Der Lesebaustein liefert je Titel genau die jüngste Zeile, auch unter vielen Zeilen
    /// anderer Titel und bei Dubletten desselben Titels. Der Abfrageplan selbst (Indexpräfix, ein Abruf mit
    /// `fetchLimit` 1) ist hier **nicht** belegbar — SwiftData legt das SQL nicht offen; er steht im SQL-Mitschnitt.
    @Test func q1LatestLiestJeTitelNurDieJuengsteZeile() throws {
        for index in 0..<300 {
            remember("a\(index)", at: Double(index), key: "t:\(index % 100)")
        }
        try container.mainContext.save()
        let context = ModelContext(container)
        let scope = TitleVersionLookup.Scope(sourceID: source, kind: .vod, titleKey: "t:7")
        let latest = try #require(try TitleVersionChoiceStore.latest(scope: scope, in: context))
        #expect(latest.anchor == .stream("a207"), "t:7 hat die Zeilen 7, 107, 207; die jüngste gilt")
        let none = TitleVersionLookup.Scope(sourceID: source, kind: .vod, titleKey: "t:fehlt")
        #expect(try TitleVersionChoiceStore.latest(scope: none, in: context) == nil)
    }

    @Test func leereKandidatenUndLesefehlerFallenNieAufEineFreigabe() async throws {
        twoVersions()
        #expect(try await read(.film([])) == .ungrouped)
        #expect(try await read(.xtreamSeries([])) == .ungrouped)
        #expect(try await read(.directory([])) == .ungrouped)
    }
}

/// G8 (Plan §28.8): das Serienverzeichnis der M3U-Quelle. Scope aus Quelle, Art `.series` und der bestätigten Kennung
/// des Decks (A8); die gemerkte Fassung ist eine Verzeichnisidentität und wirkt nur als Mitglied des Decks.
@MainActor
@Suite struct GroupedEntryDirectoryReaderTests: DirectoryDeckWorld {
    let source = UUID()
    let generation = UUID()
    let container: ModelContainer
    let key = "t:1"

    init() throws {
        container = try Self.makeWorldContainer(source: source, generation: generation)
    }

    private func snapshots(
        _ keys: [(String, String)], titleKey: String? = nil, locks: ContentLockSnapshot = .off
    ) async throws -> [CachedSeriesSnapshot] {
        let all = try #require(try await deck(keys[0].0, group: keys[0].1, titleKey: titleKey, locks: locks).deck?.versions)
        return keys.compactMap { key in all.first { $0.seriesKey == key.0 && $0.groupTitle == key.1 } }
    }

    private func read(
        _ rows: [CachedSeriesSnapshot], locks: ContentLockSnapshot = .off, enabled: Bool = true, open: Bool = true
    ) async throws -> GroupedEntryResult {
        try container.mainContext.save()
        let repository = ChannelCacheRepository.make(modelContainer: container)
        return try await TitleGroupingReadGate.$testOverride.withValue(open) {
            try await repository.groupedEntry(
                candidates: .directory(rows), locks: locks, userEnabled: enabled, wantsDownloads: true
            )
        }
    }

    private func remember(seriesKey: String, group: String?) {
        container.mainContext.insert(TitleVersionChoice(
            sourceID: source, kind: .series, titleKey: key, anchorSeriesKey: seriesKey, anchorGroupTitle: group,
            chosenAt: Date(timeIntervalSince1970: 1_000_001)
        ))
    }

    @Test func g8VerzeichnisDeckMitSerienankerUndDirektemRueckfall() async throws {
        dir("s", group: "Deutsch", order: 1)
        dir("s", group: "Englisch", order: 2)
        let rows = try await snapshots([("s", "Deutsch"), ("s", "Englisch")])
        guard case .directory(let deck, let none) = try await read(rows) else { Issue.record("erwartet: Deck"); return }
        #expect(deck.versions.count == 2 && none == nil)
        remember(seriesKey: "s", group: "Englisch")
        guard case .directory(_, let remembered) = try await read(rows) else { Issue.record("erwartet: Deck"); return }
        #expect(remembered == ref("s", group: "Englisch"))
        // Tor und Schalter zu: kein Deck, keine Freigabe.
        #expect(try await read(rows, enabled: false) == .ungrouped)
        #expect(try await read(rows, open: false) == .ungrouped)
    }

    @Test func gemerkteGruppeGesperrtVerlaesstDenLeserNicht() async throws {
        dir("s", group: "Deutsch", order: 1)
        dir("s", group: "Englisch", order: 2)
        dir("s", group: "Gesperrt", order: 3)
        remember(seriesKey: "s", group: "Gesperrt")
        let rows = try await snapshots([("s", "Deutsch"), ("s", "Englisch")])
        guard case .directory(_, let remembered) = try await read(rows, locks: enforced(locked: ["Gesperrt"])) else {
            Issue.record("erwartet: Deck"); return
        }
        #expect(remembered == nil)
    }

    @Test func ersterKandidatGesperrtErgibtEntryExcludedUndFremdeKennungUngrouped() async throws {
        dir("s", group: "Deutsch", order: 1)
        dir("s", group: "Gesperrt", order: 2)
        dir("t", group: "Deutsch", order: 3, key: "t:fremd")
        let rows = try await snapshots([("s", "Gesperrt"), ("s", "Deutsch")])
        #expect(try await read(rows, locks: enforced(locked: ["Gesperrt"])) == .entryExcluded)
        let mixed = try await snapshots([("s", "Deutsch")]) + (try await snapshots([("t", "Deutsch")], titleKey: "t:fremd"))
        #expect(try await read(mixed) == .ungrouped, "eine Zeile mit anderer Kennung steht nicht im Deck")
    }
}
