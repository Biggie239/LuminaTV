#if DEBUG
import AVKit
import ImageIO
import SwiftUI
import UIKit
@testable import IPTVDesignSystem
import IPTVModels
import IPTVPlayerSession
import IPTVSync
import Testing
@testable import IPTVPlayer_iOS

/// B-898 R9-5 (Plan R9 §7.3): Messtest der Zustandsflächen auf iPhone und iPad. Die **echten** Ansichten
/// (`PlayerTopBar`, `PlayerPlaybackErrorView`, `ProviderWaitCard`, `AutoplayCountdownOverlay`) mit erfundenen Werten, ohne
/// Engine, Sitzung, Netz und Wartezeit; gemessen werden Rahmen nach dem Auslegen. Die Bühne stammt aus
/// `PhonePlayerChromeMeasureHostedTests` (dort geteilt, nicht doppelt gepflegt).
///
/// Geprüft: die Kopfzeile ohne Bedienung sitzt am Platz des Schließen-Knopfs der Bedienung (Rand aus der gemessenen
/// Breite, Knopf 44, Titel linksbündig daneben); bei großer Schrift bleiben Titel, Schließen und die Knöpfe der Flächen im
/// Bild erreichbar; die Meldung bleibt unter der höchsten Textbreite.
extension PhonePlayerChromeMeasureHostedTests {
    enum StateKind: String, CaseIterable, Sendable {
        case fehler, fehlerVonVorn, fehlerFassung, wartekarte, countdown
    }

    nonisolated static let stateSizes: [CGSize] = [
        CGSize(width: 375, height: 667), CGSize(width: 393, height: 852), CGSize(width: 852, height: 393),
        CGSize(width: 820, height: 1180)
    ]

    @ViewBuilder
    private func stateView(_ kind: StateKind) -> some View {
        switch kind {
        case .fehler:
            PlayerPlaybackErrorView(
                message: PlayerFailure.liveStreamUnavailable.localizedMessage, onRetry: {}, onDismiss: {}
            )
        case .fehlerFassung:
            PlayerPlaybackErrorView(
                message: PlayerFailure.liveStreamUnavailable.localizedMessage, onRetry: {}, onDismiss: {}, onChooseOtherVersion: {}
            )
        case .fehlerVonVorn:
            PlayerPlaybackErrorView(
                message: PlayerFailure.archiveUnavailable.localizedMessage, onRetry: {}, onDismiss: {}, onReturnToLive: {}
            )
        case .wartekarte:
            ProviderWaitCard(
                wait: PlayerSessionModel.ProviderWait(round: 2, nextRetryAt: Date().addingTimeInterval(3600)), onCancel: {}
            )
        case .countdown:
            AutoplayCountdownOverlay(
                entry: EpisodeAutoplayQueue.Entry(
                    item: PlayableItem(streamID: "stage-next", title: "Testserie · S1 · E4", kind: .series),
                    seasonNumber: 1, episodeNumber: 5, displayLabel: "S1 · E5 · Testfolge"
                ),
                onPlayNow: {}, onCancel: {}
            )
        }
    }

    private func makeStateStage<Content: View>(
        _ content: Content, size: CGSize, type: DynamicTypeSize = .large, key: String = "player.close"
    ) async throws -> Stage {
        let sink = Sink()
        let root = ZStack {
            Color.black
            content
        }
        .environment(\.dynamicTypeSize, type)
        .environment(\.verticalSizeClass, size.height < size.width && size.width < 900 ? .compact : .regular)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
        let stage = try Stage(root: root, sink: sink, size: size)
        await stage.settle(requiring: key)
        return stage
    }

    // MARK: - Kopfzeile ohne Bedienung

    @Test("Kopfzeile ohne Bedienung: Schließen am Platz der Bedienung, Knopf 44, Titel linksbündig daneben", arguments: stateSizes)
    func topBarSitsWhereTheControlsSit(size: CGSize) async throws {
        let stage = try await makeStateStage(PlayerTopBar(title: "Teststation Eins", onDismiss: {}), size: size)
        defer { stage.close() }
        let chrome = PlayerChromeMetrics(windowWidth: size.width)
        let close = try frame(stage, "player.close")
        let title = try frame(stage, "player.topTitle")
        #expect(near(close.minX, chrome.margin, stage), "Rand \(close.minX) ≠ \(chrome.margin) bei \(size.width)")
        #expect(near(close.minY, chrome.verticalEdge, stage), "oben \(close.minY)")
        #expect(near(close.width, 44, stage) && near(close.height, 44, stage), "Knopf \(close)")
        // Titel rechts neben dem Knopf mit dem Abstand der Kopfzeile (12), nicht mittig.
        #expect(near(title.minX - close.maxX, chrome.headerButtonGap, stage), "Abstand \(title.minX - close.maxX)")
        #expect(title.midX < size.width / 2, "Titel steht links, nicht mittig: \(title)")
    }

