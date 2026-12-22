import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Aufbau der echten Startseite beim Drehen (B-898 R3b), aus `StartStageMeasureHostedTests.swift`
/// ausgelagert (B-951, Dateilänge). Dieselbe Suite, eigene Hilfen: Fensterform, Folien-Protokoll, Aufbau-Tor.
extension StartStageMeasureHostedTests {
    // MARK: - Aufbau beim Drehen (B-898 R3b, Fassung 2 Punkt 2)

    /// **Ein Formwechsel während des Nachladens startet keinen zweiten Aufbau — am echten `HomeContent`** mit der
    /// produktiven Kennung. Gezählt werden die Starts von `.restartingTask(id: railRebuildTaskID)` (`HomeRebuildProbe`); der
    /// laufende Lauf wird weder abgebrochen noch neu gestartet. Gegenprobe: Ein Wechsel der Wahl startet einen neuen.
    @Test func aWindowShapeChangeWhileTheRebuildWaitsDoesNotStartASecondRebuildOnTheRealHome() async throws {
        let bed = try RealHomeBed(withCatalog: false)
        defer { bed.tearDown() }
        let gate = RebuildGate()
        HomeRebuildProbe.onStart[bed.sceneID] = { await gate.arrive() }

        // Erst einschwingen lassen (Quellen-Abfrage, Entdecken-Lauf): Echte Änderungen der Kennung starten den Aufbau
        // neu, das ist hier nicht der Gegenstand. Gemessen wird, was **der Formwechsel** danach auslöst.
        await gate.waitUntilStarts(1)
        await gate.waitUntilQuiet(for: .milliseconds(1_200))
        let settled = await gate.starts
        let (settledCancelled, baseline) = (await gate.cancelledStarts, HomeRebuildProbe.startedIdentities[bed.sceneID, default: []].count)
        #expect(settled >= 1)

        // Früher Formwechsel, mitten im wartenden Lauf; danach zurück und wieder breit (später Wechsel).
        await bed.flip([.wide, .tall, .wide], pause: .milliseconds(400))
        let started = HomeRebuildProbe.startedIdentities[bed.sceneID, default: []].suffix(from: baseline)
        #expect(await gate.starts == settled, "Ein Formwechsel hat einen Aufbau gestartet: \(started)")
        #expect(await gate.cancelledStarts == settledCancelled, "Der laufende Aufbau wurde abgebrochen")
        await gate.release()
        try await Task.sleep(for: .milliseconds(500))
        #expect(await gate.finishedStarts == 1, "Der wartende Aufbau lief nicht genau einmal zu Ende")

        // Gegenprobe: Die Wahl ändert die Kennung, also startet ein neuer Aufbau.
        UserDefaults.standard.set("backdrop", forKey: ArtworkPresentation.key)
        await gate.waitUntilStarts(settled + 1)
        #expect(await gate.starts > settled)
        await gate.release()
        await bed.close()
    }

