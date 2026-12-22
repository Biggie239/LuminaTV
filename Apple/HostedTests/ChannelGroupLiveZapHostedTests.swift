import AVKit
import Foundation
import UIKit
import Testing
import IPTVDesignSystem
import IPTVEPG
import IPTVModels
import IPTVSync
import SwiftData
import SwiftUI
@testable import IPTVPlayer_iOS
@testable import IPTVPlayerSession

/// B-741: Die Startposition fürs Zappen kommt von der angetippten Zeile, nicht von
/// einer Suche über `streamID`. Dieselbe Playlist darf denselben Stream-Link mehrfach enthalten.
@Suite struct ChannelGroupLiveZapHostedTests {
    private let sourceID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

    @Test func tappingTheSecondDuplicateRowStartsAtItsCatalogOffset() {
        let streamID = "duplicate-stream"
        let first = makeLiveChannel(streamID: streamID, name: "Sport 1")
        let second = makeLiveChannel(streamID: streamID, name: "Sport 1")
        #expect(first.id == second.id)

        let rawOffsets = [10, 14]
        let offset = LiveZapStartMapping.rawCatalogOffset(windowIndex: 1, in: rawOffsets)
        #expect(offset == 14)

        let context = LiveZapStartMapping.context(
            kind: .live,
            sourceID: sourceID,
            groupTitle: "Sport",
            rawCatalogOffset: offset,
            totalCount: 40,
            order: .nameDesc
        )
        #expect(context?.startIndex == 14)
        #expect(context?.sourceID == sourceID)
        #expect(context?.groupTitle == "Sport")
        #expect(context?.totalCount == 40)
        #expect(context?.order == .nameDesc)
    }