    @Test("Kopfzeile bei AX5: Titel sichtbar und Schließen im Bild erreichbar")
    func topBarAtAccessibility5() async throws {
        for size in [CGSize(width: 393, height: 852), CGSize(width: 852, height: 393)] {
            let stage = try await makeStateStage(
                PlayerTopBar(title: "Teststation Eins", onDismiss: {}), size: size, type: .accessibility5
            )
            defer { stage.close() }
            let close = try frame(stage, "player.close")
            let title = try frame(stage, "player.topTitle")
            #expect(near(close.width, 44, stage) && close.maxX <= size.width && close.maxY <= size.height)
            #expect(title.width > 0 && title.maxX <= size.width, "Titel \(title) bei \(size)")
        }
    }

    // MARK: - Fehleransicht, Wartekarte, Countdown

    @Test("Zustandsflächen: Knöpfe im Bild, Meldung höchstens 640 breit, bei Standard und AX5", arguments: stateSizes)
    func buttonsStayInsideAndMessageIsCapped(size: CGSize) async throws {
        for type in [DynamicTypeSize.large, .accessibility5] {
            for kind in StateKind.allCases {
                let primaryKey = kind == .countdown ? "countdown.play" : "state.primary"
                let stage = try await makeStateStage(stateView(kind), size: size, type: type, key: primaryKey)
                defer { stage.close() }
                let bounds = CGRect(origin: .zero, size: size)
                let primary = try frame(stage, primaryKey)
                #expect(bounds.insetBy(dx: -stage.pixel, dy: -stage.pixel).contains(primary), "\(kind) \(type) \(size): \(primary)")
                if kind != .wartekarte {
                    let secondaryKey = kind == .countdown ? "countdown.cancel" : "state.secondary"
                    let secondary = try frame(stage, secondaryKey)
                    #expect(
                        bounds.insetBy(dx: -stage.pixel, dy: -stage.pixel).contains(secondary),
                        "\(kind) \(type) \(size): \(secondary)"
                    )
                }
                // Fehler- und Warteflächen melden ihre Meldung verpflichtend; der Countdown hat keine Meldung.
                if kind == .fehlerFassung {
                    // B-908 P4e-2: der dritte Knopf steht zwischen Hauptknopf und „Schließen“ und im Bild.
                    let other = try frame(stage, "state.otherVersion")
                    let secondary = try frame(stage, "state.secondary")
                    #expect(bounds.insetBy(dx: -stage.pixel, dy: -stage.pixel).contains(other), "\(type) \(size): \(other)")
                    #expect(primary.maxY <= other.minY && other.maxY <= secondary.minY, "Reihenfolge der drei Knöpfe")
                }
                if kind != .countdown {
                    let message = try frame(stage, "state.message")
                    #expect(message.width <= 640 + stage.pixel, "Meldung \(message.width)")
                }
            }
        }
    }

    /// B-940 (3): Bei größter Schrift im iPhone-Querformat drückte der Stapel die Meldung auf „…“ zusammen, und das feste
    /// Symbolfeld ragte in den Text. Jetzt scrollen Symbol und Meldung über den stehenden Knöpfen. Die Bezugshöhe der Meldung
    /// stammt aus einer Bühne derselben Breite, die hoch genug für alles ist (gleicher Umbruch, keine Stauchung).
    @Test("Zustandsflächen bei AX5: Meldung ungekürzt, Symbol über der Meldung, Kopf über den Knöpfen", arguments: [
        CGSize(width: 852, height: 393), CGSize(width: 393, height: 852), CGSize(width: 375, height: 667)
    ])
    func headerScrollsInsteadOfSqueezing(size: CGSize) async throws {
        for kind in [StateKind.fehler, .fehlerVonVorn, .fehlerFassung, .wartekarte] {
            let tall = try await makeStateStage(
                stateView(kind), size: CGSize(width: size.width, height: 4_000), type: .accessibility5, key: "state.message"
            )
            let fullHeight = try frame(tall, "state.message").height
            tall.close()
            let stage = try await makeStateStage(stateView(kind), size: size, type: .accessibility5, key: "state.message")
            defer { stage.close() }
            let symbol = try frame(stage, "state.symbol")
            let message = try frame(stage, "state.message")
            let header = try frame(stage, "state.header")
            let primary = try frame(stage, "state.primary")
            #expect(message.height >= fullHeight - stage.pixel, "\(kind) \(size): Meldung \(message.height) < \(fullHeight)")
            #expect(symbol.maxY <= message.minY + stage.pixel, "\(kind) \(size): Symbol \(symbol) ragt in \(message)")
            #expect(header.maxY <= primary.minY + stage.pixel, "\(kind) \(size): Kopf \(header) über Knopf \(primary)")
            #expect(symbol.minY >= header.minY - stage.pixel, "\(kind) \(size): Symbol über dem Kopf abgeschnitten")
            if size.width > size.height, kind == .fehlerFassung {
                // Belegt, dass der Fall den Scrollweg nimmt: Die Meldung reicht über den sichtbaren Kopf hinaus.
                #expect(message.maxY > header.maxY + stage.pixel, "\(size): Kopf scrollt nicht (\(header), \(message))")
            }
        }
    }

    /// Die Wartekarte liegt im Player unter der Kopfzeile mit „Schließen“ (`ProviderWaitLayer`). Gemessen wird
    /// beides zusammen: Der Anfang des Symbols steht unter der Unterkante von Knopf **und** Titel (bei AX5 ist der Titel höher als
    /// der Knopf). Bei AX5 scrollt die Karte auf allen drei Größen verbindlich; bei Standardschrift steht sie mittig darunter.
    @Test("Wartekarte: Symbol beginnt unter der echten Kopfzeile, bei Standard und AX5", arguments: [
        CGSize(width: 852, height: 393), CGSize(width: 393, height: 852), CGSize(width: 375, height: 667)
    ])
    func waitCardStartsBelowTheTopBar(size: CGSize) async throws {
        for type in [DynamicTypeSize.large, .accessibility5] {
            let stage = try await makeStateStage(
                ProviderWaitLayer(
                    wait: PlayerSessionModel.ProviderWait(round: 2, nextRetryAt: Date().addingTimeInterval(3600)), onCancel: {},
                    topBar: { PlayerTopBar(title: "Teststation Eins", onDismiss: {}) }
                ),
                size: size, type: type, key: "state.message"
            )
            defer { stage.close() }
            let symbol = try frame(stage, "state.symbol")
            let message = try frame(stage, "state.message")
            let header = try frame(stage, "state.header")
            let barBottom = max(try frame(stage, "player.close").maxY, try frame(stage, "player.topTitle").maxY)
            #expect(symbol.minY >= barBottom - stage.pixel, "\(type) \(size): Symbol \(symbol) unter Kopfzeile \(barBottom)")
            if type == .accessibility5 {
                #expect(message.maxY > header.maxY + stage.pixel, "\(size): Karte scrollt nicht (\(header), \(message))")
            }
        }
    }

    @Test("Zustandsflächen bei Standardschrift: Kopf scrollt nicht, Symbol und Meldung stehen wie bisher")
    func headerStaysPlainAtStandardSize() async throws {
        for size in Self.stateSizes {
            for kind in [StateKind.fehler, .fehlerVonVorn, .fehlerFassung, .wartekarte] {
                let stage = try await makeStateStage(stateView(kind), size: size, key: "state.message")
                defer { stage.close() }
                let symbol = try frame(stage, "state.symbol")
                let message = try frame(stage, "state.message")
                let header = try frame(stage, "state.header")
                #expect(near(header.minY, symbol.minY, stage), "\(kind) \(size): Kopf \(header), Symbol \(symbol)")
                #expect(message.maxY <= header.maxY + stage.pixel, "\(kind) \(size): Meldung \(message) über Kopf \(header)")
            }
        }
    }

    @Test("Fehleransicht: Symbolfeld 48, Hauptknopf nicht niedriger als 48 und über dem Sekundärknopf")
    func errorViewValues() async throws {
        let stage = try await makeStateStage(stateView(.fehler), size: CGSize(width: 393, height: 852), key: "state.primary")
        defer { stage.close() }
        let symbol = try frame(stage, "state.symbol")
        let primary = try frame(stage, "state.primary")
        let secondary = try frame(stage, "state.secondary")
        #expect(near(symbol.width, 48, stage) && near(symbol.height, 48, stage), "Symbol \(symbol)")
        #expect(primary.height >= ControlMetrics.phone.buttonHeight - stage.pixel, "Hauptknopf \(primary.height)")
        #expect(primary.maxY <= secondary.minY, "Hauptknopf über Sekundärknopf")
        #expect(near(primary.midX, 393 / 2, stage) && near(secondary.midX, 393 / 2, stage))
    }

    // MARK: - Kapsel (rein visuelle Teilansicht des Prüfstands)

    @Test("Kapsel: rechte Kante auf der Randlinie, mindestens 44 hoch, mit Zählung und AX5 im Bild", arguments: [
        CGSize(width: 393, height: 852), CGSize(width: 852, height: 393)
    ])
    func capsuleSitsOnTheEdgeLine(size: CGSize) async throws {
        for type in [DynamicTypeSize.large, .accessibility5] {
            for kind in [PlayerStageCapsule.Kind.skip, .nextEpisode, .countdown(focus: .primary)] {
                let stage = try await makeStateStage(PlayerStageCapsule(kind: kind), size: size, type: type, key: "capsule.primary")
                defer { stage.close() }
                let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -stage.pixel, dy: -stage.pixel)
                let primary = try frame(stage, "capsule.primary")
                #expect(primary.height >= 44 - stage.pixel, "Höhe \(primary.height)")
                #expect(bounds.contains(primary), "\(kind) \(type) \(size): \(primary)")
                if case .countdown = kind {
                    let cancel = try frame(stage, "capsule.cancel")
                    #expect(bounds.contains(cancel), "Abbrechen \(cancel)")
                    #expect(near(cancel.maxX, size.width - SkipOfferPlacement.horizontalInset(windowWidth: size.width), stage), "rechts \(cancel.maxX)")
                } else {
                    #expect(near(primary.maxX, size.width - SkipOfferPlacement.horizontalInset(windowWidth: size.width), stage), "rechts \(primary.maxX)")
                }
            }
        }
    }

    @Test("Kapsel steht auf der Randlinie der Bedienung (20 unter 520 pt, sonst 32), ihre Kontur ist eine Haarlinie")
    func capsuleEdgeMatchesChrome() {
        #expect(SkipOfferPlacement.horizontalInset(windowWidth: 393) == PlayerChromeMetrics(windowWidth: 393).margin)
        #expect(SkipOfferPlacement.horizontalInset(windowWidth: 519) == 20)
        #expect(SkipOfferPlacement.horizontalInset(windowWidth: 520) == 32)
        #expect(SkipOfferPlacement.horizontalInset(windowWidth: 521) == 32)
        #expect(PlayerChromeMetrics(windowWidth: 393).capsuleOutlineWidth == Spacing.hairline)
        #expect(SkipOfferButton.Metrics.minimumHeight >= 44)
    }
}