    /// **Folienfolge und aktiver Platz bleiben beim Formwechsel — auch über den zweiten Durchgang**:
    /// früher Wechsel (Aufbau wartet, Titel 2 aktiv) und später Wechsel (nach der Veröffentlichung des zweiten Durchgangs).
    /// B-951: Echte Datenänderungen starten den Aufbau auch am Haltepunkt neu; gemessen wird ab dem eingeschwungenen Stand.
    /// `lateRestart` ersetzt genau den wartenden Aufbau (Serien-Heilung, wie in der CI). Ist der wartende Aufbau ersetzt
    /// (erzwungen oder natürlich), kennt der erste Durchgang des Nachfolgers die toten Cover schon, deshalb dort kein Sprung. **Grenze:** Alle drei Test-Cover sind tot; nach dem zweiten Durchgang
    /// bleibt eine Folie. „Titel 2 bleibt aktiv“ prüft der Test deshalb nur beim frühen Wechsel (Nutzerentscheid 2026-12-06).
    @Test(arguments: [false, true])
    func theStageSlidesAndTheActiveTitleSurviveWindowShapeChangesAcrossBothPasses(lateRestart: Bool) async throws {
        let heal = SeriesDirectoryHealCoordinator.revisionKey
        let previousHeal = UserDefaults.standard.object(forKey: heal)
        var setHeal: Int?
        defer { Self.restore(heal, previous: previousHeal, ifStill: setHeal) } // nach dem Abbau der Startseite (unten)
        let bed = try RealHomeBed(withCatalog: true)
        defer { bed.tearDown() }
        let (starts, middle, passes) = (RebuildGate(holds: false), RebuildGate(), PassCounter())
        HomeRebuildProbe.onStart[bed.sceneID] = { await starts.arrive() }
        HomeRebuildProbe.onMidRebuild[bed.sceneID] = { await middle.arrive() }
        HomeRebuildProbe.onSecondPassPublished[bed.sceneID] = { passes.count += 1 }
        await bed.log.waitUntilSlides(3)
        await starts.waitUntilQuiet(for: .milliseconds(2_000))
        // Die Wartung der eigenen Quelle (Serienableitung, dann Titelstempel) hebt Serien-Revision und Reparaturstand und startet
        // den Aufbau zu Recht neu. Auf einem ausgelasteten Rechner endet sie auch nach zwei ruhigen Sekunden noch, dann fiel ihr
        // Neustart in die Formwechsel (B-984, in der Startseiten-Reihe belegt). Deshalb abwarten und erneut einschwingen lassen.
        let maintenance = SeriesDirectoryHealCoordinator.shared
        await maintenance.ensureHealed(container: bed.container, sourceID: bed.sourceID)
        await maintenance.waitForTitleWork(bed.sourceID)
        await starts.waitUntilQuiet(for: .milliseconds(2_000))
        try #require(await middle.waitUntilHolding(), "Kein Aufbau wartet am Haltepunkt")
        if lateRestart {
            let target = UserDefaults.standard.integer(forKey: heal) + 1
            setHeal = target
            try await replaceHeldRebuild(bed: bed, starts: starts, middle: middle, healKey: heal, target: target)
        }
        let cancelledWhileSettling = await middle.cancelledStarts
        // Ersetzt (erzwungen oder natürlich beim Einschwingen, B-951): Der Nachfolger kennt die toten Cover, kein Sprung.
        let replaced = lateRestart || cancelledWhileSettling > 0
        let first = try #require(bed.log.latest, "Die Startseite hat keine Folien gebaut")
        if !replaced {
            try #require(first.ids.count == 3, "Kalter erster Durchgang: drei Folien erwartet, \(first.ids)")
            first.jump(1)
            try await Task.sleep(for: .milliseconds(200))
        }
        let (before, startCount) = (try #require(bed.log.latest), await starts.starts)
        #expect(replaced || before.index == 1, "Der Sprung auf Titel 2 hat nicht gegriffen: \(before.ids)")

        await bed.flip([.wide, .tall, .wide], pause: .milliseconds(250))
        let early = try #require(bed.log.latest)
        #expect(early.ids == before.ids && early.index == before.index, "Folgen früh: \(early.ids) statt \(before.ids)")
        #expect(await starts.starts == startCount, "Ein Formwechsel hat einen Aufbau gestartet")

        // Der zweite Durchgang ersetzt die Folien unabhängig von der Form (tote Anbieter-Cover fallen weg, B-753);
        // gemessen wird erst nach seiner Veröffentlichung, vor und nach dem späten Wechsel.
        let passesBefore = passes.count
        await middle.release()
        for _ in 0..<200 where passes.count == passesBefore { try await Task.sleep(for: .milliseconds(50)) }
        try #require(passes.count > passesBefore, "Der zweite Durchgang hat keine Folien veröffentlicht")
        try await Task.sleep(for: .milliseconds(200))
        let (afterSecond, startsAfterSecond) = (try #require(bed.log.latest), await starts.starts)
        #expect(startsAfterSecond == startCount, "Ein Aufbau startete vor dem späten Wechsel neu")
        await bed.flip([.tall, .wide], pause: .milliseconds(250))
        let late = try #require(bed.log.latest)
        #expect(late.ids == afterSecond.ids && late.index == afterSecond.index, "Folgen spät: \(late.ids) statt \(afterSecond.ids)")
        #expect(await starts.starts == startsAfterSecond, "Ein Formwechsel hat einen Aufbau gestartet")
        #expect(await middle.cancelledStarts == cancelledWhileSettling, "Ein Formwechsel hat den wartenden Aufbau abgebrochen")
        await middle.release()
        await bed.close()
    }

    /// Ersetzt genau den am Haltepunkt wartenden Aufbau durch eine echte Datenänderung (Serien-Heilung) und belegt den
    /// Abbruch dieses Laufs und den Nachfolger mit der gesetzten Revision; danach schwingt die Seite wieder ein.
    private func replaceHeldRebuild(
        bed: RealHomeBed, starts: RebuildGate, middle: RebuildGate, healKey: String, target: Int
    ) async throws {
        let (held, cancelled) = (await middle.starts, await middle.cancelledStarts)
        UserDefaults.standard.set(target, forKey: healKey)
        await middle.waitUntilStarts(held + 1)
        #expect(await middle.cancelledStarts == cancelled + 1, "Genau der wartende Aufbau wurde ersetzt")
        let successor = HomeRebuildProbe.startedIdentities[bed.sceneID, default: []].last ?? ""
        #expect(successor.contains("seriesHealRevision: \(target)"), "Nachfolger trägt die Serien-Revision \(target)")
        await starts.waitUntilQuiet(for: .milliseconds(2_000))
        try #require(await middle.waitUntilHolding(), "Der Nachfolger wartet nicht am Haltepunkt")
    }

    /// Stellt die Serien-Revision zurück, solange sie noch den vom Test gesetzten Wert trägt (B-951).
    private static func restore(_ key: String, previous: Any?, ifStill value: Int?) {
        guard let value, UserDefaults.standard.integer(forKey: key) == value else { return }
        if let previous { UserDefaults.standard.set(previous, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }
}

@Observable @MainActor private final class ShapeProbe { var shape: WindowShape = .tall }

private struct NoPasscode: DeviceOwnerAuthenticating {
    func isDevicePasscodeSet() async -> Bool { false }
    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
}

/// Zählt Starts und hält sie an (`holds`).
private actor RebuildGate {
    private let holds: Bool
    private(set) var starts = 0
    private(set) var cancelledStarts = 0
    private(set) var finishedStarts = 0
    private var released = false

    init(holds: Bool = true) { self.holds = holds }

    /// Wie viele Läufe gerade am Haltepunkt warten.
    private(set) var holding = 0

    func arrive() async {
        starts += 1
        guard holds else { return }
        released = false
        holding += 1
        while !released && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
        }
        holding -= 1
        if Task.isCancelled { cancelledStarts += 1 } else { finishedStarts += 1 }
    }

    /// Wartet, bis ein Lauf am Haltepunkt steht (höchstens 10 s).
    func waitUntilHolding() async -> Bool {
        for _ in 0..<200 where holding == 0 { try? await Task.sleep(for: .milliseconds(50)) }
        return holding > 0
    }

    func release() { released = true }
    /// Wartet auf `duration` ohne neuen Start (höchstens 10 s).
    func waitUntilQuiet(for duration: Duration) async {
        var lastCount = starts
        var quietSince = ContinuousClock.now
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
            if starts != lastCount {
                lastCount = starts
                quietSince = .now
            } else if ContinuousClock.now - quietSince >= duration {
                return
            }
        }
    }

    func waitUntilStarts(_ count: Int) async { for _ in 0..<200 where starts < count { try? await Task.sleep(for: .milliseconds(25)) } }
}

/// Zählt die Veröffentlichungen des zweiten Durchgangs (`HomeRebuildProbe.onSecondPassPublished`).
@MainActor private final class PassCounter { var count = 0 }

/// Sammelt, was die Slideshow der eigenen Startseite meldet.
@MainActor private final class SlideshowLog {
    struct Report { let ids: [String], index: Int, jump: (Int) -> Void }

    private let sourceID: String
    private(set) var latest: Report?

    init(sourceID: UUID) { self.sourceID = sourceID.uuidString }

    func record(ids: [String], index: Int, jump: @escaping (Int) -> Void) {
        guard !ids.isEmpty, ids.allSatisfy({ $0.contains(sourceID) }) else { return }
        latest = Report(ids: ids, index: index, jump: jump)
    }

    func waitUntilSlides(_ count: Int) async {
        for _ in 0..<400 where (latest?.ids.count ?? 0) < count { try? await Task.sleep(for: .milliseconds(25)) }
    }
}

/// Die echte Startseite (820 × 1180) mit der Umgebung der App, optional mit drei Filmen; Wahl „Automatisch“.
@MainActor private final class RealHomeBed: HostedWindowOwner {
    let sceneID = UUID()
    let sourceID: UUID
    let container: ModelContainer
    var retainedUntilTeardown: [AnyObject] { [container] }
    let log: SlideshowLog
    private let probe = ShapeProbe()
    let window: UIWindow
    private let previous: Any?

    init(withCatalog: Bool) throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        self.container = container
        let source = Source(kind: .m3uURL, displayName: "Test", credentialRef: UUID())
        container.mainContext.insert(source)
        sourceID = source.id
        if withCatalog { Self.seedCatalog(in: container, sourceID: source.id) }
        try container.mainContext.save()
        log = SlideshowLog(sourceID: source.id)
        let log = log
        HomeRebuildProbe.slideshowSink = { ids, index, jump in log.record(ids: ids, index: index, jump: jump) }
        previous = UserDefaults.standard.object(forKey: ArtworkPresentation.key)
        UserDefaults.standard.set("automatic", forKey: ArtworkPresentation.key)
        let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: NoPasscode(), isOffered: false)
        let host = UIHostingController(rootView: RealHomeHarness(
            probe: probe, sourceID: source.id, sceneID: sceneID, model: model,
            artwork: ArtworkLoaderProvider(container: container), trending: TrendingRailStore(container: container)
        ).modelContainer(container))
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 820, height: 1_180))
        window.rootViewController = host
        window.makeKeyAndVisible()
    }

    /// Wechselt nacheinander die Fensterform, mit einer Pause nach jedem Wechsel.
    func flip(_ shapes: [WindowShape], pause: Duration) async {
        for shape in shapes {
            probe.shape = shape
            try? await Task.sleep(for: pause)
        }
    }

    func tearDown() {
        HomeRebuildProbe.onStart[sceneID] = nil
        HomeRebuildProbe.onMidRebuild[sceneID] = nil
        HomeRebuildProbe.onSecondPassPublished[sceneID] = nil
        HomeRebuildProbe.startedIdentities[sceneID] = nil
        HomeRebuildProbe.slideshowSink = nil
        if let previous { UserDefaults.standard.set(previous, forKey: ArtworkPresentation.key) } else {
            UserDefaults.standard.removeObject(forKey: ArtworkPresentation.key)
        }
        abandonIfOpen() // Fehlerpfad: Fenster verstecken, Container bis Prozessende halten; nach `close()` ohne Wirkung
    }

    /// Drei Filme mit Anbieter-Cover: zu wenig für einen vollen Topf, der zweite Durchgang läuft.
    private static func seedCatalog(in container: ModelContainer, sourceID: UUID) {
        let generation = UUID()
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(generation, for: .vod)
        container.mainContext.insert(meta)
        container.mainContext.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .vod, groupTitle: "Filme", channelCount: 3, generation: generation
        ))
        for name in ["Alpha", "Bravo", "Charlie"] {
            container.mainContext.insert(CachedChannel(
                streamID: "r3b-\(name)", name: "Film \(name)", logoURL: "https://anbieter.test/\(name).jpg",
                groupTitle: "Filme", kind: .vod, sourceID: sourceID, generation: generation
            ))
        }
    }
}

