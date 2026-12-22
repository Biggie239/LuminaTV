#if DEBUG
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import SwiftData
import SwiftUI

/// Prüfstand des frühen Tipps auf „Abspielen“ (B-908 P4d-1, nur DEBUG, nur UI-Tests).
///
/// Startargument `-UITestTVTap <Fall>`: Die App zeigt die **echte, gepushte** `MovieDetailScreen` über `MovieDetailEntry` in
/// einer Tab-Leiste mit Navigationsstapel — mit der Fassungswahl-Betriebsart an (`platformAllows`, dazu
/// `-debugTitleGroupingReadGate YES`), damit der Titelstand liest. Quelle und Film sind erfunden und liegen lokal; TMDB hat keinen
/// Zugang, Deck, Titelstand und Fortschritt kommen aus netzfreien Lesern über die vorhandenen Nähte. Die Lesungen eines Falls
/// **halten an, bis der erste Tastendruck der Seite quittiert ist** (`DetailVersionProbe.tapCount`) und kommen danach nach
/// `releaseDelay` Sekunden. Ein Start öffnet keinen Player, sondern wird von der Prüfnaht festgehalten (`recordsOnly`).
/// Kein Produktionsschalter: Im Release-Build gibt es weder Argument noch Code.
enum TVMovieTapFixture {
    enum Case: String {
        /// Der eigene Fortschritt liest noch und liefert danach einen Fortsetzpunkt (HF8).
        case resumeSlow
        /// Der eigene Fortschritt ist aufgelöst (ohne Fortsetzpunkt), der Titelstand liest noch und bringt danach einen
        /// Fremdstand (TV3).
        case standSlow
        /// Wie `standSlow`, aber der eigene Fortschritt hat einen Fortsetzpunkt: „Neu starten“ steht schon da.
        case standSlowResume
        /// Alles sofort bereit, ohne Fortsetzpunkt (Gegenprobe).
        case ready
    }

    static let argument = "-UITestTVTap"
    /// Sekunden von der quittierten Taste bis zum Eintreffen der angehaltenen Lesungen.
    static let releaseDelay = 3.0

    static func requestedCase(in arguments: [String] = ProcessInfo.processInfo.arguments) -> Case? {
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else { return nil }
        return Case(rawValue: arguments[index + 1])
    }

    /// Ein Fortschrittsstand aus einem echten `WatchProgressRepository` über dem Speicher-Container der Seite (ein zweiter
    /// Speicher-Container im Speicher teilte sich den Store mit dem ersten und lieferte nichts).
    static func snapshot(container: ModelContainer, streamID: String, sourceID: UUID, position: Double) async -> WatchProgressSnapshot? {
        let repository = WatchProgressRepository.make(modelContainer: container)
        try? await repository.record(streamID: streamID, sourceID: sourceID, kind: .vod, position: position, duration: 7_080)
        return try? await repository.progress(streamID: streamID, sourceID: sourceID, kind: .vod)
    }

    /// Hält an, bis die Seite den ersten Tastendruck quittiert hat, dann `releaseDelay` Sekunden.
    static func waitForAcknowledgedPress(_ probe: DetailVersionProbe) async {
        while await MainActor.run(body: { probe.tapCount }) == 0 { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .seconds(releaseDelay))
    }
}

struct TVMovieTapHarness: View {
    private static let streamID = "tap-film"
    private static let title = "Der Leuchtturm von Sankt Ödenwald"

    let fixture: TVMovieTapFixture.Case
    @State private var container: ModelContainer?
    @State private var source: SourceSnapshot
    @State private var tab = 1
    @State private var path = [1]
    @State private var probe: DetailVersionProbe
    @State private var parental = ParentalControlModel(
        store: InMemoryParentalControlStore(), authenticator: TVDeviceOwnerAuthenticator(), isOffered: false
    )
    @State private var lastPlay = "keiner"
    @State private var starts = 0

