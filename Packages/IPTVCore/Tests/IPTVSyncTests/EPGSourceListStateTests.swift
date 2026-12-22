import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 6a, Plan §24.4: Die Liste „TV-Programm“ als reine Funktion — Zeilen, Altfeld, Adressurteil, Hinweise,
/// Kurzwert. Kein Speicher, keine Uhr; die Zeilen entstehen aus Werten.
@Suite struct EPGSourceListStateTests {
    // MARK: - Gerüst

    private func playlist(
        _ id: UUID = UUID(), name: String = "Playlist", kind: SourceKind = .m3uURL, marker: Bool = false,
        ref: UUID? = UUID(), createdAt: TimeInterval = 0
    ) -> Source {
        let source = Source(kind: kind, displayName: name, credentialRef: ref)
        source.id = id
        source.createdAt = epgT0.addingTimeInterval(createdAt)
        source.epgOverrideSetAt = marker ? epgT0 : nil
        return source
    }

    private func models(_ rows: [EPGChangeRow]) -> [EPGSourceChange] { rows.map { $0.makeModel() } }

    private func build(
        _ sources: [Source], _ rows: [EPGChangeRow] = [], metas: [CachedSourceMeta] = [],
        addresses: EPGSourceAddressSnapshot? = nil
    ) -> EPGSourceListState {
        EPGSourceListState.build(sources: sources, changes: models(rows), metas: metas, addresses: addresses)
    }

    /// Eine eigene Quelle: `create` mit Adressfassung, Name und Platz.
    private func create(
        _ entry: UUID, version: UUID = UUID(), name: String = "Quelle", index: Int = 0, flag: Bool = true
    ) -> EPGChangeRow {
        epgRow(.create, entry, name: name, version: version, flag: flag, index: index)
    }

    private func meta(
        _ store: UUID, refreshed: TimeInterval? = nil, generation: UUID? = nil, custom: Bool = false,
        failure: EPGProgrammeFailureWord? = nil
    ) -> CachedSourceMeta {
        let meta = CachedSourceMeta(sourceID: store, lastRefreshedAt: epgT0, activeProgrammeGeneration: generation)
        meta.lastProgrammeRefreshAt = refreshed.map { epgT0.addingTimeInterval($0) }
        meta.epgOriginRaw = custom ? M3UEPGAddressResolution.Origin.custom.storageRaw : nil
        meta.programmeFailureWord = failure
        return meta
    }

    // MARK: - U-07 Zeilen entstehen und verschwinden

    @Test func aDeletedSourceIsNeverListed() {
        let kept = UUID(), gone = UUID()
        let rows = [
            create(kept, name: "Bleibt", index: 0), create(gone, name: "Weg", index: 1),
            epgRow(.delete, gone, counter: 1, at: 5)
        ]
        let state = build([], rows)
        #expect(state.ownRows.map(\.id) == [kept])
        #expect(state.ownRows.first?.name == "Bleibt")
        // Auch die Löschzeile allein (Quelle noch nicht eingetroffen) listet nichts.
        #expect(build([], [epgRow(.delete, UUID(), counter: 1)]).ownRows.isEmpty)
    }

    @Test func providerRowsExistOnlyForLivePlaylists() {
        let first = UUID(), second = UUID(), vanished = UUID()
        let sources = [
            playlist(second, name: "Zweite", createdAt: 20), playlist(first, name: "Erste", createdAt: 10),
            // Doppelte Zeile derselben Kennung (CloudKit): trotzdem genau eine Anbieter-Zeile.
            playlist(first, name: "Erste", createdAt: 11)
        ]
        let rows = [
            epgRow(.providerEnabled, vanished, counter: 1, flag: false),
            epgRow(.providerEnabled, first, counter: 1, flag: false)
        ]
        let state = build(sources, rows)
        #expect(state.providerRows.map(\.id) == [first, second], "Anordnung nach createdAt, nur lebende Playlists")
        #expect(state.providerRows.allSatisfy { $0.kind == .provider })
        #expect(state.providerRows.map(\.isOn) == [false, true], "Die Zeile einer verschwundenen Playlist wirkt nicht")
        #expect(state.providerRows.map(\.name) == ["Erste", "Zweite"])
    }

