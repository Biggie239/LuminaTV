import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R7c (Hosted): Gemeinsamer Aufbau der Messtests am echten Film- und Serien-Raster
/// (`CatalogGroupGridScreen`, `SeriesGroupGridScreen`).
///
/// **Unabhängig vom Host-Zustand** (Lehre aus #773 und #774): Jeder Aufbau bekommt einen eigenen
/// In-Memory-Speicher mit eigenen Daten, eigene `UserDefaults` mit fester Namenssortierung (kein Filter und
/// keine Sortierung aus einem früheren Lauf) und ein Jugendschutz-Modell ohne PIN. Das Raster hört auf kein
/// prozessweites Speicher-Signal; ein fremdes Speichern im selben Prozess lässt es unberührt.
@MainActor enum PosterGridMeasureHarness {
    enum Screen: String, CaseIterable, Sendable {
        case movies
        case series
        /// R8a-2: Live-Senderliste (`ChannelGroupScreen`); nur der Navigationstest läuft über alle Fälle.
        case live
        /// R8a-2 (A8): Film-/Seriengruppe der Quellenverwaltung (`ChannelGroupScreen`, Art Film).
        case sourceGroup

        /// Art der Einträge, unter der die Gruppe auf der Sperrliste steht.
        var channelKind: ChannelKind {
            switch self {
            case .movies, .sourceGroup: .vod
            case .series: .series
            case .live: .live
            }
        }
    }

    struct Measurement {
        var frames: [String: CGRect]
        /// Die Rahmen nach dem erneuten Sperren (nur bei `Lock.relockAfterShown`), sonst `nil`.
        var relockedFrames: [String: CGRect]?
        /// Die Rahmen im Zustand „verdeckt“ (Sperre ausgelöst, Prüfantwort noch zurückgehalten), sonst `nil`.
        var coveredFrames: [String: CGRect]?
        /// Steht das sichtbare Sperrpanel (`ParentalGatePanel`)? Die Antwort der kontrollierten Prüfung zählt dafür nicht:
        /// Ein abgebrochener oder verworfener Rücklauf würde mitzählen, ohne dass die Sperransicht erscheint.
        var lockPanelVisible = false
        /// Pixelgröße (1 ÷ Bildschirmskala): die Toleranz aller Vergleiche.
        let pixel: CGFloat

        /// Die Rahmen der Karten in Reihenfolge ihres Index.
        var cards: [CGRect] {
            frames.compactMap { key, frame -> (Int, CGRect)? in
                guard key.hasPrefix("poster-card."), let index = Int(key.dropFirst("poster-card.".count)) else {
                    return nil
                }
                return (index, frame)
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
        }
    }

    struct Options {
        /// Gesamtzähler, den der Aufrufer durchreicht; `nil` hält die Sprungleiste verborgen (kein bekannter Zähler).
        var channelCount: Int? = Options.entryCount
        var textSize: DynamicTypeSize = .large
        var lock = Lock.none

        static let entryCount = 260
    }

    /// Jugendschutz der Probe: Die Gruppe steht auf der Sperrliste.
    enum Lock {
        case none
        /// Die Sitzung ist von Anfang an gesperrt (PIN gesetzt, App war im Hintergrund).
        case lockedFromStart
        /// Offene Sitzung; nach dem ersten stabilen Bild sperrt der Test erneut.
        case relockAfterShown
    }

    /// **Die kontrollierte Sperrantwort** (CI): Alle Tests mit Sperre ersetzen die echte Zielprüfung über die
    /// Testnaht `parentalGateResolveOverride`. Die Antwort ist immer „gesperrt“; ob und wann sie kommt, steuert der
    /// Test (`release()`), und er wartet auf den **Zustand** (`waiterCount`: die Prüfung läuft; das Sperrpanel steht), nicht auf eine Zeit. Die
    /// echte Prüfung (eigener Hintergrundkontext, Datenbankabfrage) hängt an der Laufzeit des Rechners.
    actor VerdictGate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var released = false

        var waiterCount: Int { waiters.count }

        func answer() async -> ContentLockVerdict {
            if !released { await withCheckedContinuation { waiters.append($0) } }
            return .locked
        }

        func release() {
            released = true
            waiters.forEach { $0.resume() }
            waiters = []
        }
    }