    /// B-903: Ohne festgehaltene Ordnung kein Zap-Kontext — ein Versatz ohne seine Reihenfolge
    /// wiese auf irgendeinen Sender.
    @Test func aMissingSortYieldsNoLiveZapContext() {
        #expect(
            LiveZapStartMapping.context(
                kind: .live, sourceID: sourceID, groupTitle: "Sport", rawCatalogOffset: 3, totalCount: 10, order: nil
            ) == nil
        )
    }

    /// B-903: Ein noch wartender HD-Lauf der ersetzten Liste sperrt den ersten Lauf der
    /// neuen nicht aus, und sein spätes Freigeben nimmt der neuen den Besitz nicht weg.
    @Test func aStaleLoadDoesNotBlockOrReleaseTheNewLoad() {
        var claim = LoadEpochClaim()
        let erster = claim.claim(1)
        let doppelt = claim.claim(1)
        let neueListe = claim.claim(2)
        #expect(erster)
        #expect(!doppelt, "dieselbe Epoche läuft schon")
        #expect(neueListe, "die neue Liste übernimmt trotz wartendem Altlauf")
        claim.release(1)
        #expect(claim.owner == 2, "der Altlauf gibt den Besitz der neuen Liste nicht frei")
        let nochmals = claim.claim(2)
        #expect(!nochmals)
        claim.release(2)
        #expect(claim.owner == nil)
    }

    /// B-903: Der gehaltene ★-Bestand gilt nur für die Lade-Epoche, unter der er gelesen
    /// wurde — nach A–Z → Z–A zeigt die Ansicht bis zum neuen Rücklauf nichts statt der alten Ordnung.
    @Test func heldFavouritesShowOnlyForTheirLoadEpoch() {
        #expect(LoadEpochClaim.current(["a", "b"], loadedFor: 3, now: 3) == ["a", "b"])
        #expect(LoadEpochClaim.current(["a", "b"], loadedFor: 2, now: 3).isEmpty)
        #expect(LoadEpochClaim.current(["a", "b"], loadedFor: nil, now: 3).isEmpty)
    }

    /// B-903: Der Live-Auswahlpfad hält die Ordnung fest, in der die Liste beim Antippen stand —
    /// zusammen mit dem Versatz, aus demselben Grund (B-741).
    @Test func liveSelectionCarriesTheSortOfTheLoadedList() {
        let channel = makeLiveChannel(streamID: "s", name: "Sport 1")
        for order in LiveChannelSortOrder.allCases {
            let auswahl = ChannelGroupScreen.liveSelection(
                channel: channel, windowIndex: 1, channelRawOffsets: [10, 14], liveSort: order
            )
            #expect(auswahl.liveSort == order)
            #expect(auswahl.rawCatalogOffset == 14)
        }
    }

    @Test func aFilteredRowKeepsItsWindowOffsetNotTheFilteredIndex() {
        // tvOS-HD-Filter: die zweite sichtbare HD-Zeile sitzt im Fenster auf Index 2, nicht 0.
        let rawOffsets = [10, 11, 14]
        #expect(LiveZapStartMapping.rawCatalogOffset(windowIndex: 2, in: rawOffsets) == 14)
    }

    @Test func aMissingWindowIndexYieldsNoLiveZapContext() {
        #expect(LiveZapStartMapping.rawCatalogOffset(windowIndex: nil, in: [10, 14]) == nil)
        #expect(
            LiveZapStartMapping.context(
                kind: .live,
                sourceID: sourceID,
                groupTitle: nil,
                rawCatalogOffset: nil,
                totalCount: 2,
                order: .playlist
            ) == nil
        )
    }

    @Test func anIndexOutsideTheLoadedWindowYieldsNoOffset() {
        #expect(LiveZapStartMapping.rawCatalogOffset(windowIndex: 5, in: [10, 14]) == nil)
    }

    @Test func aNonLiveKindYieldsNoLiveZapContext() {
        #expect(
            LiveZapStartMapping.context(
                kind: .vod,
                sourceID: sourceID,
                groupTitle: "Filme",
                rawCatalogOffset: 14,
                totalCount: 10,
                order: .playlist
            ) == nil
        )
    }

    @Test func duplicateChannelsKeepDistinctPlaybackIdentities() {
        let channel = makeLiveChannel(streamID: "duplicate-stream", name: "Sport 1")
        let first = ChannelPlaybackSelection(channel: channel, rawCatalogOffset: 10)
        let second = ChannelPlaybackSelection(channel: channel, rawCatalogOffset: 14)
        #expect(first.id != second.id)
    }

    // MARK: - Der Live-Auswahlpfad (B-787 PR 2)

    /// Der Weg, den eine Live-Zeile nimmt, trägt den rohen Katalog-Index — auch wenn die
    /// sichtbare Liste gefiltert ist und die Fensterposition nicht der Katalogposition entspricht.
    @Test func liveSelectionCarriesTheRawCatalogOffset() {
        let channel = makeLiveChannel(streamID: "hd-2", name: "Sport 1 HD")
        let auswahl = ChannelGroupScreen.liveSelection(
            channel: channel,
            windowIndex: 2,
            channelRawOffsets: [10, 11, 14], liveSort: .playlist
        )
        #expect(auswahl.rawCatalogOffset == 14)
    }

    /// **Das ist die Falle, um die es geht.** Der allgemeine Detail-Router baut seine Auswahl
    /// ohne Katalog-Index (`selectedChannelBinding`s Setter). Wer die Live-Zeile später darauf
    /// zurückdreht, bekommt eine Liste, die den richtigen Sender startet, beim Zappen aber die
    /// falschen Nachbarn nimmt — ohne Compiler-Fehler. Dieser Test hält den Unterschied fest.
    @Test func theDetailRouterPathLosesTheOffsetTheLivePathKeeps() {
        let channel = makeLiveChannel(streamID: "hd-2", name: "Sport 1 HD")
        let ueberDenRouter = ChannelPlaybackSelection(channel: channel, rawCatalogOffset: nil)
        let ueberDenLivePfad = ChannelGroupScreen.liveSelection(
            channel: channel,
            windowIndex: 2,
            channelRawOffsets: [10, 11, 14], liveSort: .playlist
        )

        #expect(ueberDenRouter.rawCatalogOffset == nil)
        #expect(ueberDenLivePfad.rawCatalogOffset == 14)
        #expect(ueberDenRouter.id != ueberDenLivePfad.id)
    }

    /// Zwei Zeilen desselben Streams an verschiedenen Fensterpositionen bleiben unterscheidbar.
    @Test func liveSelectionOfDuplicateRowsKeepsDistinctOffsets() {
        let channel = makeLiveChannel(streamID: "duplicate-stream", name: "Sport 1")
        let ersteZeile = ChannelGroupScreen.liveSelection(
            channel: channel, windowIndex: 0, channelRawOffsets: [10, 14], liveSort: .playlist
        )
        let zweiteZeile = ChannelGroupScreen.liveSelection(
            channel: channel, windowIndex: 1, channelRawOffsets: [10, 14], liveSort: .playlist
        )

        #expect(ersteZeile.rawCatalogOffset == 10)
        #expect(zweiteZeile.rawCatalogOffset == 14)
        #expect(ersteZeile.id != zweiteZeile.id)
    }

    // MARK: - Sendernummern (B-893 PR 3)

    /// **Liste und Zappen lesen dieselbe Ordnung — in jeder Sortierung** (B-893 PR 3, B-903).
    /// Liste (`liveChannelPage`) und Zapp-Fenster (`PlayerZapController`) fragen getrennt ab; dieser
    /// Test hält fest, dass beide deckungsgleich bleiben — sonst startete ein Tipp auf Zeile 3 den
    /// falschen Sender oder die Nachbarn wären vertauscht. Die Sendernummern (`tvg-chno`) gelten seit
    /// B-903 nur in der Anbieter-Reihenfolge.
    @MainActor
    @Test(arguments: LiveChannelSortOrder.allCases)
    func zapOrderEqualsListOrderForEveryLiveSort(order: LiveChannelSortOrder) async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let numberedSource = UUID()
        let seed = ModelContext(container)
        let source = Source(kind: .m3uURL, displayName: "Nummern")
        source.id = numberedSource
        seed.insert(source)
        try seed.save()

        func live(_ id: String, _ name: String, _ number: Int?) -> CachedChannelDTO {
            CachedChannelDTO(streamID: id, name: name, groupTitle: "Alle", kind: .live, channelNumber: number)
        }
        let repo = ChannelCacheRepository.make(modelContainer: container)
        try await repo.replaceChannels(sourceID: numberedSource, [
            live("a", "Arte", nil), live("b", "ZDF", 2), live("c", "ARD", 1),
            live("d", "RTL", 2), live("e", "Zeta", nil)
        ])
        let list = try await repo.liveChannelPage(
            sourceID: numberedSource, groupTitle: "Alle", order: order, limit: 50, offset: 0
        ).map(\.streamID)
        let erwartet: [String] = switch order {
        case .playlist: ["c", "d", "b", "a", "e"] // Nummer aufsteigend, gleiche Nummer alphabetisch, dann ohne
        case .nameAsc: ["c", "a", "d", "b", "e"]
        case .nameDesc: ["e", "b", "d", "a", "c"]
        }
        #expect(list == erwartet)

        let zap = PlayerZapController(
            context: LiveZapContext(
                sourceID: numberedSource, groupTitle: "Alle", startIndex: 2, totalCount: list.count, order: order
            ),
            modelContainer: container
        )
        await zap.loadInitialWindowIfNeeded()
        #expect(zap.window?.elements.map(\.streamID) == list)
        #expect(zap.currentChannel?.streamID == list[2])
        #expect(zap.previousChannel?.streamID == list[1])
        #expect(zap.nextChannel?.streamID == list[3])
    }

    // MARK: - Radio (B-893 Teil 3)

    /// **Die Zeile ist vergleichbar und darf das Abzeichen nicht verschlucken** (B-732): Ändert ein
    /// Import das Kennzeichen, muss `ChannelRow` als verändert gelten — sonst bliebe die alte
    /// Zeile ohne (oder mit) Abzeichen stehen. Gleiche Kennzeichen bleiben gleich.
    @MainActor
    @Test func channelRowEqualityFollowsTheRadioFlag() {
        func row(radio: Bool) -> ChannelRow<CachedChannelSnapshot> {
            ChannelRow(
                channel: CachedChannelSnapshot(
                    streamID: "r", name: "Funk", kind: .live, sourceID: sourceID, isRadio: radio
                ),
                nowNextStore: nil
            )
        }
        #expect(row(radio: true) == row(radio: true))
        #expect(row(radio: false) == row(radio: false))
        #expect(row(radio: true) != row(radio: false))
    }

    /// Der Zap-Weg baut `currentItem` über `PlayableItem(channelSnapshot:)` neu
    /// (`PlayerZapCoordinator`); das Kennzeichen muss dort aus dem Zapp-Fenster ankommen.
    @MainActor
    @Test func zapWindowCarriesTheRadioFlagIntoThePlayableItem() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let radioSource = UUID()
        let seed = ModelContext(container)
        let source = Source(kind: .m3uURL, displayName: "Funk")
        source.id = radioSource
        seed.insert(source)
        try seed.save()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        try await repo.replaceChannels(sourceID: radioSource, [
            CachedChannelDTO(streamID: "a", name: "Antenne", groupTitle: "Alle", kind: .live, isRadio: true),
            CachedChannelDTO(streamID: "b", name: "Bild", groupTitle: "Alle", kind: .live)
        ])
        let zap = PlayerZapController(
            context: LiveZapContext(
                sourceID: radioSource, groupTitle: "Alle", startIndex: 0, totalCount: 2, order: .playlist
            ),
            modelContainer: container
        )
        await zap.loadInitialWindowIfNeeded()
        let funk = try #require(zap.currentChannel)
        let bild = try #require(zap.nextChannel)
        #expect(PlayableItem(channelSnapshot: funk, title: funk.name).isRadio)
        #expect(!PlayableItem(channelSnapshot: bild, title: bild.name).isRadio)
    }

    private func makeLiveChannel(streamID: String, name: String) -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: streamID,
            name: name,
            kind: .live,
            sourceID: sourceID
        )
    }
}