/// B-898 R9-5: Die Radio-Fläche im **AVKit-Host** (eigener Hosting-Controller im Überlagerungsbereich) hängt nicht
/// an der dunklen Umgebung der Player-Wurzel. Der Test beginnt mit **heller** Umgebung, hängt die Fläche über den tatsächlichen
/// Einhängeweg ein (`syncRadioSurface`, wiederverwendeter Controller) und liest das **gezeichnete** Bild: Ein dunkles Logo auf
/// durchsichtigem Grund bekommt nur in der dunklen Umgebung das helle Plättchen. Die Logos erzeugt der Prüfstand lokal
/// (`PlayerStageRadioLogos`) und liegen vorab im Bildspeicher der Fläche (`PosterImageCache`): kein Netz, kein Protokoll-Handler.
@MainActor
@Suite struct RadioSurfaceHostSchemeHostedTests {
    private let size = CGSize(width: 400, height: 800)

    /// Legt das erzeugte Testlogo unter seiner erfundenen Adresse in den Bildspeicher; die Fläche liest es beim ersten Zeichnen.
    private static func seed(_ kind: PlayerStageRadioLogos.Kind) throws {
        let data = try #require(PlayerStageRadioLogos.pngData(kind))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let url = try #require(URL(string: PlayerStageRadioLogos.url(kind)))
        PosterImageCache.shared.store(image, for: url, requestedPixelSize: 4_000)
    }

