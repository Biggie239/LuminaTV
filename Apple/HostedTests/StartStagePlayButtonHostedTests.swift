import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVModels
@testable import IPTVMetadata
@testable import IPTVPlayer_iOS
@testable import IPTVSync

/// „Abspielen“ auf der Start-Bühne (B-974): Der Knopf kennt den Fortschritt der gezeigten Folie, und eine offene
/// Startwahl gilt nur für die Folie, auf der sie geöffnet wurde.
@Suite @MainActor struct StartStagePlayButtonHostedTests {
    @Observable final class SlideshowProbe {
        var index = 0
        var hold: (UUID, Bool) -> Void = { _, _ in }
    }

    struct SlideshowItem: Identifiable { let id: Int }

    @Observable final class Model {
        var index = 0
        /// Was die Bedienung an die Rotation meldet (`HeroSlideshowContext.hold`).
        var pausesRotation = false
        var isPlayerClosed = true
        var played: [(id: String, policy: PlaybackResumePolicy)] = []
    }

    /// Ein Archiv, das beim ersten Lesen scheitert und danach den echten Stand liefert.
    final class FlakyReader: @unchecked Sendable {
        var failures = 1
        var reads = 0
        /// Hält jedes Lesen an, solange `true`.
        var holds = false
        /// Liest erfolgreich, aber ohne Fortschritt, solange `true` (Fortschritt inzwischen entfernt).
        var forgets = false
        /// Ein angehaltenes Lesen wurde abgebrochen.
        var cancelled = false
    }

    private struct ReadFailed: Error {}

    private struct Host: View {
        let model: Model
        let slides: [HomeContent.HeroSlide]
        var flaky: FlakyReader?

        var body: some View {
            HomeStagePlayButton(
                slide: slides[model.index], slides: slides,
                controls: HomeStageMetrics(arrangement: .scene, windowWidth: 393).controls, isPlayerClosed: model.isPlayerClosed,
                onPlay: { model.played.append(($0.id, $1)) },
                onHold: { model.pausesRotation = $1 },
                readProgress: flaky.map { flaky in
                    { slide, container in
                        flaky.reads += 1
                        while flaky.holds {
                            do { try await Task.sleep(for: .milliseconds(10)) } catch {
                                flaky.cancelled = true
                                throw error
                            }
                        }
                        if flaky.failures > 0 {
                            flaky.failures -= 1
                            throw ReadFailed()
                        }
                        if flaky.forgets { return nil }
                        let (streamID, sourceID) = (slide.channel?.streamID ?? "", slide.channel?.sourceID ?? UUID())
                        return try await WatchProgressRepository.make(modelContainer: container).progress(
                            streamID: streamID, sourceID: sourceID, kind: .vod
                        )
                    }
                }
            )
        }
    }

    @MainActor private struct Bed {
        let model: Model
        let probe: StartChoiceProbe
        let window: UIWindow
        let container: ModelContainer
        let sourceID: UUID
        var frame: StartChoiceProbe.Frame? { probe.latest[.playButton] }
    }

    private func slide(_ id: String, source: UUID) -> HomeContent.HeroSlide {
        let channel = CachedChannel(streamID: id, name: "Film \(id)", logoURL: nil, kind: .vod, sourceID: source)
        let item = CatalogItem(
            title: "Film \(id)", year: "", genre: "", kind: .film, gradientTop: .gray, gradientBottom: .black
        )
        return HomeContent.HeroSlide(id: id, content: .movie(channel), item: item)
    }