    @Test func ownRowsFollowTheFoldOrderWithTheDefaultNamePosition() {
        let a = UUID(), b = UUID(), c = UUID()
        let rows = [create(a, name: "", index: 2), create(b, name: "B", index: 0), create(c, name: "C", index: 1)]
        let state = build([], rows)
        #expect(state.ownRows.map(\.id) == [b, c, a])
        #expect(state.ownRows.map(\.position) == [1, 2, 3])
        #expect(state.ownRows.last?.name == "", "Der Vorgabename „Eigene Quelle n“ entsteht erst in der Oberfläche")
    }

    // MARK: - U-08 / U-09 Altfeld

    @Test func anUnadoptedLegacyFieldIsListedAndItsProviderShowsOff() {
        let marked = UUID(), plain = UUID(), xtream = UUID()
        let sources = [
            playlist(marked, name: "Mit Altfeld", marker: true, createdAt: 1),
            playlist(plain, name: "Ohne", createdAt: 2),
            playlist(xtream, name: "Xtream", kind: .xtream, marker: true, createdAt: 3)
        ]
        let state = build(sources)
        let legacy = state.ownRows.filter { $0.kind == .legacy }
        #expect(legacy.map(\.playlistID) == [marked], "Nur ein M3U-Marker-Altfeld erscheint")
        #expect(legacy.first?.id == EPGLegacyAdoption.entryID(forPlaylist: marked))
        #expect(legacy.first?.isOn == true)
        #expect(legacy.first?.target == .provider(playlist: marked))
        let providers = Dictionary(uniqueKeysWithValues: state.providerRows.map { ($0.id, $0.isOn) })
        #expect(providers[marked] == false, "§5.1: Mit eigener Adresse im Altfeld ist der Anbieter ohne Wahl aus")
        #expect(providers[plain] == true)
        #expect(providers[xtream] == true, "Der Marker einer Xtream-Quelle ist kein Altfeld")
        // Eine ausdrückliche Wahl gilt vor der Vorgabe.
        let chosen = build(sources, [epgRow(.providerEnabled, marked, counter: 1, flag: true)])
        #expect(chosen.providerRows.first { $0.id == marked }?.isOn == true)
    }

    @Test func adoptionKeepsTheRowIdentity() {
        let playlistID = UUID()
        let entry = EPGLegacyAdoption.entryID(forPlaylist: playlistID)
        let sources = [playlist(playlistID, name: "Meine", marker: true)]
        let before = build(sources)
        #expect(before.ownRows.map(\.id) == [entry])
        #expect(before.ownRows.first?.kind == .legacy)
        // Auf einem anderen Gerät übernommen: dieselbe Kennung, jetzt eine Quelle der Liste.
        let adopted = build(sources, [epgRow(.adopt, entry, name: "XMLTV-Adresse von Meine", version: UUID(), flag: true, index: 0, playlist: playlistID)])
        #expect(adopted.ownRows.map(\.id) == [entry])
        #expect(adopted.ownRows.first?.kind == .own)
        #expect(adopted.ownRows.first?.playlistID == playlistID)
        #expect(adopted.providerRows.first?.isOn == false, "Übernommen und ohne eigene Wahl: Anbieter aus")
    }

    @Test func legacyRowsFollowTheOwnSourcesInAStableOrder() {
        let ids = (0..<3).map { _ in UUID() }
        let own = UUID()
        let sources = ids.enumerated().map { playlist($1, marker: true, createdAt: Double(10 - $0)) }
        let state = build(sources, [create(own)])
        #expect(state.ownRows.first?.id == own)
        let expected = ids.sorted { epgUUIDPrecedes($0, $1) }.map { EPGLegacyAdoption.entryID(forPlaylist: $0) }
        #expect(Array(state.ownRows.dropFirst()).map(\.id) == expected)
    }