    init(fixture: TVMovieTapFixture.Case) {
        self.fixture = fixture
        let made = try? ModelContainerFactory.makeInMemoryContainer()
        let row = Source(kind: .m3uURL, displayName: "Prüfstand Tipp")
        made?.mainContext.insert(row)
        try? made?.mainContext.save()
        let recording = DetailVersionProbe()
        recording.recordsOnly = true
        _probe = State(initialValue: recording)
        _container = State(initialValue: made)
        _source = State(initialValue: SourceSnapshot(
            id: row.id, kind: .m3uURL, displayName: row.displayName, credentialRef: nil, createdAt: Date()
        ))
    }

    var body: some View {
        if let container {
            TabView(selection: $tab) {
                Tab("Start", systemImage: "house.fill", value: 0) { Color.clear }
                Tab("Film", systemImage: "film", value: 1) {
                    NavigationStack(path: $path) {
                        Color.clear
                            .navigationDestination(for: Int.self) { _ in page }
                    }
                }
            }
            .environment(parental)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(DetailMetadataStore())
            .modelContainer(container)
            .overlay(alignment: .topLeading) { marker("Wiedergabe: \(lastPlay)") }
            .overlay(alignment: .topTrailing) { marker("Starts: \(starts)") }
            .task {
                while !Task.isCancelled {
                    refresh()
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
        }
    }

    private func marker(_ text: String) -> some View {
        // raster-ausnahme: unsichtbares Prüfelement des DEBUG-Prüfstands, kein Layoutmaß
        Color.clear.frame(width: 1, height: 1).accessibilityElement().accessibilityLabel(Text(verbatim: text))
    }

    /// Übernimmt, was die Prüfnaht festgehalten hat: der jüngste Start und ihre Zahl.
    private func refresh() {
        starts = probe.opened.count
        guard let last = probe.opened.last else { return }
        lastPlay = (last.policy == .fromStart ? "von vorn" : "automatisch") + (last.titleResume ? " mit Titelstand" : "")
    }

    /// Die echte Seite über ihre Hülle: Betriebsart an (auch auf dem Apple TV), netzfreie Leser.
    private var page: some View {
        let probe = probe
        let sourceID = source.id
        let fixture = fixture
        let loading = MovieDetailLoading(
            readProgress: { container, streamID, _, _ in
                switch fixture {
                case .resumeSlow:
                    await TVMovieTapFixture.waitForAcknowledgedPress(probe)
                    return await TVMovieTapFixture.snapshot(container: container, streamID: streamID, sourceID: sourceID, position: 2_400)
                case .standSlowResume:
                    return await TVMovieTapFixture.snapshot(container: container, streamID: streamID, sourceID: sourceID, position: 2_400)
                case .standSlow, .ready:
                    return nil
                }
            },
            probe: probe
        )
        let readStand: DetailVersionSwitch.StandRead = { container, _, _, _ in
            switch fixture {
            case .standSlow, .standSlowResume:
                await TVMovieTapFixture.waitForAcknowledgedPress(probe)
                guard let foreign = await TVMovieTapFixture.snapshot(
                    container: container, streamID: "tap-andere-fassung", sourceID: sourceID, position: 3_000
                )
                else { return .own }
                let own = fixture == .standSlowResume
                    ? await TVMovieTapFixture.snapshot(container: container, streamID: Self.streamID, sourceID: sourceID, position: 2_400) : nil
                return TitleStandReading(title: .foreign(foreign), ownSnapshot: own)
            case .resumeSlow, .ready:
                return .own
            }
        }
        return MovieDetailEntry(
            snapshot: CachedChannelSnapshot(
                streamID: Self.streamID, name: Self.title, groupTitle: "Filme", kind: .vod, sourceID: source.id
            ),
            source: source,
            readDeck: { _, _, _, _ in .ungrouped },
            readStand: readStand,
            loading: loading,
            makeTMDBAccess: { nil },
            visit: DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: true, platformAllows: true),
            probe: probe
        )
    }
}
#endif