    /// Folie „a“ ist angefangen, „b“ nicht.
    private func bed(flaky: FlakyReader? = nil) async throws -> Bed {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        // Fortschritt nimmt das Archiv nur für eine vorhandene Quelle an.
        let source = Source(kind: .m3uURL, displayName: "Test", credentialRef: UUID())
        container.mainContext.insert(source)
        try container.mainContext.save()
        let sourceID = source.id
        try await WatchProgressRepository.make(modelContainer: container).record(
            streamID: "a", sourceID: sourceID, kind: .vod, position: 1_200, duration: 6_000
        )
        let (model, probe) = (Model(), StartChoiceProbe())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 500))
        window.windowScene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "verlangt eine UIWindowScene der App"
        )
        window.rootViewController = UIHostingController(
            rootView: Host(model: model, slides: [slide("a", source: sourceID), slide("b", source: sourceID)], flaky: flaky)
                .environment(\.startChoiceProbe, probe)
                .modelContainer(container)
        )
        window.makeKeyAndVisible()
        return Bed(model: model, probe: probe, window: window, container: container, sourceID: sourceID)
    }

    /// Startet einen neuen Lesedurchgang der Beschriftungen, wie nach dem Schließen des Players.
    private func reread(_ bed: Bed) async throws {
        bed.model.isPlayerClosed = false
        try await Task.sleep(for: .milliseconds(100))
        bed.model.isPlayerClosed = true
    }

    private func wait(_ label: String, until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(condition(), "nicht eingetreten: \(label)")
    }

    @Test func theButtonAsksForAStartedFilmAndStartsAFreshOneDirectly() async throws {
        let bed = try await bed()
        defer { bed.window.isHidden = true }
        await wait("Beschriftung gelesen") { bed.frame?.requiresChoice == true }
        bed.frame?.tap()
        await wait("Dialog offen") { bed.frame?.isOpen() == true }
        #expect(bed.model.played.isEmpty)
        bed.frame?.answer(.fromStart)
        #expect(bed.model.played.map(\.id) == ["a"] && bed.model.played.first?.policy == .fromStart)

        bed.model.index = 1
        await wait("Folie b") { bed.frame?.requiresChoice == false }
        bed.frame?.tap()
        await wait("direkter Start") { bed.model.played.count == 2 }
        #expect(bed.model.played.last?.id == "b" && bed.model.played.last?.policy == .automatic)
    }

    /// Ersetzt ein Neuaufbau die Folie bei offenem Dialog, schließt er ohne Start und steht nie über der neuen Folie.
    @Test func anOpenChoiceClosesWithoutStartingWhenItsSlideIsReplaced() async throws {
        let bed = try await bed()
        defer { bed.window.isHidden = true }
        await wait("Beschriftung gelesen") { bed.frame?.requiresChoice == true }
        bed.frame?.tap()
        await wait("Dialog offen") { bed.frame?.isOpen() == true }
        bed.model.index = 1
        await wait("Folie b") { bed.frame?.requiresChoice == false }
        #expect(bed.frame?.isOpen() == false)
        await wait("Dialog verschwunden") { bed.window.rootViewController?.presentedViewController == nil }
        #expect(bed.model.played.isEmpty)
    }

    /// **Die Fehlerklasse:** Der gemerkte Stand sagt „kein Fortschritt“, inzwischen ist
    /// aber einer entstanden (Detailseite, anderer Player, anderes Gerät). Der Tipp liest frisch und fragt — er startet nie
    /// mit dem alten Stand. Gilt für jeden Weg, auf dem der Fortschritt sich ändert, weil die Entscheidung keinen gemerkten
    /// Stand kennt.
    @Test func theTapDecidesWithAFreshReadNotWithTheRememberedOne() async throws {
        let bed = try await bed()
        defer { bed.window.isHidden = true }
        bed.model.index = 1
        await wait("Folie b: kein Fortschritt gemerkt") {
            bed.frame?.announcement == "Abspielen, Film b" && bed.frame?.requiresChoice == false
        }
        try await WatchProgressRepository.make(modelContainer: bed.container).record(
            streamID: "b", sourceID: bed.sourceID, kind: .vod, position: 900, duration: 6_000
        )
        bed.frame?.tap()
        await wait("Dialog offen") { bed.frame?.isOpen() == true }
        #expect(bed.model.played.isEmpty, "mit dem gemerkten Leerstand gestartet")
        #expect(bed.frame?.requiresChoice == true, "Beschriftung folgt dem frischen Stand")
    }

    /// Ein erfolgreiches Lesen ohne Fortschritt ersetzt eine gemerkte „Fortsetzen“-Beschriftung; ein
    /// Lesefehler lässt sie stehen.
    @Test func aConfirmedEmptyReadReplacesTheResumeLabel() async throws {
        let flaky = FlakyReader()
        flaky.failures = 0
        let bed = try await bed(flaky: flaky)
        defer { bed.window.isHidden = true }
        await wait("Fortsetzen gelesen") { bed.frame?.announcement == "Fortsetzen, Film a" }

        // Ein Lesefehler beim nächsten Durchgang ändert die Beschriftung nicht.
        flaky.failures = 2
        try await reread(bed)
        await wait("Durchgang mit Fehlern beendet") { flaky.failures == 0 }
        #expect(bed.frame?.announcement == "Fortsetzen, Film a", "Lesefehler hat die Beschriftung verändert")

        // Der Fortschritt ist inzwischen entfernt: Der nächste Durchgang liest erfolgreich leer.
        flaky.forgets = true
        try await reread(bed)
        await wait("Abspielen nach Leerstand") {
            bed.frame?.announcement == "Abspielen, Film a" && bed.frame?.requiresChoice == false
        }
    }

    /// Ein abgebrochener Durchgang liest die übrigen Folien nicht mehr.
    @Test func aCancelledLabelPassStopsReading() async throws {
        let flaky = FlakyReader()
        flaky.failures = 0
        let bed = try await bed(flaky: flaky)
        defer { bed.window.isHidden = true }
        await wait("erster Durchgang") { flaky.reads == 2 }
        flaky.holds = true
        try await reread(bed)
        await wait("zweiter Durchgang liest Folie a") { flaky.reads == 3 }
        // Der Durchgang wird abgebrochen, während er Folie a liest; Folie b wird danach nicht mehr gelesen.
        bed.model.isPlayerClosed = false
        await wait("Durchgang abgebrochen") { flaky.cancelled }
        flaky.holds = false
        try await Task.sleep(for: .milliseconds(300))
        #expect(flaky.reads == 3, "nach dem Abbruch weitergelesen")
    }

    /// Scheitert das Lesen beim Tipp, startet nichts; der nächste Tipp liest erneut und fragt.
    @Test func aFailedReadAtTheTapNeverStarts() async throws {
        let flaky = FlakyReader()
        flaky.failures = 0
        let bed = try await bed(flaky: flaky)
        defer { bed.window.isHidden = true }
        await wait("Beschriftung gelesen") { bed.frame?.requiresChoice == true }
        flaky.failures = 1
        bed.frame?.tap()
        await wait("Lesen beendet") { flaky.failures == 0 && bed.frame?.isEnabled == true }
        #expect(bed.model.played.isEmpty && bed.frame?.isOpen() == false)
        bed.frame?.tap()
        await wait("Dialog offen") { bed.frame?.isOpen() == true }
        #expect(bed.model.played.isEmpty)
    }

    /// Ab dem Tipp steht die Rotation, auch während des Lesens; mit dem Dialog bleibt sie stehen,
    /// danach läuft sie weiter.
    @Test func theRotationPausesFromTheTapUntilTheChoiceIsMade() async throws {
        let flaky = FlakyReader()
        flaky.failures = 0
        let bed = try await bed(flaky: flaky)
        defer { bed.window.isHidden = true }
        await wait("Beschriftung gelesen") { bed.frame?.requiresChoice == true }
        #expect(bed.model.pausesRotation == false)
        flaky.holds = true
        bed.frame?.tap()
        // Synchron im Tipp, noch vor jeder Darstellung: Ein in diesem Augenblick fälliger Timer sieht die Sperre schon.
        #expect(bed.model.pausesRotation, "Sperre nicht synchron gesetzt")
        flaky.holds = false
        await wait("Dialog offen") { bed.frame?.isOpen() == true }
        #expect(bed.model.pausesRotation)
        bed.frame?.cancel()
        await wait("Rotation läuft wieder") { !bed.model.pausesRotation }
    }

    /// Die Rotation selbst respektiert die synchrone Sperre: Ein fälliger Timer wechselt die Folie nicht, solange
    /// gesperrt ist, und läuft danach weiter.
    @Test func aHeldSlideshowDoesNotAdvance() async throws {
        let probe = SlideshowProbe()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 300))
        window.rootViewController = UIHostingController(
            rootView: HomeHeroSlideshow(slides: [SlideshowItem(id: 0), SlideshowItem(id: 1)], slideDuration: .milliseconds(150)) { stage in
                Color.clear.onAppear { probe.hold = stage.hold }
                    .onChange(of: stage.activeIndex, initial: true) { _, index in probe.index = index }
            }
        )
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        await wait("Rotation läuft") { probe.index == 1 }
        let (first, second) = (UUID(), UUID())
        probe.hold(first, true)
        let held = probe.index
        try await Task.sleep(for: .milliseconds(400))
        #expect(probe.index == held, "Folie trotz Sperre gewechselt")
        // Ein neuer Besitzer übernimmt; die verspätete Freigabe des alten löst seine Sperre nicht.
        probe.hold(second, true)
        probe.hold(first, false)
        try await Task.sleep(for: .milliseconds(400))
        #expect(probe.index == held, "fremde Freigabe hat die Sperre gelöst")
        probe.hold(second, false)
        await wait("Rotation läuft wieder") { probe.index != held }
    }
}