    // MARK: - U-14 sechs eingeschaltete

    @Test func theSixthEnabledSourceShowsNotUsed() {
        let ids = (0..<6).map { _ in UUID() }
        let rows = ids.enumerated().map { create($1, name: "Q\($0)", index: $0) }
        let state = build([], rows)
        #expect(state.ownRows.map(\.isEffective) == [true, true, true, true, true, false])
        #expect(state.ownRows.map(\.isOn) == Array(repeating: true, count: 6))
        #expect(state.ownRows.last?.target == nil)
        #expect(EPGSourceRowStatus.resolve(row: state.ownRows[5], run: nil)?.phase == .notUsed)
        #expect(EPGSourceRowStatus.resolve(row: state.ownRows[4], run: nil)?.phase == .notLoaded)
        #expect(state.effectiveOwnCount == 5)
    }

    @Test func theShortValueCountsEffectiveOwnSources() {
        let one = UUID(), two = UUID(), off = UUID()
        let marked = UUID()
        let sources = [playlist(marked, marker: true)]
        let rows = [create(one, index: 0), create(two, index: 1), create(off, index: 2, flag: false)]
        let state = build(sources, rows)
        // zwei wirksame eigene Quellen + das Altfeld; die ausgeschaltete zählt nicht
        #expect(state.effectiveOwnCount == 3)
        #expect(build([]).effectiveOwnCount == 0)
    }

    // MARK: - U-05 / A-7 Adressurteil mit der aktuellen Zeile

    @Test func availabilityIsJudgedAgainstTheCurrentVersion() {
        let entry = UUID(), first = UUID(), second = UUID()
        let created = create(entry, version: first)
        let snapshot = EPGSourceAddressSnapshot(localVersions: [entry: [first]])
        #expect(build([], [created], addresses: snapshot).ownRows.first?.address == .local)
        // Dieselbe Lesung, aber die Zeile nennt inzwischen eine neuere Fassung, die hier nicht liegt: Das Urteil
        // folgt der Zeile, nicht dem Schnappschuss.
        let changed = [created, epgRow(.address, entry, counter: 1, at: 10, version: second)]
        #expect(build([], changed, addresses: snapshot).ownRows.first?.address == .missing)
        let later = EPGSourceAddressSnapshot(localVersions: [entry: [first, second]])
        #expect(build([], changed, addresses: later).ownRows.first?.address == .local)
    }

    @Test func anEntryTheSnapshotNeverReadIsUnknownNotMissing() {
        let entry = UUID()
        let rows = [create(entry)]
        #expect(build([], rows, addresses: nil).ownRows.first?.address == .unknown)
        #expect(build([], rows, addresses: EPGSourceAddressSnapshot()).ownRows.first?.address == .unknown)
        let unreadable = EPGSourceAddressSnapshot(localVersions: [entry: []], unreadableEntries: [entry])
        #expect(build([], rows, addresses: unreadable).ownRows.first?.address == .unknown)
        let empty = EPGSourceAddressSnapshot(localVersions: [entry: []])
        #expect(build([], rows, addresses: empty).ownRows.first?.address == .missing, "Gelesen und leer heißt fehlt")
    }