/// Die echte Startseite mit der Umgebung der App; Fensterform kommt aus `ShapeProbe`.
private struct RealHomeHarness: View {
    let probe: ShapeProbe
    let sourceID: UUID
    let sceneID: UUID
    let model: ParentalControlModel
    let artwork: ArtworkLoaderProvider
    let trending: TrendingRailStore
    @State private var router = AppRouter()
    @State private var importer = ImportFlowController()
    @State private var seed = HeroSessionSeedStore(seed: 7)

    var body: some View {
        HomeContent(activeSourceID: sourceID, sceneID: sceneID)
            .environment(\.artworkContext, ArtworkPresentation.Context(
                offersAutomatic: true, defaultsToAutomatic: true, windowShape: probe.shape
            ))
            .environment(router)
            .environment(importer)
            .environment(seed)
            .environment(SourceSwitchCoordinator.shared)
            .environment(model)
            .environment(artwork)
            .environment(trending)
    }
}

// MARK: - Statusleiste und Bildschatten der Kinobühne

extension StartStageMeasureHostedTests {
    @Observable @MainActor fileprivate final class StatusBarModel {
        var tab = 0
        var path: [Int] = []
        var position = ScrollPosition(edge: .top)
        /// Was an der App-Wurzel ankommt.
        var isLight = false
    }