/// B-893 Teil 3: Lebenszyklus der Radio-Fläche im Überlagerungsbereich des
/// System-Players — am echten `AVPlayerViewController`, durch alle Übergänge.
@MainActor
@Suite struct RadioOverlayLifecycleHostedTests {
    private func hosts(_ controller: AVPlayerViewController) -> [RadioSurfaceHostingController] {
        controller.children.compactMap { $0 as? RadioSurfaceHostingController }
    }

    /// Genau eine Fläche, eingehängt im Überlagerungsbereich, mit dem erwarteten Sendernamen.
    private func expectSingleHost(_ controller: AVPlayerViewController, title: String) throws -> RadioSurfaceHostingController {
        let found = hosts(controller)
        #expect(found.count == 1)
        let host = try #require(found.first)
        #expect(host.parent === controller)
        #expect(host.view.superview === controller.contentOverlayView)
        // Inhalt aus der tatsächlich gehosteten Fläche, nicht aus einem Merker.
        #expect(host.rootView.title == title)
        let attached = controller.contentOverlayView?.subviews.filter { $0 === host.view } ?? []
        #expect(attached.count == 1)
        return host
    }

    private func expectNoHost(_ controller: AVPlayerViewController) {
        #expect(hosts(controller).isEmpty)
        #expect(controller.contentOverlayView?.subviews.isEmpty ?? true)
    }

