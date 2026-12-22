import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R10a-3: **Der Quellenname der Senderliste folgt der Sperr-Epoche.**
///
/// Schutzbedingung: Der Name der Quelle (vom Anbieter) steht nur, solange
/// `parentalControl.lockEpoch.permitsData(builtFor: loadedLockEpoch)` gilt. Geprüft werden alle Wege, auf denen er
/// sichtbar werden kann, an der **montierten** `SourceChannelListView` im echten Navigationsstapel:
/// - (a) Titelzeile der gefüllten Liste und (b) Titelzeile des Lade- und Leerzustands: beide melden ihren Text
///   als Debug-Marke (`DesignTextKey`, Weg d);
/// - (c) Navigationsmetadaten: `navigationItem.title` und Leistenposten des Stapels (Leistenname, Zurück-Menü).
///
/// **Übergang:** Die Liste bleibt montiert, die Epoche wechselt auf einen durchsetzenden, unpassenden Stand
/// (Wieder-Sperren), und der **neue Ladevorgang läuft noch**. Er wird deterministisch festgehalten: Ein laufender
/// Import (`ImportFlowController.isPresented`) hält den Ladevorgang der Ansicht an (`guard !importController.isPresented`),
/// die Daten bleiben also für die alte Epoche gebaut, solange der Test es will. Gewartet wird auf Zustände, nicht auf Zeit.
/// Der Gegenfall (Import endet, Epoche wieder passend) und der leere Katalog mit gültiger Epoche belegen **positiv**,
/// dass der Name dort steht (sonst bewiese der Ausschluss nichts).
@Suite @MainActor struct SourceChannelListTitleGateHostedTests {
    typealias Harness = PosterGridMeasureHarness

    private static let sourceName = "Probequelle"

    /// Was der Stapel gerade trägt (Seitenzahl und alle Titel von Seiten und Leistenposten).
    private struct StackReading {
        let pageCount: Int
        let titles: [String]
    }

    @MainActor @Observable final class PathBox { var path: [Int] = [1] }

    private struct StackHost: View {
        @Bindable var box: PathBox
        let screen: AnyView

        var body: some View {
            NavigationStack(path: $box.path) {
                Color.clear
                    .navigationTitle("Einstellungen")
                    .navigationDestination(for: Int.self) { _ in screen }
            }
        }
    }

    private final class Sink {
        let name: String
        /// Die Namen, die Köpfe gerade tragen (Debug-Meldung von `LeinwandPageTitle`).
        var texts: [String: String] = [:]
        var headShowsName: Bool { texts.values.contains(name) }

        init(name: String) { self.name = name }
    }

    private final class Bed {
        let host: UIViewController
        let window: UIWindow
        let model: ParentalControlModel
        let importController: ImportFlowController
        let sink: Sink
        private let defaults: (UserDefaults, String)

        init(
            host: UIViewController, window: UIWindow, model: ParentalControlModel,
            importController: ImportFlowController, sink: Sink, defaults: (UserDefaults, String)
        ) {
            (self.host, self.window, self.model) = (host, window, model)
            (self.importController, self.sink, self.defaults) = (importController, sink, defaults)
        }

        @MainActor func close() {
            window.isHidden = true
            defaults.0.removePersistentDomain(forName: defaults.1)
        }
    }

    private func findNavigationController(in controller: UIViewController) -> UINavigationController? {
        if let nav = controller as? UINavigationController { return nav }
        for child in controller.children {
            if let found = findNavigationController(in: child) { return found }
        }
        return nil
    }

    private func readStack(_ host: UIViewController) -> StackReading? {
        guard let nav = findNavigationController(in: host) else { return nil }
        let pageItems = nav.viewControllers.map(\.navigationItem)
        let barItems = nav.navigationBar.items ?? []
        let items = pageItems + barItems
        let titles = items.flatMap { [$0.title, $0.backButtonTitle] }.compactMap { $0 }
        return StackReading(pageCount: pageItems.count, titles: titles)
    }

    /// Steht eine gefüllte Liste im Baum (Sammlungsansicht mit sichtbaren Zeilen)? Lade- und Leerzustand haben keine.
    private func hasListRows(_ view: UIView) -> Bool {
        if let collection = view as? UICollectionView, !collection.visibleCells.isEmpty { return true }
        if let table = view as? UITableView, !table.visibleCells.isEmpty { return true }
        return view.subviews.contains { hasListRows($0) }
    }

