import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R10a-5: Downloads-Liste auf Leinwand.
///
/// - **Titel im Inhalt:** Die echte `DownloadsScreen` steht in festen Fensterbreiten; der Titel (fester Text „Downloads“)
///   beginnt auf der Randlinie des Rasters (`GridMetrics.margin`, nach Fensterbreite, Größenklasse bewusst kompakt).
/// - **Zeilenzustand (N3, N3b):** Jeder Zustand hat Symbol und Text; nur ein gescheiterter Download trägt sein Symbol in
///   Statusrot, alles andere ist neutral. Der Text ist nie rot.
@Suite @MainActor struct DownloadsScreenHostedTests {
    private final class Sink {
        var frames: [String: CGRect] = [:]
    }

    private func titleFrame(width: CGFloat) async throws -> (frame: CGRect, pixel: CGFloat) {
        let name = "DownloadsScreenHostedTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let parental = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DownloadsNoPasscodeAuthenticator(), isOffered: false
        )
        await parental.load()
        let sink = Sink()
        let height: CGFloat = 1200
        let root = NavigationStack { DownloadsScreen() }
            .environment(parental)
            .environment(ImportFlowController())
            .environment(ArtworkLoaderProvider(container: container))
            .environment(\.modelSaveTicks, .quiet)
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.appDefaults, defaults)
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
        host.view.layoutIfNeeded()
        var stable = 0
        var previous: [String: CGRect]?
        for _ in 0..<125 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
            let current = sink.frames
            let ready = current[LeinwandPageTitle.measureID] != nil
            stable = (ready && current == previous) ? stable + 1 : 0
            previous = current
            if stable >= 3 { break }
        }
        window.isHidden = true
        let frame = try #require(sink.frames[LeinwandPageTitle.measureID], "Titel nicht gemessen")
        return (frame, 1 / max(host.traitCollection.displayScale, 1))
    }

    @Test(arguments: [393, 626, 820] as [CGFloat])
    func theTitleStartsOnTheMarginOfTheWindowWidth(width: CGFloat) async throws {
        let margin = GridMetrics(windowWidth: width).margin
        let result = try await titleFrame(width: width)
        #expect(
            abs(result.frame.minX - margin) <= result.pixel,
            "Breite \(width): Titel bei \(result.frame.minX), Soll \(margin)"
        )
        #expect(result.frame.minY >= 0, "Titel liegt über dem Inhalt (\(result.frame.minY))")
    }

    @Test func everyStatusHasSymbolAndTextAndOnlyFailureIsRed() {
        for scheme in [ColorScheme.light, .dark] {
            for status in DownloadStatus.allCases {
                let state = DownloadStatusPresentation.rowState(
                    status: status, allowsCellular: false, cellularStalled: false, networkClass: nil,
                    byteCount: 1, suspensionReason: nil, persistedByteCount: 1, blockingDevice: nil
                )
                #expect(!state.systemImage.isEmpty, "\(status): kein Symbol")
                #expect(!state.spokenTitle.isEmpty, "\(status): kein Text")
                let symbol = DownloadsRowStatusStyle.symbolColor(for: status, scheme: scheme)
                if status == .failed {
                    #expect(symbol == DesignTokens.statusRed(for: scheme), "Fehler ohne Statusrot (\(scheme))")
                } else {
                    #expect(symbol == DesignTokens.secondaryText(for: scheme), "\(status) nicht neutral (\(scheme))")
                }
                #expect(DownloadsRowStatusStyle.textColor(for: scheme) == DesignTokens.secondaryText(for: scheme))
            }
        }
    }
}

// MARK: - B-954: Jugendschutz-Grenze beim Plakat-Nachladen

extension DownloadsScreenHostedTests {