    /// Eine Startseite im Tab mit Navigationsstapel; die Wurzel liest den Wunsch der Bühne wie die App.
    private struct StatusBarHarness: View {
        @Bindable var model: StatusBarModel
        let metrics: HomeStageMetrics

        var body: some View {
            TabView(selection: $model.tab) {
                Tab(value: 0) {
                    NavigationStack(path: $model.path) {
                        StagePage(position: $model.position, metrics: metrics)
                            .navigationDestination(for: Int.self) { _ in Color.white }
                    }
                } label: { Text(verbatim: "A") }
                Tab(value: 1) { Color.white } label: { Text(verbatim: "B") }
            }
            .onPreferenceChange(StageUnderStatusBarKey.self) { model.isLight = $0 }
        }
    }

    private struct StagePage: View {
        @Binding var position: ScrollPosition
        let metrics: HomeStageMetrics
        @State private var activity = HomeStageActivity()

        var body: some View {
            ScrollView {
                VStack(spacing: 0) {
                    Color.black.frame(height: metrics.stageHeight)
                        .tracksStageActivity($activity, metrics: metrics, onLeft: {})
                    Color.white.frame(height: 3_000)
                }
            }
            .scrollPosition($position)
            .ignoresSafeArea()
            .preference(key: StageUnderStatusBarKey.self, value: activity.lightensStatusBar)
        }
    }