    @Test func aSwappedCredentialRefMakesTheAddressUnknown() {
        let id = UUID(), read = UUID(), swapped = UUID()
        let snapshot = EPGSourceAddressSnapshot(legacy: [id: .init(credentialRef: read, isPresent: false)])
        func address(_ ref: UUID?) -> EPGSourceAddressState? {
            build([playlist(id, marker: true, ref: ref)], addresses: snapshot).ownRows.first?.address
        }
        #expect(address(read) == .missing, "Zur gelesenen Referenz gilt der Befund")
        #expect(address(swapped) == .unknown, "Eine andere Referenz derselben Zeile: unbekannt bis zur neuen Lesung")
        #expect(address(nil) == .unknown)
        let present = EPGSourceAddressSnapshot(legacy: [id: .init(credentialRef: read, isPresent: true)])
        #expect(build([playlist(id, marker: true, ref: read)], addresses: present).ownRows.first?.address == .local)
    }

    // MARK: - U-12 Hinweise (Aufbau über die Metazeile)

    @Test func theProviderNoteComesFromTheChosenProgrammeMetaRow() {
        let playlistID = UUID()
        let entry = EPGLegacyAdoption.entryID(forPlaylist: playlistID)
        let adopt = epgRow(.adopt, entry, name: "Mein Guide", version: UUID(), flag: true, index: 0, playlist: playlistID)
        let sources = [playlist(playlistID, name: "Anbieter", marker: true)]
        // Vorgabe + E wirksam ohne eigenen Bestand → „Zeigt den bisherigen Stand“.
        let keeps = build(sources, [adopt]).providerRows.first?.note
        #expect(keeps == .keepsPreviousState(replacement: "Mein Guide"))
        // E hat einen eigenen Bestand → kein Hinweis mehr.
        let loaded = build(sources, [adopt], metas: [meta(entry, refreshed: 5, generation: UUID(), custom: true)])
        #expect(loaded.providerRows.first?.note == nil)
        // Ausdrücklich an, P dient als Stellvertreter (Marker + custom), die Adresse von E liegt hier → „Wartet“.
        let explicit = [adopt, epgRow(.providerEnabled, playlistID, counter: 1, flag: true)]
        let proxyMeta = meta(playlistID, refreshed: 5, generation: UUID(), custom: true)
        let local = EPGSourceAddressSnapshot(localVersions: [entry: Set([adopt.addressVersionID].compactMap { $0 })])
        let waits = build(sources, explicit, metas: [proxyMeta], addresses: local).providerRows.first?.note
        #expect(waits == .waitsForReplacement(replacement: "Mein Guide"))
        // Ohne lokale Adresse von E läuft der Anbieter-Import weiter: kein Hinweis.
        let blind = build(sources, explicit, metas: [proxyMeta], addresses: EPGSourceAddressSnapshot(localVersions: [entry: []]))
        #expect(blind.providerRows.first?.note == nil)
        // Eine Playlist ohne Übernahme trägt nie einen Hinweis.
        #expect(build([playlist(UUID())]).providerRows.first?.note == nil)
    }

    // MARK: - Meta-Wahl und Status der Anzeige

    @Test func theStatusReadsTheRowTheProgrammeReaderChooses() {
        let entry = UUID()
        let older = meta(entry, refreshed: 100, generation: UUID())
        older.lastRefreshedAt = epgT0.addingTimeInterval(-50)
        let younger = meta(entry, refreshed: 900)
        younger.lastRefreshedAt = epgT0
        // Der Leser wählt die jüngste Zeile **mit Marker** (B-939), nicht die jüngste überhaupt.
        let state = build([], [create(entry)], metas: [younger, older])
        #expect(state.ownRows.first?.lastRefreshAt == epgT0.addingTimeInterval(100))
    }

    @Test func aStoredFailureWordReachesTheRowOnlyForOwnSources() {
        let entry = UUID(), playlistID = UUID()
        let metas = [meta(entry, failure: .blocked), meta(playlistID, failure: .download)]
        let state = build([playlist(playlistID)], [create(entry)], metas: metas)
        #expect(state.ownRows.first?.storedFailure == .blocked)
        #expect(state.providerRows.first?.storedFailure == nil, "N-3: Anbieter-Fehler nur aus dem Brett dieser Sitzung")
    }
}
