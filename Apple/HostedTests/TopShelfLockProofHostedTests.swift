import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVDesignSystem
import IPTVModels
import IPTVSync
import IPTVTopShelf
@testable import IPTVPlayer_iOS

/// B-876 PR 7b (H8): Die Top-Shelf-Bühne kennt keinen offenen Zustand. Karten aus gesperrten oder
/// erkannten Erwachsenen-Kategorien fehlen immer — auch nach einer offenen Sitzung.
@MainActor
@Suite struct TopShelfLockProofHostedTests {
    private let source = UUID()
    private let generation = UUID()
    private let container: ModelContainer
    private let image = TopShelfImageFile(
        name: TopShelfImageFile.name(for: URL(string: "https://anbieter.example/cover.jpg")!)
    )!

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        container.mainContext.insert(meta)
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .vod, groupTitle: "Kino", channelCount: 5, generation: generation
        ))
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .vod, groupTitle: "Privat", channelCount: 5,
            generation: generation, adultChannelCount: 5
        ))
        for (id, group) in [("ok", "Kino"), ("flagged", "Privat")] {
            container.mainContext.insert(CachedChannel(
                streamID: id, name: id, groupTitle: group, kind: .vod, sourceID: source, generation: generation
            ))
        }
        try? container.mainContext.save()
    }

    private func entry(_ id: String, section: TopShelfStageEntry.Section = .discover) -> TopShelfStageEntry {
        TopShelfStageEntry(
            section: section, title: id, imageFile: image, progress: nil,
            link: TopShelfDeepLink(kind: .vod, sourceID: source, streamID: id)!
        )!
    }

    private var file: TopShelfStageFile {
        TopShelfStageFile(generatedAt: Date(timeIntervalSince1970: 1_000), entries: [
            entry("ok"), entry("flagged"), entry("weg")
        ])
    }

    private var realProof: TopShelfStageMapping.LockProof {
        let container = container
        return { sourceID, kind, ids, locks in
            try await ChannelCacheRepository.make(modelContainer: container).provenStreamIDs(
                sourceID: sourceID, kind: kind, streamIDs: ids, locks: locks
            )
        }
    }

    private func ids(_ outcome: TopShelfStageMapping.LockOutcome) -> [String]? {
        guard case .write(let written) = outcome else { return nil }
        return written.entries.map(\.link.streamID)
    }

    /// Markierte und gesperrte Karten fehlen: nur der nachweislich erlaubte Eintrag bleibt.
    @Test func flaggedAndUnprovenEntriesAreAlwaysMissing() async {
        let locks = ContentLockSnapshot.enforced(ContentLockList()!)
        #expect(ids(await TopShelfStageMapping.proven(file, locks: locks, prove: realProof)) == ["ok"])
    }

    /// Auch nach einer offenen Sitzung: Mit PIN ist der Stand der Bühne immer greifend.
    @Test func anOpenSessionStillProvesAgainstTheEnforcingList() async {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: PasscodeAuthenticator(), isOffered: true
        )
        await model.load()
        guard let pin = ParentalPIN("1234"), await model.beginNewPIN(pin, purpose: .setUp) == .ready else {
            Issue.record("PIN-Einrichtung nicht möglich"); return
        }
        #expect(await model.confirmNewPIN(pin) == .saved)
        // Die Sitzung ist offen: Der Sperrstand der Listen ist „offen", der der Bühne nicht.
        #expect(model.lockSnapshot == .unlocked)
        guard case .enforced = model.topShelfLocks else { Issue.record("enforced erwartet"); return }
        #expect(ids(await TopShelfStageMapping.proven(file, locks: model.topShelfLocks, prove: realProof)) == ["ok"])
    }

    private struct PasscodeAuthenticator: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    /// Ohne PIN kein Nachweis und keine Abfrage: dieselbe Datei.
    @Test func withoutAnEnforcingLockNothingIsProvenOrRead() async {
        nonisolated(unsafe) var calls = 0
        let counting: TopShelfStageMapping.LockProof = { _, _, ids, _ in calls += 1; return Set(ids) }
        for locks in [ContentLockSnapshot.off, .unlocked] {
            #expect(await TopShelfStageMapping.proven(file, locks: locks, prove: counting) == .write(file))
        }
        #expect(calls == 0)
    }

    /// Je Quelle und Art genau ein Nachweis, nicht je Eintrag.
    @Test func entriesAreProvenInOneBracketPerSourceAndKind() async {
        nonisolated(unsafe) var calls: [[String]] = []
        let recording: TopShelfStageMapping.LockProof = { _, _, ids, _ in calls.append(ids); return Set(ids) }
        _ = await TopShelfStageMapping.proven(
            file, locks: .enforced(ContentLockList()!), prove: recording
        )
        #expect(calls.count == 1)
        #expect(Set(calls[0]) == ["ok", "flagged", "weg"])
    }

    /// Scheitert der Nachweis, wird nichts geschrieben; „alles gesperrt" leert die Bühne.
    @Test func aFailedProofWritesNothingAndLockEverythingClears() async {
        struct Failure: Error {}
        let failing: TopShelfStageMapping.LockProof = { _, _, _, _ in throw Failure() }
        #expect(await TopShelfStageMapping.proven(
            file, locks: .enforced(ContentLockList()!), prove: failing
        ) == .skip)
        #expect(await TopShelfStageMapping.proven(file, locks: .lockEverything, prove: realProof) == .clear)
    }

    /// **B-902 PR 4b (Plan 11):** Eine Karte aus der markierten Kategorie, deren Kartenbild ein
    /// gespeichertes TMDB-Plakat ist, fehlt in der Bühnen-Datei — das Plakat ist eine Anzeige und
    /// schaltet nichts frei. Die Datei entsteht mit der Standard-Freischaltung (TMDB offen) und läuft
    /// danach durch denselben Nachweis wie jede Bühne.
    @Test func aFlaggedCardWithAStoredTMDBPosterStaysOutOfTheFile() async {
        let tmdb = "https://image.tmdb.org/t/p/w500/plakat.jpg"
        func karte(_ id: String, group: String) -> HomeCard {
            HomeCard(
                id: id,
                target: .channel(CachedChannel(
                    streamID: id, name: id, logoURL: "https://anbieter.example/\(id).jpg",
                    groupTitle: group, kind: .vod, sourceID: source, generation: generation
                )),
                item: CatalogItem(
                    title: id, year: "", genre: "", kind: .film, gradientTop: .black, gradientBottom: .black,
                    posterURLString: tmdb
                )
            )
        }
        let kandidaten = [karte("ok", group: "Kino"), karte("flagged", group: "Privat")]
        let datei = TopShelfStageMapping.file(
            continueCards: [], discoverCards: kandidaten, generatedAt: Date(timeIntervalSince1970: 1_000),
            imageFile: { _ in image }
        )
        #expect(datei.entries.map(\.link.streamID) == ["ok", "flagged"], "Vorbedingung: beide haben ein Bild.")

        let locks = ContentLockSnapshot.enforced(ContentLockList()!)
        #expect(ids(await TopShelfStageMapping.proven(datei, locks: locks, prove: realProof)) == ["ok"])
    }
}