    /// Unter greifender Sperre lädt `DownloadsScreen.healMissingArtwork` nur für sichtbare Downloads
    /// fehlende Plakate nach — niemals für verborgene. Nach dem Entsperren wird der zuvor verborgene
    /// Download regulär nachgeholt.
    @Test func lockedDownloadNeverHealsArtworkUntilUnlocked() async throws {
        let sourceID = UUID()
        let container = try makeParentalContainer(sourceID: sourceID)
        let adult = insertDownload(
            in: container, streamID: "adult-1", sourceID: sourceID,
            groupTitle: "XXX Movies", createdAt: Date(timeIntervalSince1970: 200)
        )
        let normal = insertDownload(
            in: container, streamID: "normal-1", sourceID: sourceID,
            groupTitle: "Kino", createdAt: Date(timeIntervalSince1970: 100)
        )
        try container.mainContext.save()

        let parental = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DownloadsPasscodeAuthenticator(), isOffered: true
        )
        await parental.load()
        #expect(await parental.setUpPINForDownloadsTests("1234") != .notAllowed)
        parental.relock()
        #expect(parental.lockEpoch.snapshot.isEnforcing)

        let recorder = DownloadsArtworkRecorder()
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable },
            releaseLease: { _ in },
            storeArtwork: { id, url in await recorder.recordStore(id: id, url: url) },
            sweepArtwork: { ids in await recorder.recordSweep(ids) }
        )
        let window = try hostDownloadsScreen(container: container, parental: parental, controller: controller)
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }

        // Gegenprobe: Der erlaubte Download heilt sein Plakat.
        let healedNormal = await waitUntil { await recorder.storedIDs().contains(normal.id) }
        #expect(healedNormal, "erlaubter Download muss sein Plakat nachladen")
        // Kurzer Nachlauf, damit ein fehlerhafter Folge-Abruf für den verborgenen Download sicher auffiele.
        try? await Task.sleep(for: .milliseconds(150))
        let storedUnderLock = await recorder.storedIDs()
        #expect(!storedUnderLock.contains(adult.id), "verborgener Download darf unter Sperre kein Plakat abrufen")
        let swept = await recorder.lastSweptIDs()
        #expect(swept.contains(adult.id) && swept.contains(normal.id), "Kehraus muss alle Zeilen schützen")

        // Nach dem Entsperren darf auch der zuvor verborgene Download nachladen.
        #expect(await parental.verify(try #require(ParentalPIN("1234"))) == .verified)
        let healedAdult = await waitUntil { await recorder.storedIDs().contains(adult.id) }
        #expect(healedAdult, "nach dem Entsperren muss der nun sichtbare Download nachladen")

        await HostedWindowTeardown.close(window, retaining: [container])
    }

    /// Greift die Sperre während laufender Plakat-Abrufe erneut, startet für danach verborgene Zeilen
    /// kein weiterer `storeArtwork`-Abruf.
    @Test func relockingMidHealingStopsBeforeHiddenDownload() async throws {
        let sourceID = UUID()
        let container = try makeParentalContainer(sourceID: sourceID)
        // `@Query` sortiert neueste zuerst: `first` (t=200) wird vor `hidden` (t=100) geheilt.
        let first = insertDownload(
            in: container, streamID: "first-1", sourceID: sourceID,
            groupTitle: "Kino", createdAt: Date(timeIntervalSince1970: 200)
        )
        let hidden = insertDownload(
            in: container, streamID: "adult-2", sourceID: sourceID,
            groupTitle: "XXX Movies", createdAt: Date(timeIntervalSince1970: 100)
        )
        try container.mainContext.save()

        let parental = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DownloadsPasscodeAuthenticator(), isOffered: true
        )
        await parental.load()
        // Nach dem Einrichten ist die Sitzung offen: Beide Zeilen sind zunächst sichtbar.
        #expect(await parental.setUpPINForDownloadsTests("1234") != .notAllowed)
        #expect(!parental.lockEpoch.snapshot.isEnforcing)

        let recorder = DownloadsArtworkRecorder(pauseID: first.id)
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable },
            releaseLease: { _ in },
            storeArtwork: { id, url in await recorder.recordStore(id: id, url: url) }
        )
        let window = try hostDownloadsScreen(container: container, parental: parental, controller: controller)
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }

        let enteredFirst = await waitUntil { await recorder.hasEnteredPausedCall() }
        #expect(enteredFirst, "erster Abruf muss gestartet sein")

        // Sperrwechsel mitten im ersten Abruf: Die Epoche wird sofort greifend.
        parental.relock()
        #expect(parental.lockEpoch.snapshot.isEnforcing)
        await recorder.releasePause()

        // Abwarten, damit ein ungeschützter Folge-Abruf für `hidden` sicher starten würde.
        try? await Task.sleep(for: .milliseconds(250))
        let stored = await recorder.storedIDs()
        #expect(stored.contains(first.id))
        #expect(!stored.contains(hidden.id), "nach dem Sperrwechsel darf für verborgene Zeilen kein Abruf beginnen")

        await HostedWindowTeardown.close(window, retaining: [container])
    }

    /// Echter `DownloadArtworkStore`: Wird der **angehaltene Download selbst** während seines
    /// laufenden Bildabrufs durch `relock()` verborgen, verweigert die weitergereichte Freigabe
    /// die Dateischreibung trotz eintreffender Bildbytes. Ein erlaubter Download schreibt regulär.
    @Test func relockingMidTransportPreventsDiskWriteForNowHiddenDownload() async throws {
        let sourceID = UUID()
        let container = try makeParentalContainer(sourceID: sourceID)
        let adult = insertDownload(
            in: container, streamID: "adult-mid", sourceID: sourceID,
            groupTitle: "XXX Movies", createdAt: Date(timeIntervalSince1970: 200)
        )
        let normal = insertDownload(
            in: container, streamID: "normal-mid", sourceID: sourceID,
            groupTitle: "Kino", createdAt: Date(timeIntervalSince1970: 100)
        )
        try container.mainContext.save()

        let parental = try await makeOpenParentalModel()
        let root = FileManager.default.temporaryDirectory.appending(path: "b954-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let transportGate = DownloadsTransportGate(pauseFragment: "adult-mid")
        let pngData = try #require(Self.samplePNGData())
        let store = DownloadArtworkStore(root: root, loadBytes: { url in
            await transportGate.pauseIfMatching(url)
            return pngData
        })
        let adultID = adult.id
        let controller = DownloadUIController(
            acquireLease: { _ in .unavailable }, releaseLease: { _ in },
            artworkURL: { await store.imageURL(rowID: $0) },
            storeArtworkIfAllowed: { id, url, isStillAllowed in
                await store.storeIfMissing(rowID: id, from: url, isStillAllowed: isStillAllowed)
                if id == adultID { await transportGate.markFinished() }
            },
            sweepArtwork: { await store.sweep(keepingRowIDs: $0) }
        )
        let window = try hostDownloadsScreen(container: container, parental: parental, controller: controller)
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }

        #expect(await waitUntil { await transportGate.hasEntered() }, "Transport für adult-mid muss begonnen haben")
        parental.relock()
        await transportGate.release()
        #expect(await waitUntil { await transportGate.hasFinished() }, "angehaltener Lauf muss geendet haben")
        #expect(await store.imageURL(rowID: adult.id) == nil, "verborgener Download darf nach Widerruf nichts schreiben")
        #expect(await waitUntil { await store.imageURL(rowID: normal.id) != nil }, "erlaubter Download muss schreiben")
        #expect(await store.imageURL(rowID: adult.id) == nil)
        await HostedWindowTeardown.close(window, retaining: [container])
    }

    private func makeParentalContainer(sourceID: UUID) throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        container.mainContext.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .vod, groupTitle: "XXX Movies", channelCount: 10
        ))
        container.mainContext.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .vod, groupTitle: "Kino", channelCount: 10
        ))
        return container
    }

    private func makeOpenParentalModel() async throws -> ParentalControlModel {
        let parental = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DownloadsPasscodeAuthenticator(), isOffered: true
        )
        await parental.load()
        #expect(await parental.setUpPINForDownloadsTests("1234") != .notAllowed)
        #expect(!parental.lockEpoch.snapshot.isEnforcing)
        return parental
    }

    private static func samplePNGData() -> Data? {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        return renderer.pngData { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    private func insertDownload(
        in container: ModelContainer,
        streamID: String,
        sourceID: UUID,
        groupTitle: String,
        createdAt: Date
    ) -> OfflineDownload {
        let row = OfflineDownload(
            streamID: streamID, sourceID: sourceID, kind: .vod, displayTitle: "Titel \(streamID)",
            providerArtworkURL: "https://example.test/\(streamID).jpg", groupTitle: groupTitle
        )
        row.createdAt = createdAt
        let attempt = DownloadAttempt(downloadID: row.id, status: .completed)
        attempt.download = row
        row.currentAttemptID = attempt.attemptID
        container.mainContext.insert(row)
        container.mainContext.insert(attempt)
        return row
    }

    private func hostDownloadsScreen(
        container: ModelContainer,
        parental: ParentalControlModel,
        controller: DownloadUIController
    ) throws -> UIWindow {
        let name = "DownloadsScreenHostedTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        let root = NavigationStack { DownloadsScreen() }
            .environment(parental)
            .environment(ImportFlowController())
            .environment(ArtworkLoaderProvider(container: container))
            .environment(\.downloadUIController, controller)
            .environment(\.modelSaveTicks, .quiet)
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.appDefaults, defaults)
            .defaultAppStorage(defaults)
            .modelContainer(container)
            .frame(width: 393, height: 852, alignment: .topLeading)
        let host = UIHostingController(rootView: root)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        return window
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        condition: @MainActor () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return await condition()
    }
}