    private func settles(_ expected: Bool, _ model: StatusBarModel) async -> Bool {
        for _ in 0..<80 where model.isLight != expected { try? await Task.sleep(for: .milliseconds(25)) }
        // Der Wert muss auch stehen bleiben.
        try? await Task.sleep(for: .milliseconds(100))
        return model.isLight == expected
    }

    /// Bildschirmfüllende und normale Bühne: hell bis zum gezeichneten Übergang, danach Seite; ein Detail oder ein anderer
    /// Tab darüber nimmt den Wunsch zurück, die Rückkehr stellt ihn wieder her.
    @Test(arguments: [(1_194, 834), (393, 769)] as [(CGFloat, CGFloat)])
    func theStatusBarFollowsTheVisibleStage(width: CGFloat, height: CGFloat) async throws {
        let metrics = HomeStageMetrics(arrangement: .scene, windowWidth: width, visibleHeight: height, topInset: 59)
        let model = StatusBarModel()
        let host = UIHostingController(rootView: StatusBarHarness(model: model, metrics: metrics))
        // Mit Szene: Erscheinen, Verschwinden und Scrollen laufen nur in einem echten Fenster.
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        #expect(await settles(true, model), "oben")
        // Unterkante der Bühne bei 70 Punkten: beide Bühnen sind auf Höhe der Uhrzeit noch dunkel.
        model.position.scrollTo(y: metrics.stageHeight - 70)
        #expect(await settles(true, model), "vor dem Übergang")
        // Bei 30 Punkten liegt der Fuß der normalen Bühne schon im Hellen, die bildschirmfüllende ist dort noch dunkel.
        model.position.scrollTo(y: metrics.stageHeight - 30)
        #expect(await settles(metrics.fillsWindow, model), "im Übergang")
        model.position.scrollTo(y: metrics.stageHeight + 300)
        #expect(await settles(false, model), "hinter der Bühne")

        model.position.scrollTo(y: 0)
        #expect(await settles(true, model), "zurück nach oben")
        model.path = [1]
        #expect(await settles(false, model), "Detail darüber")
        model.path = []
        #expect(await settles(true, model), "zurück vom Detail")
        model.tab = 1
        #expect(await settles(false, model), "anderer Tab")
        model.tab = 0
        #expect(await settles(true, model), "zurück im Tab")
    }