    private func waitUntil(_ host: UIViewController, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<250 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
            if condition() { return true }
        }
        return false
    }

    private func nameInBar(_ host: UIViewController) -> Bool {
        readStack(host)?.titles.contains(Self.sourceName) == true
    }

    /// Prüfstand: Quelle mit Sendern (oder leer), Modell mit Sperre (oder ohne), Senderliste im Stapel montiert.
    private func makeBed(lock: Harness.Lock, emptyCatalog: Bool = false, importRunning: Bool = false) async throws -> Bed {
        let sourceID = UUID()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        try Harness.seed(container, sourceID: sourceID, screen: .live)
        if emptyCatalog {
            let context = container.mainContext
            for channel in try context.fetch(FetchDescriptor<CachedChannel>()) { context.delete(channel) }
            try context.save()
        }
        let model = try await Harness.makeModel(lock, sourceID: sourceID, screen: .live)
        let defaults = try Harness.isolatedDefaults()
        let importController = ImportFlowController()
        importController.isPresented = importRunning
        let sink = Sink(name: Self.sourceName)
        let root = StackHost(
            box: PathBox(),
            screen: AnyView(SourceChannelListView(sourceID: sourceID, sourceName: Self.sourceName))
        )
        .environment(model)
        .environment(importController)
        .environment(ArtworkLoaderProvider(container: container))
        .defaultAppStorage(defaults.defaults)
        .modelContainer(container)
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
            host: host, window: window, model: model, importController: importController, sink: sink,
            defaults: (defaults.defaults, defaults.name)
        )
    }

    /// **Wege (a), (c), (d) im Übergang:** gefüllte Liste montiert → Wieder-Sperren (durchsetzend, unpassend) →
    /// der neue Ladevorgang läuft noch → der Name ist aus Titelzeile, Navigationsmetadaten und Debug-Marke verschwunden;
    /// danach der Gegenfall: Ladevorgang endet, Epoche passt wieder, der Name steht in allen drei.
    @Test func theNameLeavesTitleBarAndMarkWhileTheNewLoadRunsAndReturnsWhenItEnds() async throws {
        let bed = try await makeBed(lock: .relockAfterShown)
        defer { bed.close() }
        let (host, sink) = (bed.host, bed.sink)

        // 1. Gefüllte Liste, offene Sitzung: Name in Kopf und Leiste, Liste mit Zeilen (sonst bewiese der Rest nichts).
        let filled = await waitUntil(host) { hasListRows(host.view) && sink.headShowsName && nameInBar(host) }
        #expect(filled, "gefüllte Liste mit Namen nicht erreicht: \(sink.texts), \(String(describing: readStack(host)))")

        // 2. Ein Import hält den Ladevorgang an; dann sperrt die Sitzung erneut. Die Liste bleibt montiert, die Daten
        //    stammen aus der alten Epoche, der neue Ladevorgang läuft noch (hier: festgehalten).
        bed.importController.isPresented = true
        bed.model.appEnteredBackground()
        let gone = await waitUntil(host) { !sink.headShowsName && !nameInBar(host) && !hasListRows(host.view) }
        #expect(!sink.headShowsName, "Name in der Debug-Marke trotz unpassender Epoche: \(sink.texts)")
        #expect(!nameInBar(host), "Name in Navigationsmetadaten trotz unpassender Epoche: \(String(describing: readStack(host)))")
        #expect(gone, "Zustand „unpassende Epoche, Ladevorgang läuft“ nicht erreicht (Liste noch sichtbar?)")
        #expect(readStack(host)?.pageCount == 2, "Die Senderliste ist nicht mehr montiert")

        // 3. Gegenfall: Der Import endet, die Ansicht lädt unter der neuen Epoche — der Name steht wieder.
        bed.importController.isPresented = false
        let back = await waitUntil(host) { sink.headShowsName && nameInBar(host) }
        #expect(back, "Name nach freigegebener Epoche nicht zurück: \(sink.texts), \(String(describing: readStack(host)))")
    }

    /// **Weg (b), Ladezustand:** Solange noch nichts geladen ist (Import hält den Ladevorgang), trägt der Ladezustand den
    /// Namen bei passender Epoche; wird währenddessen durchsetzend gesperrt, verliert er ihn — in Marke und Leiste.
    @Test func theLoadingStateCarriesTheNameOnlyWhileTheEpochFits() async throws {
        let bed = try await makeBed(lock: .relockAfterShown, importRunning: true)
        defer { bed.close() }
        let (host, sink) = (bed.host, bed.sink)

        let shown = await waitUntil(host) { sink.headShowsName && nameInBar(host) }
        #expect(shown, "Ladezustand mit passender Epoche trägt den Namen nicht: \(sink.texts), \(String(describing: readStack(host)))")
        #expect(!hasListRows(host.view), "Der Ladezustand zeigt schon Listenzeilen")

        bed.model.appEnteredBackground()
        let gone = await waitUntil(host) { !sink.headShowsName && !nameInBar(host) }
        #expect(gone, "Ladezustand trägt den Namen trotz unpassender Epoche: \(sink.texts), \(String(describing: readStack(host)))")
        #expect(readStack(host)?.pageCount == 2, "Die Senderliste ist nicht mehr montiert")

        bed.importController.isPresented = false
        let back = await waitUntil(host) { sink.headShowsName && nameInBar(host) }
        #expect(back, "Name nach freigegebener Epoche nicht zurück: \(sink.texts), \(String(describing: readStack(host)))")
    }

    /// **Weg (b), Leerzustand:** Ein leerer Katalog mit gültiger Epoche (ohne Sperre) zeigt „Keine Kanäle" mit dem Namen
    /// im Kopf und in der Leiste.
    @Test func theEmptyCatalogWithAValidEpochShowsTheName() async throws {
        let bed = try await makeBed(lock: .none, emptyCatalog: true)
        defer { bed.close() }
        let (host, sink) = (bed.host, bed.sink)

        let shown = await waitUntil(host) { sink.headShowsName && nameInBar(host) }
        #expect(shown, "Leerzustand mit gültiger Epoche trägt den Namen nicht: \(sink.texts), \(String(describing: readStack(host)))")
        #expect(!hasListRows(host.view), "Der leere Katalog zeigt Listenzeilen")
    }
}
#endif
