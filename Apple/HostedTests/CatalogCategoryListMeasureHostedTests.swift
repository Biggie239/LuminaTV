import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R7a/R7b, Plan 8 (Hosted): Messtest der Kategorienlisten für Filme, Serien (`CatalogGroupContent`) und Live (`LiveListContent`).
/// Die echte Ansicht wird in festen Fensterbreiten gerendert; Titel, Sprach-Chips, erste Kategoriezeile und die
/// Jugendschutz-Zeile melden ihre Rahmen (`designMeasured`, nur Debug). Geprüft wird die **Randlinie**: Der
/// Rand folgt der Fensterbreite (`GridMetrics.margin`: 20 unter 520, sonst 32), nie der Size Class, und alle
/// Elemente stehen mit einem Pixel Toleranz auf derselben Linie.
///
/// **Was der Test absichert und was nicht:** Er sichert die Randlinie und die Reihenfolge der Zeilen (Titel,
/// Chips, erste Zeile, Jugendschutz-Zeile am Ende) der Liste für sich. Die Beziehung zur oberen Tab-Leiste
/// im iPad-Fenster (Titel unter der schwebenden Leiste, kein Überdecken) misst er nicht: Sie bleibt ein
/// Geräteschritt.
///
/// **Deterministisch:** Der Sprachfilter kommt aus eigenen `UserDefaults` mit festem Ausgangswert (leer =
/// „Alle“), nicht aus dem Standardspeicher des Simulators. Die Größenklasse ist ausdrücklich **kompakt**, auch
/// bei 626 pt: Dort steht der Fall „kompakt, aber Rand 32“, den nur eine Messung nach Fensterbreite besteht.
@Suite @MainActor struct CatalogCategoryListMeasureHostedTests {
    private struct PasscodeAuthenticator: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    private final class Sink {
        var frames: [String: CGRect] = [:]
        /// Speichert nach dem Aufbau aus einem **zweiten** Container einen `HiddenGroup` (fremder Speichervorgang).
        var savesInForeignContainer = false
    }

    /// Wie der Aufbau mit dem Nachlauf der Ansicht umgeht: `.quiet` isoliert die Messung.
    private struct Scenario {
        var saveTicks = ModelSaveTickSource.quiet
        var savesInForeignContainer = false
    }

