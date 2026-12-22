import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R7c: **Der Gruppenname im echten Navigationsstapel** — Film- und Serien-Raster.
///
/// Der Messtest der Rahmen (`PosterGridTitleHostedTests`) sieht nur den sichtbaren Titel. Der semantische Titel
/// (`navigationTitle`) geht an VoiceOver und an das Rücksprung-Menü; er steht im `UINavigationItem` des Stapels.
/// Dieser Test baut deshalb einen echten `NavigationStack`, schiebt die Rasterseite hinein und liest die Titel aus
/// der Leiste: `viewControllers[…].navigationItem.title` und `navigationBar.items[…].title` (das sind genau die Namen,
/// aus denen System und VoiceOver den Seitennamen und das Zurück-Menü bilden). Kein Debug-Rahmen.
///
/// **Ablauf je Raster (der realistische Fall):** Push auf die entsperrte Rasterseite (Name steht) → zweiter Push, etwa
/// ein Detail; der Name steht jetzt **nachweislich** im Zurück-Titel und im Zurück-Menü des Stapels → erneut gesperrt
/// mit **verzögerter** Prüfantwort, also im Zustand „verdeckt“ (`.covered`) → Antwort „gesperrt“ → zurück. Der Stapel
/// bleibt dabei bestehen (Seitenzahl wird geprüft); solange verdeckt oder gesperrt, steht der Name weder als Seitenname
/// noch im Zurück-Titel oder -Menü. Fehlt der Stapel oder misslingt ein Push, scheitert der Test.
/// Die Prüfantwort kommt über die Testnaht `parentalGateResolveOverride`; in der App gilt immer die echte Prüfung.
///
/// **Der sichtbare Kopf:** Der Inhaltskopf (`LeinwandPageTitle`) meldet in Debug-Builds den
/// Namen, den er bekam (`DesignTextKey`). Der Test belegt damit **positiv**, dass der freigegebene Kopf den Gruppennamen
/// trägt, und schließt ihn beim Verdecken, im Ladezustand (verdeckt, Daten noch nicht freigegeben), im Leerzustand und
/// nach erneutem Sperren aus. **Nicht belegt:** der Bedienungshilfen-Baum selbst (er ist im Test-Host ohne VoiceOver
/// leer) und die tatsächlich gezeichneten Pixel; belegt ist die Zeichenkette, die Kopf und Leiste bekommen. Die
/// VoiceOver-Ansage des Kopfs (Überschrift) bleibt der Geräteabnahme überlassen.
@Suite @MainActor struct PosterGridNavigationTitleHostedTests {
    typealias Harness = PosterGridMeasureHarness

    /// Sammelt die Messmarken (hier: das Sperrpanel).
    final class FrameSink {
        /// Der Gruppenname der Probe (die Ansicht des Prüfstands bekommt ihn vom Aufbau).
        let groupName: String
        var frames: [String: CGRect] = [:]

        init(groupName: String) { self.groupName = groupName }
        /// Die Namen, die Köpfe gerade tragen (Debug-Meldung von `LeinwandPageTitle`).
        var texts: [String: String] = [:]

        /// Der Name im Inhaltskopf; `nil`, wenn kein Kopf einen Namen meldet.
        var head: String? { texts[LeinwandPageTitle.measureID] }
        /// Steht der Gruppenname in irgendeinem gemeldeten Kopf?
        var headShowsGroupName: Bool { texts.values.contains(groupName) }
    }

    /// Die Bausteine des Prüfstands, die der Test steuert oder liest.
    struct Wiring {
        let box: PathBox
        let latch: Harness.VerdictGate
        let sink: FrameSink
    }

    @MainActor @Observable final class PathBox {
        var path: [Int] = [1]
    }

    struct StackHost: View {
        @Bindable var box: PathBox
        let screen: AnyView

        var body: some View {
            NavigationStack(path: $box.path) {
                Color.clear
                    .navigationTitle("Filme")
                    .navigationDestination(for: Int.self) { number in
                        if number == 1 {
                            screen
                        } else {
                            Text(verbatim: "Weiter").navigationTitle(Text(verbatim: "Weiter"))
                        }
                    }
            }
        }
    }