    private func sync(_ controller: AVPlayerViewController, radio: Bool, title: String) {
        AVPlayerViewControllerRepresentable.syncRadioSurface(
            isRadio: radio, title: title, logoURL: nil, on: controller
        )
    }

    @Test func uebergaengeBildRadioRadioBildRadio() throws {
        let controller = AVPlayerViewController()
        controller.loadViewIfNeeded()
        _ = try #require(controller.contentOverlayView)

        // Bild → keine Fläche.
        sync(controller, radio: false, title: "Fernsehen")
        expectNoHost(controller)

        // Bild → Radio A.
        sync(controller, radio: true, title: "Radio A")
        let first = try expectSingleHost(controller, title: "Radio A")

        // Wiederholtes Update desselben Senders: dieselbe Fläche, kein zweites Einhängen.
        sync(controller, radio: true, title: "Radio A")
        #expect(try expectSingleHost(controller, title: "Radio A") === first)

        // Radio A → Radio B: dieselbe Fläche, neuer Inhalt.
        sync(controller, radio: true, title: "Radio B")
        #expect(try expectSingleHost(controller, title: "Radio B") === first)

        // Radio → Bild: Fläche vollständig entfernt.
        sync(controller, radio: false, title: "Fernsehen")
        expectNoHost(controller)
        #expect(first.parent == nil)
        #expect(first.view.superview == nil)

        // Bild → Radio erneut auf demselben Controller.
        sync(controller, radio: true, title: "Radio C")
        _ = try expectSingleHost(controller, title: "Radio C")
    }

    /// Wiederverwendeter Controller, dessen Fläche aus dem Überlagerungsbereich gefallen ist
    /// (etwa nach Bild-im-Bild): Der Abgleich hängt genau eine neue Fläche ein und räumt die alte ab.
    @Test func wiederverwendeterControllerHaengtGenauEineFlaecheEin() throws {
        let controller = AVPlayerViewController()
        controller.loadViewIfNeeded()
        sync(controller, radio: true, title: "Radio A")
        let stale = try expectSingleHost(controller, title: "Radio A")
        stale.view.removeFromSuperview()

        sync(controller, radio: true, title: "Radio A")
        let fresh = try expectSingleHost(controller, title: "Radio A")
        #expect(fresh !== stale)
        #expect(stale.parent == nil)
    }
}