    private func window(for controller: AVPlayerViewController) throws -> UIWindow {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        // Helle Ausgangsumgebung wie bei einem App-Modus „hell“ ohne die Wurzel des Players.
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = controller
        window.makeKeyAndVisible()
        return window
    }

    /// Zählt Pixel des hellen Plättchens (`#FFFDF9`) und des reinen Weiß (helles Logo) im gezeichneten Bild des Hosts. Das Bild wird
    /// vorher in ein festes RGBA-Format gezeichnet (die Kanalreihenfolge des Renderers ist nicht festgelegt).
    private struct PixelCounts {
        var plate = 0, white = 0, lit = 0
    }

    private func counts(_ view: UIView) -> PixelCounts {
        let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        guard let cg = image.cgImage else { return PixelCounts() }
        let width = cg.width, height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return PixelCounts() }
        var result = PixelCounts()
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let (red, green, blue) = (pixels[index], pixels[index + 1], pixels[index + 2])
            // Das Plättchen ist cremefarben (Rot über Blau um 6), Ränder eines weißen Logos sind grau (gleiche Kanäle).
            if red >= 250, green >= 248, (3...12).contains(Int(red) - Int(blue)) { result.plate += 1 }
            if red >= 254, green >= 254, blue >= 254 { result.white += 1 }
            if red > 40 || green > 40 || blue > 40 { result.lit += 1 }
        }
        return result
    }

    private func waitUntil(_ view: UIView, _ condition: (PixelCounts) -> Bool) async -> Bool {
        for _ in 0..<40 {
            view.setNeedsLayout()
            view.layoutIfNeeded()
            if condition(counts(view)) { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test("AVKit-Radio aus heller Umgebung: dunkles Logo bekommt sein Plättchen, helles Logo steht frei, ohne Logo verschwindet es")
    func darkSchemeHoldsInsideTheAVKitHost() async throws {
        try Self.seed(.dunkel)
        try Self.seed(.hell)
        let controller = AVPlayerViewController()
        controller.loadViewIfNeeded()
        let window = try window(for: controller)
        defer { window.isHidden = true }

        // Bild → Radio mit dunklem Logo: das Plättchen erscheint trotz heller Ausgangsumgebung.
        AVPlayerViewControllerRepresentable.syncRadioSurface(
            isRadio: true, title: "Teststation Radio", logoURL: PlayerStageRadioLogos.url(.dunkel), on: controller
        )
        let host = try #require(controller.children.compactMap { $0 as? RadioSurfaceHostingController }.first)
        // Der System-Player zeichnet seine Oberfläche selbst dunkel; der Host der Radio-Fläche soll hier gerade **nicht** davon
        // erben, damit der Test die eigene dunkle Umgebung der Fläche belegt (und nicht die des Players).
        controller.overrideUserInterfaceStyle = .light
        host.overrideUserInterfaceStyle = .light
        let found = await waitUntil(host.view) { $0.plate > 150 }
        #expect(found, "kein helles Plättchen hinter dem dunklen Logo: \(counts(host.view)) \(host.view.bounds) \(host.view.window == nil)")

        // Austausch des Inhalts am selben Controller (gleiche Fläche): helles Logo, kein Plättchen mehr.
        AVPlayerViewControllerRepresentable.syncRadioSurface(
            isRadio: true, title: "Teststation Radio", logoURL: PlayerStageRadioLogos.url(.hell), on: controller
        )
        let same = try #require(controller.children.compactMap { $0 as? RadioSurfaceHostingController }.first)
        #expect(same === host)
        #expect(await waitUntil(host.view) { $0.plate == 0 && $0.white > 150 }, "helles Logo steht nicht frei")

        // Radio → Bild: die Fläche ist weg, im Überlagerungsbereich bleibt nichts stehen.
        AVPlayerViewControllerRepresentable.syncRadioSurface(isRadio: false, title: "Fernsehen", logoURL: nil, on: controller)
        #expect(controller.children.compactMap { $0 as? RadioSurfaceHostingController }.isEmpty)
        #expect(controller.contentOverlayView?.subviews.isEmpty ?? true)
    }
}
#endif