    private func findNavigationController(in controller: UIViewController) -> UINavigationController? {
        if let nav = controller as? UINavigationController { return nav }
        for child in controller.children {
            if let found = findNavigationController(in: child) { return found }
        }
        return nil
    }

    /// Was der Stapel gerade trägt: Zahl der Seiten und alle Titel, aus denen System und VoiceOver den Seitennamen
    /// und das Zurück-Menü bilden (Navigationsnamen der Seiten, Leistenposten, Zurück-Namen, Vorgänger-Titel).
    struct StackReading {
        let pageCount: Int
        let titles: [String]
        /// Nur die Namen, die die Zurück-Taste und ihr Menü zeigen: Titel und Zurück-Name der Vorgänger.
        let backTitles: [String]
    }

    private func readStack(_ host: UIViewController) -> StackReading? {
        guard let nav = findNavigationController(in: host) else { return nil }
        let pageItems = nav.viewControllers.map(\.navigationItem)
        let barItems = nav.navigationBar.items ?? []
        let predecessors = pageItems.dropLast() + barItems.dropLast()
        func names(_ items: [UINavigationItem]) -> [String] {
            items.flatMap { [$0.title, $0.backButtonTitle] }.compactMap { $0 }
        }
        let back = names(Array(predecessors)) + [nav.navigationBar.backItem?.title].compactMap { $0 }
        return StackReading(pageCount: pageItems.count, titles: names(pageItems + barItems), backTitles: back)
    }