private actor DownloadsArtworkRecorder {
    private var stored: [(id: UUID, url: URL)] = []
    private var swept: Set<UUID> = []
    private let pauseID: UUID?
    private var enteredPause = false
    private var releasedPause = false
    private var pauseContinuation: CheckedContinuation<Void, Never>?

    init(pauseID: UUID? = nil) {
        self.pauseID = pauseID
    }

    func recordStore(id: UUID, url: URL) async {
        stored.append((id, url))
        if id == pauseID, !releasedPause {
            enteredPause = true
            await withCheckedContinuation { continuation in
                if releasedPause {
                    continuation.resume()
                } else {
                    pauseContinuation = continuation
                }
            }
        }
    }

    func recordSweep(_ ids: Set<UUID>) {
        swept = ids
    }

    func hasEnteredPausedCall() -> Bool { enteredPause }

    func releasePause() {
        releasedPause = true
        pauseContinuation?.resume()
        pauseContinuation = nil
    }

    func storedIDs() -> [UUID] { stored.map(\.id) }
    func lastSweptIDs() -> Set<UUID> { swept }
}

/// Ein Gerät ohne Code: Der Jugendschutz ist in diesen Messungen nicht angeboten.
private struct DownloadsNoPasscodeAuthenticator: DeviceOwnerAuthenticating {
    func isDevicePasscodeSet() async -> Bool { false }
    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
}

/// Ein Gerät mit Code für die Jugendschutz-Prüfungen der Downloads-Liste.
private struct DownloadsPasscodeAuthenticator: DeviceOwnerAuthenticating {
    func isDevicePasscodeSet() async -> Bool { true }
    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .succeeded }
}

private actor DownloadsTransportGate {
    private let pauseFragment: String
    private var entered = false
    private var released = false
    private var finished = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(pauseFragment: String) {
        self.pauseFragment = pauseFragment
    }

    func pauseIfMatching(_ url: URL) async {
        guard url.absoluteString.contains(pauseFragment), !released else { return }
        entered = true
        await withCheckedContinuation { continuation in
            if released {
                continuation.resume()
            } else {
                self.continuation = continuation
            }
        }
    }

    func hasEntered() -> Bool { entered }
    func hasFinished() -> Bool { finished }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }

    func markFinished() {
        finished = true
    }
}

private extension ParentalControlModel {
    func setUpPINForDownloadsTests(_ digits: String) async -> ParentalSetupOutcome {
        guard let pin = ParentalPIN(digits), await beginNewPIN(pin, purpose: .setUp) == .ready else {
            return .notAllowed
        }
        return await confirmNewPIN(pin)
    }
}
#endif