    /// Wartet auf einen Zustand (bis zu zehn Sekunden als Sicherheitsgrenze, nicht als Erwartung).
    static func waitUntil(_ host: UIViewController, _ condition: () async -> Bool) async -> Bool {
        for _ in 0..<250 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
            if await condition() { return true }
        }
        return false
    }

    /// Gruppenname der Probe; in den Tests der Seitentitel.
    static let groupTitle = "Probengruppe"

    struct PasscodeAuthenticator: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    private final class Sink { var frames: [String: CGRect] = [:] }

    /// Zehn Buchstaben zu je 26 Einträgen, in Namensreihenfolge: Die Sprungleiste hat dann mehrere Buchstaben.
    private static func titles(count: Int) -> [String] {
        let letters = Array("ABCDEFGHIJ")
        return (0..<count).map { "\(letters[($0 / 26) % letters.count]) Titel \(String(format: "%03d", $0))" }
    }

    /// Ein Stempel, der sicher nicht unter `SeriesGrouping.derivationVersion` (intern, derzeit 5) liegt — dasselbe
    /// Muster wie `CatalogHeroStorePersistenceHostedTests`. Ohne ihn hielte der Serien-Rasterpfad den Bestand für
    /// einen Altbestand und wartete auf die prozessweite Katalogreparatur (`SeriesDirectoryHealCoordinator`) samt
    /// `CacheTableMutationGate`.
    static let currentDerivationStamp = 1_000

    /// Eine Quelle mit dauerhaftem Katalogstand (`Source`-Zeile, Ableitungsstempel bei Serien) und den Einträgen.
    static func seed(_ container: ModelContainer, sourceID: UUID, screen: Screen) throws {
        let context = container.mainContext
        let source = Source(kind: screen == .series ? .m3uURL : .xtream, displayName: "Probe")
        source.id = sourceID
        context.insert(source)
        if screen == .series {
            context.insert(CachedSeriesDerivation(sourceID: sourceID, version: currentDerivationStamp))
        }
        for (index, title) in titles(count: Options.entryCount).enumerated() {
            switch screen {
            case .movies, .sourceGroup:
                context.insert(CachedChannel(
                    streamID: "\(index)", name: title, groupTitle: groupTitle, kind: .vod, sourceID: sourceID
                ))
            case .series:
                context.insert(CachedSeries(
                    sourceID: sourceID, groupTitle: groupTitle, seriesKey: "serie-\(index)",
                    displayTitle: title, episodeCount: 3, importOrder: index
                ))
            case .live:
                context.insert(CachedChannel(
                    streamID: "\(index)", name: title, groupTitle: groupTitle, kind: .live, sourceID: sourceID
                ))
            }
        }
        try context.save()
    }

    /// Eigener Speicher mit fester Namenssortierung für beide Raster.
    static func isolatedDefaults() throws -> (defaults: UserDefaults, name: String) {
        let suiteName = "PosterGridMeasureHarness.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.set(CatalogSortOrder.nameAsc.rawValue, forKey: "sortOrder.\(ChannelKind.vod.rawValue)")
        defaults.set(CatalogSortOrder.nameAsc.rawValue, forKey: "sortOrder.\(ChannelKind.series.rawValue)")
        return (defaults, suiteName)
    }

    static func screenView(_ screen: Screen, sourceID: UUID, channelCount: Int?) -> AnyView {
        switch screen {
        case .movies:
            AnyView(CatalogGroupGridScreen(
                sourceID: sourceID, groupTitle: groupTitle, kind: .vod, channelCount: channelCount
            ))
        case .series:
            AnyView(SeriesGroupGridScreen(sourceID: sourceID, groupTitle: groupTitle, channelCount: channelCount))
        case .live:
            AnyView(ChannelGroupScreen(sourceID: sourceID, groupTitle: groupTitle, kind: .live))
        case .sourceGroup:
            AnyView(ChannelGroupScreen(sourceID: sourceID, groupTitle: groupTitle, kind: .vod))
        }
    }

    /// Rendert das echte Raster in `width` und liefert die gemeldeten Rahmen, sobald sie stabil stehen.
    static func render(
        _ screen: Screen, width: CGFloat, options: Options = Options()
    ) async throws -> Measurement {
        let sourceID = UUID()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try seed(container, sourceID: sourceID, screen: screen)
        let model = try await makeModel(options.lock, sourceID: sourceID, screen: screen)
        let (defaults, suiteName) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let sink = Sink()
        let gate = VerdictGate()
        if options.lock == .lockedFromStart { await gate.release() }
        let height: CGFloat = 1200
        let content = screenView(screen, sourceID: sourceID, channelCount: options.channelCount)
        let root = content
            .environment(model)
            .environment(ImportFlowController())
            .environment(ArtworkLoaderProvider(container: container))
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.dynamicTypeSize, options.textSize)
            .environment(
                \.parentalGateResolveOverride,
                options.lock == .none ? nil : ParentalGateResolveOverride { _, _, _ in await gate.answer() }
            )
            .defaultAppStorage(defaults)
            .modelContainer(container)
            .frame(width: width, height: height, alignment: .topLeading)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
            .ignoresSafeArea()
        let host = UIHostingController(rootView: root)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()

        await waitForStableFrames(sink: sink, host: host, options: options)
        let scale = max(host.traitCollection.displayScale, 1)
        var measurement = Measurement(frames: sink.frames, pixel: 1 / scale)
        await measureLockPhases(
            &measurement, lock: options.lock, view: (sink, host), control: (model, gate)
        )
        return measurement
    }

    /// Die Sperr-Zustände über die kontrollierte Antwort: gesperrt von Anfang an, oder erneut gesperrt (verdeckt, dann
    /// gesperrt). Jeder Schritt wartet auf seinen Zustand.
    private static func measureLockPhases(
        _ measurement: inout Measurement, lock: Lock, view: (sink: Sink, host: UIViewController),
        control: (model: ParentalControlModel, gate: VerdictGate)
    ) async {
        let (sink, host) = view
        let (model, gate) = control
        if lock == .lockedFromStart {
            // Erst mit dem sichtbaren Sperrpanel gilt die Messung (vorher steht nur die neutrale Prüfanzeige).
            measurement.lockPanelVisible = await waitUntil(host) { sink.frames[ParentalGatePanel.measureID] != nil }
            await settle(host)
            measurement.frames = sink.frames
        }
        if lock == .relockAfterShown {
            model.appEnteredBackground()
            // Verdeckt: Die Prüfung läuft, ihre Antwort ist zurückgehalten; der Inhalt steht verdeckt weiter.
            let covered = await waitUntil(host) { await gate.waiterCount >= 1 }
            await settle(host)
            measurement.coveredFrames = covered ? sink.frames : nil
            await gate.release()
            measurement.lockPanelVisible = await waitUntil(host) {
                let frames = sink.frames
                return frames[ParentalGatePanel.measureID] != nil && frames[LeinwandPageTitle.measureID] == nil
                    && !frames.keys.contains { $0.hasPrefix("poster-card.") }
            }
            measurement.relockedFrames = sink.frames
        }
    }

    /// Ein paar Layoutläufe, damit ein bereits entschiedener Zustand gezeichnet ist (kein Warten auf Arbeit).
    private static func settle(_ host: UIViewController) async {
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
        }
    }

    /// Bis zu acht Sekunden: Laden, Buchstaben-Index (je Sonde eine Abfrage) und erster Bildaufbau. Stabil heißt: Die
    /// Rahmen ändern sich fünf Läufe lang nicht mehr und die erwarteten Marken (Karten, Leiste) stehen.
    private static func waitForStableFrames(
        sink: Sink, host: UIHostingController<some View>, options: Options
    ) async {
        let wantsRail = options.channelCount != nil && options.lock == .none
        let wantsCards = options.lock != .lockedFromStart
        var stableRuns = 0
        var previous: [String: CGRect] = [:]
        // Bis zu acht Sekunden: Laden, Buchstaben-Index (je Sonde eine Abfrage) und erster Bildaufbau.
        for _ in 0..<200 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
            let frames = sink.frames
            let cardCount = frames.keys.filter { $0.hasPrefix("poster-card.") }.count
            let complete = !wantsCards || (cardCount >= 6 && (!wantsRail || frames["jump-rail"] != nil))
            stableRuns = (complete && frames == previous) ? stableRuns + 1 : 0
            previous = frames
            if stableRuns >= 5 { break }
        }
    }

    /// Jugendschutz-Modell: ohne Sperre offen und ohne PIN; sonst mit PIN und der Gruppe auf der Sperrliste.
    static func makeModel(_ lock: Lock, sourceID: UUID, screen: Screen) async throws -> ParentalControlModel {
        let store = InMemoryParentalControlStore()
        if lock != .none {
            let key = HiddenGroupKey(
                sourceID: sourceID, kind: screen.channelKind, groupTitle: groupTitle
            )
            store.setLockListRead(.found(try #require(ContentLockList(lockedGroups: [key]))))
        }
        let model = ParentalControlModel(store: store, authenticator: PasscodeAuthenticator(), isOffered: true)
        await model.load()
        if lock != .none {
            let pin = try #require(ParentalPIN("1234"))
            #expect(await model.beginNewPIN(pin, purpose: .setUp) == .ready)
            #expect(await model.confirmNewPIN(pin) == .saved)
            if lock == .lockedFromStart { model.appEnteredBackground() }
        }
        return model
    }
}
/// B-898 R7c (Hosted): Der Gruppenname im Raster — Lage, Abstand und Jugendschutz-Tor.
@Suite @MainActor struct PosterGridTitleHostedTests {
    typealias Harness = PosterGridMeasureHarness

    @Test(arguments: [Harness.Screen.movies, .series], [393, 626, 820, 1180] as [CGFloat])
    func theGroupNameIsTheFirstRowOnTheMarginAboveTheGrid(screen: Harness.Screen, width: CGFloat) async throws {
        let result = try await Harness.render(screen, width: width, options: .init(channelCount: nil))
        let label = "\(screen.rawValue), Breite \(width)"
        let metrics = PageTitleMetrics(windowWidth: width, kind: .pushed)
        let title = try #require(result.frames[LeinwandPageTitle.measureID], "\(label): Titel nicht gemessen")
        #expect(abs(title.minX - metrics.horizontalMargin) <= result.pixel, "\(label): Titel bei \(title.minX)")
        let first = try #require(result.cards.first, "\(label): keine Karte gemessen")
        #expect(abs(first.minX - metrics.horizontalMargin) <= result.pixel, "\(label): erste Karte bei \(first.minX)")
        #expect(
            abs(first.minY - title.maxY - metrics.bottomSpacing) <= result.pixel,
            "\(label): Abstand Titel zu Raster \(first.minY - title.maxY), Soll \(metrics.bottomSpacing)"
        )
    }

    /// Sperrprüfung (Fassung 2, Punkt 6), soweit sie messbar ist: Eine gesperrte Gruppe zeigt weder Namen noch Karten.
    /// Die Sperrantwort kommt kontrolliert über die Testnaht; gemessen wird erst nach ihr.
    @Test(arguments: [Harness.Screen.movies, .series])
    func aLockedGroupShowsNeitherNameNorCards(screen: Harness.Screen) async throws {
        let result = try await Harness.render(
            screen, width: 393, options: .init(channelCount: nil, lock: .lockedFromStart)
        )
        #expect(result.lockPanelVisible, "\(screen.rawValue): Das Sperrpanel wurde nie sichtbar (nur die Prüfanzeige?)")
        #expect(result.frames[LeinwandPageTitle.measureID] == nil, "\(screen.rawValue): Titel trotz Sperre")
        #expect(result.cards.isEmpty, "\(screen.rawValue): Karten trotz Sperre")
    }

    /// Erneutes Sperren bei offener Seite, in zwei Zuständen: **verdeckt** (Antwort zurückgehalten) steht der Inhalt weiter,
    /// aber der Gruppenname ist leer (Titelzeile ohne Breite, `isCovered`); **gesperrt** (Antwort da) verschwinden Name
    /// und Karten. Beide Zustände sind über die Testnaht erzwungen, nichts hängt an der Laufzeit der echten Prüfung.
    @Test(arguments: [Harness.Screen.movies, .series])
    func lockingAgainRemovesNameAndCards(screen: Harness.Screen) async throws {
        let result = try await Harness.render(
            screen, width: 393, options: .init(channelCount: nil, lock: .relockAfterShown)
        )
        #expect(result.frames[LeinwandPageTitle.measureID] != nil, "\(screen.rawValue): Titel vor dem Sperren fehlt")
        let covered = try #require(result.coveredFrames, "\(screen.rawValue): Zustand „verdeckt“ nicht erreicht")
        let coveredTitle = try #require(covered[LeinwandPageTitle.measureID], "\(screen.rawValue): verdeckt: Titelzeile fehlt")
        #expect(coveredTitle.width == 0, "\(screen.rawValue): verdeckt: Name sichtbar (Breite \(coveredTitle.width))")
        #expect(covered.keys.contains { $0.hasPrefix("poster-card.") }, "\(screen.rawValue): verdeckt: Inhalt fehlt")
        #expect(covered[ParentalGatePanel.measureID] == nil, "\(screen.rawValue): verdeckt: Sperrpanel steht schon")
        #expect(result.lockPanelVisible, "\(screen.rawValue): Das Sperrpanel wurde nach der Sperrantwort nie sichtbar")
        let after = try #require(result.relockedFrames)
        #expect(after[ParentalGatePanel.measureID] != nil, "\(screen.rawValue): Sperrpanel fehlt nach dem Sperren")
        #expect(after[LeinwandPageTitle.measureID] == nil, "\(screen.rawValue): Titel nach dem Sperren sichtbar")
        #expect(after.keys.allSatisfy { !$0.hasPrefix("poster-card.") }, "\(screen.rawValue): Karten nach dem Sperren sichtbar")
    }
}
#endif