    private func waitUntil(_ host: UIViewController, _ condition: () async -> Bool) async -> Bool {
        for _ in 0..<200 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
            if await condition() { return true }
        }
        return false
    }

    /// Der Prüfstand: gehostete Ansicht samt Fenster, Pfad, Prüf-Latch und Jugendschutz-Modell.
    private final class Bed {
        let host: UIViewController
        let window: UIWindow
        let box: PathBox
        let latch: Harness.VerdictGate
        let sink: FrameSink
        let model: ParentalControlModel
        private let defaults: UserDefaults
        private let suiteName: String

        init(
            host: UIViewController, window: UIWindow, state: Wiring,
            model: ParentalControlModel, defaults: (UserDefaults, String)
        ) {
            self.host = host
            self.window = window
            (box, latch, sink) = (state.box, state.latch, state.sink)
            self.model = model
            (self.defaults, self.suiteName) = defaults
        }

        @MainActor func close() {
            window.isHidden = true
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    private func makeBed(_ screen: Harness.Screen, emptyGroup: Bool = false) async throws -> Bed {
        let sourceID = UUID()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try Harness.seed(container, sourceID: sourceID, screen: screen)
        if emptyGroup {
            // Leerzustand: dieselbe Quelle, aber die Gruppe enthält keine Sender mehr.
            let context = container.mainContext
            for channel in try context.fetch(FetchDescriptor<CachedChannel>()) { context.delete(channel) }
            try context.save()
        }
        let model = try await Harness.makeModel(.relockAfterShown, sourceID: sourceID, screen: screen)
        let defaults = try Harness.isolatedDefaults()
        let box = PathBox()
        let latch = Harness.VerdictGate()
        let sink = FrameSink(groupName: Harness.groupTitle)
        let root = StackHost(
            box: box, screen: Harness.screenView(screen, sourceID: sourceID, channelCount: nil)
        )
        .environment(model)
        .environment(ImportFlowController())
        .environment(ArtworkLoaderProvider(container: container))
        .environment(\.parentalGateResolveOverride, ParentalGateResolveOverride { _, _, _ in
            await latch.answer()
        })
        .defaultAppStorage(defaults.defaults)
        .modelContainer(container)
        .coordinateSpace(.named(DesignMeasure.space))
        .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
        .onPreferenceChange(DesignTextKey.self) { sink.texts = $0 }
        let host = UIHostingController(rootView: root)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return Bed(
            host: host, window: window, state: Wiring(box: box, latch: latch, sink: sink), model: model, defaults: (defaults.defaults, defaults.name)
        )
    }

    @Test(arguments: Harness.Screen.allCases)
    func theGroupNameLeavesTheNavigationStackWhileLockedOrCovered(screen: Harness.Screen) async throws {
        let label = screen.rawValue
        let bed = try await makeBed(screen)
        defer { bed.close() }
        let (host, model, box, latch, sink) = (bed.host, bed.model, bed.box, bed.latch, bed.sink)

        // 1. Vor der Sperre: Der Name steht als Seitenname im Stapel (sonst bewiese der Rest nichts).
        let shown = await waitUntil(host) { readStack(host)?.titles.contains(Harness.groupTitle) == true }
        #expect(shown, "\(label): Gruppenname steht vor der Sperre nicht im Navigationsstapel: \(String(describing: readStack(host)))")
        // Positiv: Auch der freigegebene Inhaltskopf trägt den Namen (sonst bewiese der Ausschluss unten nichts).
        let headShown = await waitUntil(host) { sink.head == Harness.groupTitle }
        #expect(headShown, "\(label): Der freigegebene Kopf trägt den Gruppennamen nicht: \(sink.texts)")

        // 2. Zweiter Push von der entsperrten Rasterseite aus (der Fall: Kategorie offen → Detail). Der Stapel hat
        //    dann drei Seiten (Wurzel, Raster, Weiter). Positiv belegt: Der Name steht jetzt tatsächlich im
        //    Zurück-Titel und im Zurück-Menü des Stapels.
        box.path.append(2)
        let pushed = await waitUntil(host) { readStack(host)?.pageCount == 3 }
        #expect(pushed, "\(label): Der zweite Push ist nicht angekommen: \(String(describing: readStack(host)))")
        let withBack = try #require(readStack(host), "\(label): kein Navigationsstapel gefunden")
        #expect(withBack.pageCount == 3, "\(label): erwartet 3 Seiten, gefunden \(withBack.pageCount)")
        #expect(withBack.backTitles.contains(Harness.groupTitle), "\(label): Name fehlt im Zurück-Titel/-Menü (Beleg unvollständig): \(withBack)")

        // 3. Erneut gesperrt, während das Detail oben liegt: Die Rasterseite bleibt im Stapel, ihr Inhalt gilt als
        //    verdeckt (`.covered`). Der Name verlässt den Stapel, auch den Zurück-Titel und das Zurück-Menü.
        model.appEnteredBackground()
        // Auf den Zustand warten (Name aus Titeln und Zurück-Titeln verschwunden), nicht auf eine Zeit.
        _ = await waitUntil(host) {
            readStack(host).map { !$0.titles.contains(Harness.groupTitle) && !$0.backTitles.contains(Harness.groupTitle) } == true
                && !sink.headShowsGroupName
        }
        #expect(!sink.headShowsGroupName, "\(label): verdeckt, Name im Inhaltskopf: \(sink.texts)")
        let covered = try #require(readStack(host), "\(label): verdeckt: kein Navigationsstapel")
        #expect(covered.pageCount == 3, "\(label): verdeckt: Stapel hat \(covered.pageCount) statt 3 Seiten")
        #expect(!covered.titles.contains(Harness.groupTitle), "\(label): verdeckt, Name im Stapel: \(covered)")
        #expect(!covered.backTitles.contains(Harness.groupTitle), "\(label): verdeckt, Name im Zurück-Titel/-Menü: \(covered)")

        // 4. Zurück auf die Rasterseite: Die Prüfung startet, die Antwort ist verzögert (sichtbar verdeckt).
        box.path.removeLast()
        let waiting = await waitUntil(host) { await latch.waiterCount >= 1 }
        #expect(waiting, "\(label): Die Prüfung läuft nach der Rückkehr nicht")
        _ = await waitUntil(host) { readStack(host).map { !$0.titles.contains(Harness.groupTitle) } == true && !sink.headShowsGroupName }
        // Ladezustand: Die Daten sind noch nicht freigegeben, die Ansicht zeigt den Zustand mit dem Kopf — ohne Namen.
        #expect(!sink.headShowsGroupName, "\(label): verdeckt (Rückkehr, Ladezustand), Name im Inhaltskopf: \(sink.texts)")
        let revisited = try #require(readStack(host), "\(label): Rückkehr: kein Navigationsstapel")
        #expect(revisited.pageCount == 2, "\(label): Rückkehr: Stapel hat \(revisited.pageCount) statt 2 Seiten")
        #expect(!revisited.titles.contains(Harness.groupTitle), "\(label): verdeckt (Rückkehr), Name im Stapel: \(revisited)")

        // 5. Antwort „gesperrt“ trifft ein; ein weiterer Push zeigt: auch dann kein Name im Zurück-Titel/-Menü.
        await latch.release()
        // „Gesperrt“ gilt erst, wenn das Sperrpanel der Rasterseite sichtbar steht (die Antwort allein zählt nicht: ein
        // verworfener Rücklauf würde mitzählen). Erst dann folgt der letzte Push.
        let panel = await waitUntil(host) { sink.frames[ParentalGatePanel.measureID] != nil }
        #expect(panel, "\(label): Das Sperrpanel wurde nach der Sperrantwort nie sichtbar")
        box.path.append(2)
        let again = await waitUntil(host) { readStack(host)?.pageCount == 3 }
        #expect(again, "\(label): erneuter Push nicht angekommen: \(String(describing: readStack(host)))")
        let locked = try #require(readStack(host), "\(label): gesperrt: kein Navigationsstapel")
        #expect(locked.pageCount == 3, "\(label): gesperrt: Stapel hat \(locked.pageCount) statt 3 Seiten")
        #expect(!locked.titles.contains(Harness.groupTitle), "\(label): gesperrt, Name im Stapel: \(locked)")
        #expect(!locked.backTitles.contains(Harness.groupTitle), "\(label): gesperrt, Name im Zurück-Titel/-Menü: \(locked)")
        #expect(!sink.headShowsGroupName, "\(label): gesperrt, Name im Inhaltskopf: \(sink.texts)")
    }

    /// **Leerzustand:** Eine Gruppe ohne Sender trägt den Namen im Kopf des Leerzustands, solange sie freigegeben ist, und
    /// verliert ihn beim Verdecken und nach erneutem Sperren — im Kopf wie im Navigationsstapel.
    @Test(arguments: [Harness.Screen.live, .sourceGroup])
    func theEmptyStateKeepsTheNameOutOfTheHeadWhileCoveredOrLocked(screen: Harness.Screen) async throws {
        let label = screen.rawValue
        let bed = try await makeBed(screen, emptyGroup: true)
        defer { bed.close() }
        let (host, model, latch, sink) = (bed.host, bed.model, bed.latch, bed.sink)

        let headShown = await waitUntil(host) { sink.head == Harness.groupTitle }
        #expect(headShown, "\(label): Der Leerzustand trägt den Gruppennamen im Kopf nicht: \(sink.texts)")
        #expect(readStack(host)?.titles.contains(Harness.groupTitle) == true, "\(label): Leistenname fehlt im Leerzustand")

        model.appEnteredBackground()
        _ = await waitUntil(host) { !sink.headShowsGroupName && readStack(host)?.titles.contains(Harness.groupTitle) == false }
        #expect(!sink.headShowsGroupName, "\(label): Leerzustand verdeckt, Name im Kopf: \(sink.texts)")
        #expect(readStack(host)?.titles.contains(Harness.groupTitle) == false, "\(label): Leerzustand verdeckt, Name im Stapel")

        await latch.release()
        let panel = await waitUntil(host) { bed.sink.frames[ParentalGatePanel.measureID] != nil }
        #expect(panel, "\(label): Das Sperrpanel wurde nach der Sperrantwort nie sichtbar")
        #expect(!sink.headShowsGroupName, "\(label): gesperrt, Name im Kopf: \(sink.texts)")
        #expect(readStack(host)?.titles.contains(Harness.groupTitle) == false, "\(label): gesperrt, Name im Stapel")
    }
}
#endif