    @Observable @MainActor fileprivate final class ScrimModel {
        var bitmap: CGImage
        var others: [CGImage] = []
        init(bitmap: CGImage) { self.bitmap = bitmap }
    }

    /// Der Schatten über einer weißen Fläche: Die Helligkeit eines Punktes verrät seine Stärke.
    private struct ScrimHarness: View {
        let model: ScrimModel
        let scrim = StageSceneScrim(
            area: CGSize(width: 200, height: 200), textFrame: CGRect(x: 0, y: 100, width: 100, height: 100), fillsArea: true
        )

        var body: some View {
            Color.white
                .overlay { StageSceneScrimLayer(scrim: scrim, bitmap: model.bitmap) }
                .overlay(alignment: .topTrailing) {
                    // Weitere Messungen verdrängen die Einträge des Zwischenspeichers.
                    ForEach(Array(model.others.enumerated()), id: \.offset) { _, other in
                        StageSceneScrimLayer(scrim: scrim, bitmap: other).frame(width: 1, height: 1)
                    }
                }
                .frame(width: 200, height: 200)
                .ignoresSafeArea()
        }
    }

    private func plain(_ gray: CGFloat) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        return try #require(context.makeImage())
    }

    /// Helligkeit (0…255) hinter dem Text.
    private func brightness(in view: UIView) -> Int {
        let rendered = UIGraphicsImageRenderer(size: view.bounds.size).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        guard let image = rendered.cgImage else { return -1 }
        let scale = CGFloat(image.width) / view.bounds.width
        var data = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        let height = CGFloat(image.height)
        context?.draw(image, in: CGRect(x: -40 * scale, y: -(height - 1 - 104 * scale), width: CGFloat(image.width), height: height))
        return Int(data[0])
    }

    /// Ein anderes Bild gleicher Größe bekommt seinen eigenen Schatten, auch wenn die Messung des alten noch läuft; ein
    /// unverändertes behält seinen, wenn der Zwischenspeicher inzwischen geleert wurde.
    @Test func theShadowBelongsToTheShownBitmap() async throws {
        let model = ScrimModel(bitmap: try plain(0))
        let host = UIHostingController(rootView: ScrimHarness(model: model))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        func settled() async throws -> Int {
            try await Task.sleep(for: .milliseconds(700))
            return brightness(in: host.view)
        }

        let dark = try await settled()
        #expect(dark > 180, "dunkles Bild, schwacher Schatten: \(dark)")
        model.bitmap = try plain(1)
        let bright = try await settled()
        #expect(bright > 0 && bright < 130, "helles Bild, starker Schatten: \(bright)")

        // Schneller Wechsel: Die Messung des dunklen Bildes darf nicht am hellen landen.
        model.bitmap = try plain(0)
        try await Task.sleep(for: .milliseconds(1))
        model.bitmap = try plain(1)
        #expect(abs(try await settled() - bright) <= 2)

        model.bitmap = try plain(0)
        #expect(abs(try await settled() - dark) <= 2)
        model.others = try (0..<70).map { _ in try plain(0.5) }
        #expect(abs(try await settled() - dark) <= 2, "Schatten nach dem Leeren des Speichers verloren")
    }
}
#endif