    /// Gesperrter Stand mit PIN: Die Liste trägt am Ende die Zeile „Gesperrte Inhalte anzeigen“.
    private func lockedModel() async -> ParentalControlModel {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: PasscodeAuthenticator(), isOffered: true
        )
        await model.load()
        if let pin = ParentalPIN("1234"), await model.beginNewPIN(pin, purpose: .setUp) == .ready {
            _ = await model.confirmNewPIN(pin)
        }
        model.appEnteredBackground()
        return model
    }

    /// Eigener Speicher mit festem Ausgangswert: kein Sprachfilter aus einem früheren Lauf.
    private func isolatedDefaults() throws -> (defaults: UserDefaults, name: String) {
        let suiteName = "CatalogCategoryListMeasureHostedTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.set("", forKey: "catalogLanguageFilter")
        return (defaults, suiteName)
    }

    /// Rendert die Kategorienliste in `width` und liefert die gemeldeten Rahmen samt Pixelgröße.
    private func renderList(
        width: CGFloat, kind: ChannelKind, groupTitles: [String], scenario: Scenario = Scenario()
    ) async throws -> (frames: [String: CGRect], pixel: CGFloat) {
        let model = await lockedModel()
        let sourceID = UUID()
        let sink = Sink()
        sink.savesInForeignContainer = scenario.savesInForeignContainer
        let (defaults, suiteName) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        if kind == .live {
            let rows = groupTitles.map { LiveGroupRow(sourceID: sourceID, groupTitle: $0, channelCount: 12) }
            let empty = PreparedCatalogCategory(
                groups: [], identity: SourceSwitchPreparedIdentity(favoriteIDs: [UUID]()),
                hasLockedContent: false, epoch: model.lockEpoch
            )
            let prepared = PreparedSourceCategories(
                films: empty, series: empty, liveGroups: rows,
                liveLanguageIndex: LiveGroupLanguageIndex.make(for: rows), liveFavoriteCount: 0,
                liveIdentity: SourceSwitchPreparedIdentity(favoriteIDs: [UUID]()),
                liveHasLockedContent: true, epoch: model.lockEpoch
            )
            let root = LiveListContent(activeSourceID: nil, prepared: prepared)
                .environment(LiveGroupPreheater())
                .environment(\.modelSaveTicks, scenario.saveTicks)
            return try await measure(root, model: model, defaults: defaults, width: width, sink: sink)
        }
        let rows = groupTitles.map { CatalogGroupRow(sourceID: sourceID, groupTitle: $0, channelCount: 12) }
        let prepared = PreparedCatalogCategory(
            groups: rows,
            identity: SourceSwitchPreparedIdentity(favoriteIDs: [UUID]()),
            hasLockedContent: true, epoch: model.lockEpoch,
            count: Self.emptyCount(kind: kind, defaults: defaults)
        )
        // Ohne aktive Quelle: kein Plakat-Kopf (er lädt Daten), die Liste zeigt Titel, Chips und Zeilen.
        let root = CatalogGroupContent(kind: kind, title: "Filme", activeSourceID: nil, prepared: prepared)
            .environment(\.modelSaveTicks, scenario.saveTicks)
        return try await measure(root, model: model, defaults: defaults, width: width, sink: sink)
    }

    /// Eine vorbereitete Zahl 0 ohne Quelle (die Ansicht hat keinen Speicher-Inhalt): Schlüssel und Auftrag wie die Ansicht sie jetzt liest.
    private static func emptyCount(kind: ChannelKind, defaults: UserDefaults) -> PreparedCount {
        let reading = TitleFavoriteGroupReading(
            star: .base(TitleGroupingReleaseGate.snapshot), stand: nil,
            listing: .unbundled(rows: [], channels: [], series: []), rowIdentities: [:], representatives: [:], titles: [],
            cardIdentities: nil, gone: .notRead
        )
        // Schlüssel und Auftrag wie die Ansicht sie jetzt liest (Betriebsart aus dem Tor und dem Schalter dieses Prozesses, nicht fest „aus“):
        // Ein Debug-Öffner, den ein früherer Lauf im Standardspeicher des Simulators hinterließ, ändert sonst den Schlüssel.
        let mode = TitleListMode.current
        let star = mode.isGrouping ? TitleStarMode(mode: mode, writeGate: TitleGroupingReleaseGate.snapshot) : nil
        // Die Ansicht liest die Reparaturrevision aus den **eigenen** Defaults der Messung (`.defaultAppStorage`), nicht aus dem Standardspeicher.
        let heal = kind == .series ? defaults.integer(forKey: SeriesDirectoryHealCoordinator.revisionKey) : 0
        return PreparedCount(
            reading: reading, key: CatalogCountKey(sourceID: nil, kind: kind, star: star),
            scope: CatalogCountScope(
                sourceIDs: [], importPresented: false, favorites: nil, hiddenGroupIDs: [], favoriteGroupIDs: [],
                healRevision: heal, hiddenTick: 0
            ),
            readMode: mode, catalogGeneration: 0, healStand: 0
        )
    }

    private func measure(
        _ content: some View, model: ParentalControlModel,
        defaults: UserDefaults, width: CGFloat, sink: Sink
    ) async throws -> (frames: [String: CGRect], pixel: CGFloat) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let height: CGFloat = 1200
        let root = content
            .environment(model)
            .environment(ImportFlowController())
            .environment(\.horizontalSizeClass, .compact)
            .defaultAppStorage(defaults)
            .modelContainer(container)
            .frame(width: width, height: height, alignment: .topLeading)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
            .ignoresSafeArea()
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        let result: (frames: [String: CGRect], pixel: CGFloat)
        // Eigener Block, damit der Controller beim Abbau nicht mehr von dieser Funktion gehalten wird:
        // `HostedWindowTeardown.close` wartet darauf, dass er verschwindet.
        do {
            let host = UIHostingController(rootView: root)
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            await waitForMeasurements(sink: sink, host: host)
            if sink.savesInForeignContainer {
                // Fremder Speichervorgang im selben Prozess, wie ihn ein anderer Test oder der Host auslöst: Ohne
                // Isolation startet der Nachlauf der Ansicht `loadGroups()` und leert die Liste.
                let foreign = try ModelContainerFactory.makeInMemoryContainer()
                let context = ModelContext(foreign)
                context.insert(HiddenGroup(sourceID: UUID(), kind: .vod, groupTitle: "Fremd"))
                try context.save()
                for _ in 0..<40 {
                    try? await Task.sleep(for: .milliseconds(40))
                    host.view.layoutIfNeeded()
                }
            }
            result = (sink.frames, 1 / max(host.traitCollection.displayScale, 1))
        }
        await HostedWindowTeardown.close(window, retaining: [container])
        return result
    }

    /// Die Breite wird erst nach dem ersten Bild gemessen (`onGeometryChange`), die Chips folgen danach — auf
    /// einem langsamen Simulator dauert das länger. Deshalb bis zu fünf Sekunden warten, bis alle vier
    /// Messpunkte da sind und sich die Rahmen drei Läufe lang nicht mehr ändern.
    private func waitForMeasurements(sink: Sink, host: UIHostingController<some View>) async {
        var stableRuns = 0
        var previous: [String: CGRect] = [:]
        for _ in 0..<125 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
            let frames = sink.frames
            let complete = frames[LeinwandPageTitle.measureID] != nil
                && frames.keys.contains { $0.hasPrefix("genre-chip.") }
                && frames.keys.contains { $0.hasPrefix("category-row.") }
                && frames["parental-footer"] != nil
            stableRuns = (complete && frames == previous) ? stableRuns + 1 : 0
            previous = frames
            if stableRuns >= 3 { break }
        }
    }

    /// Ein fremdes Speichern während der Messung darf Zeilen, Chips und Fuß nicht leeren.
    @Test(arguments: [ChannelKind.vod, .live])
    func aForeignSaveDuringTheMeasurementLeavesTheListStanding(kind: ChannelKind) async throws {
        let result = try await renderList(
            width: 393, kind: kind, groupTitles: Self.languageGroups,
            scenario: Scenario(savesInForeignContainer: true)
        )
        let frames = result.frames
        #expect(frames[LeinwandPageTitle.measureID] != nil, "\(kind.rawValue): Titel fehlt")
        #expect(frames.keys.contains { $0.hasPrefix("genre-chip.") }, "\(kind.rawValue): Chips fehlen")
        #expect(frames.keys.contains { $0.hasPrefix("category-row.") }, "\(kind.rawValue): Zeilen fehlen")
        #expect(frames["parental-footer"] != nil, "\(kind.rawValue): Jugendschutz-Zeile fehlt")
    }

    /// Ursache der roten CI: Ein Debug-Öffner des Lese-Tors im Standardspeicher (von einem früheren, abgebrochenen Lauf
    /// auf dem Simulator hinterlassen) ändert die Betriebsart der Ansicht; die Vorbereitung der Messung trug fest „ohne Betriebsart“ und galt dann
    /// nicht mehr (`settle`), die Ansicht zählte selbst und leerte die quellenlose Liste. Die Vorbereitung folgt jetzt der Betriebsart dieses Prozesses.
    /// Rot: in `emptyCount` den Schlüssel wieder fest mit `star: nil` bauen.
    @Test func aLeakedReadGateOverrideDoesNotEmptyThePreparedList() async throws {
        let before = TitleGroupingReadGate.debugOverride
        TitleGroupingReadGate.setDebugOverride(true)
        defer { TitleGroupingReadGate.setDebugOverride(before) }
        let result = try await renderList(width: 393, kind: .vod, groupTitles: Self.languageGroups)
        #expect(result.frames.keys.contains { $0.hasPrefix("genre-chip.") }, "Chips fehlen")
        #expect(result.frames.keys.contains { $0.hasPrefix("category-row.") }, "Zeilen fehlen")
    }

    /// Ursache der zweiten roten CI (Lauf 49002563322): Die Messung rendert mit eigenen Defaults (`.defaultAppStorage`), die Vorbereitung las die
    /// Serien-Reparaturrevision aber aus dem Standardspeicher. Hat dieser (CI-Simulator, frühere Läufe) einen Wert ≠ 0, passte die Vorbereitung nicht
    /// zur Ansicht, die Serienliste wurde geleert. Auf einem frisch gelöschten Pool-Simulator (Wert 0) fiel das nie auf.
    /// Rot: in `emptyCount` die Revision wieder aus `UserDefaults.standard` lesen.
    @Test func aStoredHealRevisionInTheStandardStoreDoesNotEmptyTheSeriesList() async throws {
        let key = SeriesDirectoryHealCoordinator.revisionKey
        let before = UserDefaults.standard.integer(forKey: key)
        UserDefaults.standard.set(before + 5, forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        let result = try await renderList(width: 393, kind: .series, groupTitles: Self.languageGroups)
        #expect(result.frames.keys.contains { $0.hasPrefix("genre-chip.") }, "Chips fehlen")
        #expect(result.frames.keys.contains { $0.hasPrefix("category-row.") }, "Zeilen fehlen")
    }

    private static let languageGroups = ["DE | Drama", "EN | Drama", "FR | Drama", "DE | Komödie", "EN | Komödie"]

    @Test(arguments: [393, 626, 820, 1180] as [CGFloat])
    func titleChipsFirstRowAndFooterStartOnTheMargin(width: CGFloat) async throws {
        let margin = GridMetrics(windowWidth: width).margin
        for kind in [ChannelKind.vod, .series, .live] {
            let result = try await renderList(width: width, kind: kind, groupTitles: Self.languageGroups)
            let frames = result.frames
            let pixel = result.pixel
            let label = "Breite \(width), \(kind.rawValue)"

            let title = try #require(frames[LeinwandPageTitle.measureID], "\(label): Titel nicht gemessen")
            #expect(abs(title.minX - margin) <= pixel, "\(label): Titel bei \(title.minX), Soll \(margin)")

            let chips = frames.filter { $0.key.hasPrefix("genre-chip.") }.values.sorted { $0.minX < $1.minX }
            let firstChip = try #require(chips.first, "\(label): keine Sprach-Chips gemessen")
            #expect(abs(firstChip.minX - margin) <= pixel, "\(label): erster Chip bei \(firstChip.minX)")

            let rowKey = try #require(frames.keys.filter { $0.hasPrefix("category-row.") }.sorted().first)
            let row = try #require(frames[rowKey], "\(label): erste Zeile nicht gemessen")
            #expect(abs(row.minX - margin) <= pixel, "\(label): erste Zeile bei \(row.minX)")
            #expect(abs(row.maxX - (width - margin)) <= pixel, "\(label): Zeile endet bei \(row.maxX)")

            let footer = try #require(frames["parental-footer"], "\(label): Jugendschutz-Zeile fehlt")
            #expect(abs(footer.minX - margin) <= pixel, "\(label): Jugendschutz-Zeile bei \(footer.minX)")

            // Titel steht über den Chips, die Chips über der ersten Zeile, die Jugendschutz-Zeile zuletzt.
            #expect(title.maxY <= firstChip.minY + pixel, "\(label): Titel nicht über den Chips")
            #expect(firstChip.maxY <= row.minY + pixel, "\(label): Chips nicht über der ersten Zeile")
            #expect(footer.minY >= row.maxY - pixel, "\(label): Jugendschutz-Zeile nicht am Ende")
        }
    }
}
#endif