/// B-913: Nach einem Senderwechsel darf nie das Logo des vorigen Senders stehen
/// bleiben. `ChannelLogoView` hält das geladene Bild im eigenen Zustand; erst `keyed()`
/// (`.id(url)`) setzt ihn bei neuer Adresse zurück. Geprüft wird das gerenderte Bild, nicht das
/// Vorhandensein des Modifikators: ein rotes Testlogo von der Platte, dann derselbe Platz mit
/// anderer Adresse.
@MainActor
@Suite struct ChannelLogoSwitchHostedTests {
    @Observable final class Probe {
        var url: String?
        var name: String
        init(url: String?, name: String) {
            self.url = url
            self.name = name
        }
    }

    struct Host: View {
        let probe: Probe
        var body: some View {
            ChannelLogoView(
                urlString: probe.url, name: probe.name,
                slot: LogoFieldMetrics.slot(role: .row, class: .small)
            )
            .keyed()
        }
    }

    @Test func switchingToAChannelWithoutLogoDropsThePreviousLogo() async throws {
        let probe = Probe(url: try Self.writeRedLogo().absoluteString, name: "Rot Eins")
        let window = Self.host(probe)
        #expect(try await Self.waitUntil(window) { Self.redPixels(in: $0) > 200 })

        probe.url = nil
        probe.name = "Blau Zwei"
        #expect(try await Self.waitUntil(window) { Self.redPixels(in: $0) == 0 })
    }

    @Test func switchingToAnUnloadableLogoDropsThePreviousLogo() async throws {
        let probe = Probe(url: try Self.writeRedLogo().absoluteString, name: "Rot Eins")
        let window = Self.host(probe)
        #expect(try await Self.waitUntil(window) { Self.redPixels(in: $0) > 200 })

        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("b913-fehlt-\(UUID().uuidString).png")
        probe.url = missing.absoluteString
        probe.name = "Blau Zwei"
        #expect(try await Self.waitUntil(window) { Self.redPixels(in: $0) == 0 })
    }

    @Test func renamingAChannelWithoutLogoRedrawsTheInitials() async throws {
        let probe = Probe(url: nil, name: "Alpha Beta")
        let window = Self.host(probe)
        try await Task.sleep(for: .milliseconds(200))
        let before = Self.pixels(of: window)

        probe.name = "Xaver Yps"
        #expect(try await Self.waitUntil(window) { Self.pixels(of: $0) != before })
    }

    // MARK: - Helfer

    /// An die Szene der Test-App gebunden — ohne Szene zeichnet `drawHierarchy` kein SwiftUI.
    private static func host(_ probe: Probe) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: 120, height: 90)
        window.rootViewController = UIHostingController(rootView: Host(probe: probe))
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    /// Eindeutige Datei je Test, damit Bildspeicher und Fehlermerker anderer Läufe nicht greifen.
    private static func writeRedLogo() throws -> URL {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 41), format: format).image {
            UIColor.red.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 100, height: 41))
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("b913-rot-\(UUID().uuidString).png")
        try #require(image.pngData()).write(to: url)
        return url
    }

    /// Fragt alle 50 ms neu ab, höchstens 5 s — Laden und Dekodieren laufen asynchron.
    private static func waitUntil(_ window: UIWindow, _ condition: (UIWindow) -> Bool) async throws -> Bool {
        for _ in 0..<100 {
            window.layoutIfNeeded()
            if condition(window) { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private static func pixels(of window: UIWindow) -> [UInt8] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let cgImage = image.cgImage else { return [] }
        let width = cgImage.width, height = cgImage.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        buffer.withUnsafeMutableBytes { raw in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return buffer
    }

    private static func redPixels(in window: UIWindow) -> Int {
        let buffer = pixels(of: window)
        return stride(from: 0, to: buffer.count, by: 4).reduce(0) { count, index in
            let isRed = buffer[index] > 200 && buffer[index + 1] < 60 && buffer[index + 2] < 60
            return count + (isRed ? 1 : 0)
        }
    }
}
