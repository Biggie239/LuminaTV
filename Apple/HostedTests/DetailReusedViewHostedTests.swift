import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVModels
@testable import IPTVMetadata
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-972 (Datengrenze MDBList): Dieselbe Ansicht zeigt nacheinander zwei Titel (B-608). Solange der zweite keinen eigenen
/// vertrauenswürdigen Treffer hat, darf **kein** Abruf entstehen — auch keiner mit der Nummer des ersten.
@Suite(.serialized) @MainActor struct DetailReusedViewHostedTests {
    enum Page: CaseIterable { case film, series, playlistSeries }

    @Observable final class Navigator { var showsSecond = false }

    /// Beide Titel an derselben Stelle: SwiftUI behält die Ansicht samt Zustand und tauscht nur die Eingaben.
    private struct Host: View {
        let page: Page
        let navigator: Navigator
        let first: SourceSnapshot
        let second: SourceSnapshot
        let script: SeriesLoadScript
        let playlist: M3ULoadScript

        private var source: SourceSnapshot { navigator.showsSecond ? second : first }
        private var title: String { navigator.showsSecond ? "Zweiter Titel (2001)" : "Erster Titel (1999)" }

        var body: some View {
            // **Gleiche Anbieter-Kennung in zwei Quellen:** Der Wechsel steckt allein in Quelle und Name.
            switch page {
            case .film:
                MovieDetailScreen(
                    item: PlayableItem(
                        channelSnapshot: CachedChannelSnapshot(
                            streamID: "a", name: title, groupTitle: "Filme", kind: .vod, sourceID: source.id
                        ),
                        title: title
                    ),
                    fallbackLogoURL: nil, source: source, listTMDBID: navigator.showsSecond ? nil : 603,
                    makeTMDBAccess: { nil }
                )
            case .series:
                SeriesDetailScreen(
                    seriesStreamID: "a", seriesTitle: title, seriesLogoURL: nil, source: source,
                    listTMDBID: navigator.showsSecond ? nil : 603, makeTMDBAccess: { nil }, loading: script.loading
                )
            case .playlistSeries:
                M3USeriesDetailScreen(series: series, source: source, makeTMDBAccess: { nil }, loading: playlist.loading)
            }
        }

        private var series: CachedSeriesSnapshot {
            DetailReusedViewHostedTests.row(source: source, title: title)
        }
    }

    static func row(source: SourceSnapshot, title: String) -> CachedSeriesSnapshot {
        CachedSeriesSnapshot(
            sourceID: source.id, groupTitle: "Serien", seriesKey: "a", displayTitle: title, logoURL: nil, episodeCount: 1
        )
    }

    private func source(_ kind: SourceKind) -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: kind, displayName: "Test", credentialRef: UUID(), createdAt: Date())
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Der erste Titel hat einen lokal bekannten, vertrauenswürdigen Treffer (603).
    private func seedFirstTitle(in container: ModelContainer, mediaType: TitleMediaType) async throws {
        let identity = try #require(EnrichmentIdentity(title: "Erster Titel (1999)", mediaType: mediaType))
        try await TMDBTitleStore.make(modelContainer: container).store(
            TMDBTitleDetails(
                tmdbID: 603, mediaType: mediaType, year: 1999, matchedTitle: "Erster Titel", hasFullDetails: false,
                artworkLanguage: MetadataContentLanguage.current.rawValue
            ),
            searchKey: identity.searchKey
        )
    }

    private func makeService(_ calls: RatingsCallLog) throws -> MDBListService {
        // Jeder Wechsel lässt den gespeicherten Stand veralten: Ein zweiter Auftrag für 603 ginge deshalb wirklich hinaus.
        nonisolated(unsafe) let defaults = UserDefaults(suiteName: "DetailReusedView.\(UUID().uuidString)") ?? .standard
        let answer = Data(SeriesVersionClassHostedTests.ratingsJSON.utf8)
        return MDBListService(
            modelContainer: try ModelContainerFactory.makeInMemoryContainer(), defaults: defaults,
            transport: MDBListTransport { url in
                calls.add(url)
                return MDBListTransport.Response(
                    statusCode: 200, data: answer, rateLimitLimit: 1_000,
                    rateLimitRemaining: 900, rateLimitReset: Int(Date().timeIntervalSince1970) + 3_600
                )
            },
            keyStore: InMemoryRatingsKey(),
            clock: MDBListClock(
                wall: { Date().addingTimeInterval(Double(calls.visits) * 30 * 86_400) },
                monotonic: { ProcessInfo.processInfo.systemUptime }, sleep: { _ in }
            )
        )
    }

    @Test(arguments: Page.allCases)
    func theSecondTitleNeverFetchesTheMatchOfTheFirst(page: Page) async throws {
        let kind: SourceKind = page == .series ? .xtream : .m3uURL
        let first = source(kind), second = source(kind)
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try await seedFirstTitle(in: container, mediaType: page == .film ? .movie : .tv)
        let calls = RatingsCallLog()
        let service = try makeService(calls)
        let script = SeriesLoadScript()
        script.set(.init(info: nil, seasons: nil, episodesBySeasonNumber: [:]), for: "a")
        let playlist = M3ULoadScript()
        for (owner, title) in [(first, "Erster Titel (1999)"), (second, "Zweiter Titel (2001)")] {
            let ref = try #require(SeriesDirectoryRef(Self.row(source: owner, title: title)))
            playlist.set([CachedChannelSnapshot(
                streamID: "a-1", name: "Folge 1", groupTitle: "Serien", kind: .series, sourceID: owner.id, seriesKey: "a",
                seasonNumber: 1, episodeNumber: 1
            )], for: ref)
        }
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
        )
        let navigator = Navigator()
        let root = NavigationStack {
            Host(page: page, navigator: navigator, first: first, second: second, script: script, playlist: playlist)
        }
            .environment(\.downloadUIController, .live(lockBox: model.snapshotBox))
            .environment(\.mdblistService, service)
            .environment(model)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(DetailMetadataStore(catalogGeneration: DetailCatalogGeneration()))
            .modelContainer(container)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()

        await wait { calls.titles == 1 }
        #expect(calls.titles == 1, "\(page): der erste Titel ruft seine Wertungen ab")
        calls.nextVisit()
        navigator.showsSecond = true
        try await Task.sleep(for: .milliseconds(900))
        #expect(calls.titles == 1, "\(page): der zweite Titel hat keinen eigenen Treffer: \(calls.paths)")
        // Gegenprobe, dass ein Abruf möglich gewesen wäre: zurück beim ersten Titel geht er hinaus.
        calls.nextVisit()
        navigator.showsSecond = false
        await wait { calls.titles == 2 }
        #expect(calls.titles == 2, "\(page): \(calls.paths)")
        window.isHidden = true
        window.rootViewController = nil
    }
}

private final class RatingsCallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    private var count = 0
    var visits: Int { lock.withLock { count } }
    func nextVisit() { lock.withLock { count += 1 } }
    func add(_ url: URL) { lock.withLock { list.append(url.path) } }
    var paths: [String] { lock.withLock { list } }
    var titles: Int { paths.filter { $0.hasPrefix("/tmdb/") }.count }
}

private struct InMemoryRatingsKey: CredentialStoring {
    func save(credentialRef: UUID, secret: Data) throws {}
    func load(credentialRef: UUID) throws -> Data {
        guard credentialRef == MDBListKeyConfiguration.keyRef else { throw KeychainCredentialStoreError.notFound }
        return Data("abcdefghijklmnopqrstuvwxy".utf8)
    }
    func delete(credentialRef: UUID) {}
}
#endif
