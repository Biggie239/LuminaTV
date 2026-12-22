import Testing
import UIKit

/// Baut ein gehostetes Prüffenster ab, ohne dass ein späterer Lauf der Hauptschleife auf einen
/// freigegebenen `ModelContainer` trifft.
///
/// **Das Problem.** Ein Test, der ein Fenster mit eigenem In-Memory-`ModelContainer` baut und nur
/// `window.isHidden = true` setzt, gibt Fenster und Container frei, während SwiftUI noch eine
/// Aktualisierung offen hat. Die nächste Drehung der Hauptschleife zieht dann eine `@Query` nach,
/// deren Container fehlt, und SwiftData bricht ab (`EXC_BREAKPOINT`) — meist erst im darauffolgenden
/// Test, weshalb der Absturz dort gemeldet wird (Beleg: B-908 P6, Suite-Folge
/// `ParentalContentGate…` bis `PlaybackMemo`, rund 10–15 % der Läufe).
///
/// **Die Abhilfe.** Fenster verstecken, Wurzel-Controller lösen und den Container (samt allem
/// übrigen, was die Ansicht liest) erst loslassen, nachdem der Hosting-Baum tatsächlich weg ist
/// und die Schleife danach noch einige Male durchgelaufen ist. Das Warten auf den Abbau hängt am
/// Ereignis (Baum abgebaut); die vier Nachlauf-Drehungen danach sind dagegen eine feste Dauer (rund
/// 20 ms), eine durch den Beleg gestützte Heuristik und kein Ereignis. Wird die Obergrenze erreicht,
/// meldet der Helfer ein Test-Issue; bei abgebrochener Aufgabe meldet er nichts. In beiden Fällen
/// liefert er `false` und hält den Container bis zum Prozessende fest.
@MainActor
enum HostedWindowTeardown {
    /// Kleinste Schleifendrehung: Schläft kurz, damit die Hauptschleife wirklich einmal läuft
    /// (ein bloßes `Task.yield()` dreht sie nicht).
    private static let turn: Duration = .milliseconds(5)
    /// Drehungen nach dem Abbau, in denen SwiftUI eine zuvor angestoßene Aktualisierung abarbeitet.
    private static let drainTurns = 4
    /// Obergrenze für das Warten auf den Abbau (rund eine halbe Sekunde), damit ein klemmender
    /// Baum den Test nicht aufhält, sondern nur dessen Ende.
    private static let maxTurns = 100

    /// Container, die nicht sauber abgebaut werden konnten (Obergrenze erreicht, Aufgabe abgebrochen,
    /// Test vorzeitig beendet): Sie werden bis zum Prozessende gehalten, statt freigegeben zu werden,
    /// weil genau die Freigabe den Absturz auslöst. Ein Mehrverbrauch an Speicher in einem ohnehin
    /// roten Lauf ist der kleinere Preis.
    private static var parked: [AnyObject] = []

    /// - Parameters:
    ///   - window: das Prüffenster.
    ///   - retained: alles, was die Ansicht beim Abbau noch lesen darf (typisch der `ModelContainer`);
    ///     wird erst nach dem Abbau freigegeben.
    /// - Returns: `true`, wenn der Hosting-Baum innerhalb der Obergrenze abgebaut war und jeder zuvor
    ///   präsentierte Controller weg oder abgehängt ist (keine Präsentation, kein Fenster). Bei
    ///   erreichter Obergrenze meldet der Helfer ein Test-Issue, bei abgebrochener Aufgabe nicht; in
    ///   beiden Fällen `false`, das Fenster ist versteckt, und Fenster samt `retained` werden bis zum
    ///   Prozessende gehalten. Bricht die Aufgabe schon in der Modalphase ab, bleibt die Wurzel verbunden.
    @discardableResult
    static func close(
        _ window: UIWindow, retaining retained: [AnyObject],
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        // Ein noch präsentierter Controller (nativer Dialog, Cover, Sheet) hält den Hosting-Baum:
        // Er zerfällt erst nach seinem eigenen Schließen, im belegten Fall (ein offener
        // `confirmationDialog`) erst nach 75 bis über 100 Drehungen. Deshalb zuerst ohne Animation
        // schließen und darauf warten. Ein von SwiftUI präsentierter Dialog lässt sich so nicht
        // immer schließen (seine Bindung bleibt gesetzt, belegt im Lauf zu PR #958); dann
        // geht der Abbau mit gelöster Wurzel weiter, und der Container wird erst frei, wenn auch
        // jeder zuvor präsentierte Controller nachweislich weg oder abgehängt ist. Nur abgehängt
        // reicht: Ein geschlossener Dialog darf weiterleben (belegt: `w4…` hält seinen
        // `PlatformAlertController` über zehn Sekunden), ohne Fenster liest er nichts mehr.
        // Die beobachtete Kette wächst über den ganzen Abbau: Ein während des Wartens neu
        // präsentierter Controller zählt genauso wie der erste.
        let watch = PresentedWatch()
        watch.collect(from: window.rootViewController)
        if await dismissPresented(of: window, into: watch) == .cancelled { return abandon(window, retained) }
        watch.collect(from: window.rootViewController)
        weak var controller = window.rootViewController
        weak var loadedView = window.rootViewController?.viewIfLoaded
        window.isHidden = true
        window.rootViewController = nil
        var waited = 0
        while controller != nil || loadedView != nil || watch.anyAttached, waited < maxTurns {
            guard await turnOrCancel() else { return abandon(window, retained) }
            watch.collect(from: controller)
            waited += 1
        }
        guard controller == nil, loadedView == nil else {
            Issue.record(
                "Der Hosting-Baum war nach \(maxTurns) Drehungen nicht abgebaut: ein Halter hält Controller oder View.",
                sourceLocation: sourceLocation
            )
            return abandon(window, retained)
        }
        for _ in 0..<drainTurns {
            guard await turnOrCancel() else { return abandon(window, retained) }
        }
        // An der Erfolgsstelle erneut: Hängt noch ein präsentierter Controller an einer Präsentation
        // oder einem Fenster, bleibt der Container gehalten.
        guard !watch.anyAttached else {
            Issue.record(
                "Ein präsentierter Controller hing nach \(maxTurns) Drehungen noch an einer Präsentation oder einem Fenster.",
                sourceLocation: sourceLocation
            )
            return abandon(window, retained)
        }
        withExtendedLifetime(retained) {}
        return true
    }

    /// Synchrone Vorstufe für den Fehlerpfad (`defer`): Steht das Fenster noch (der Test brach vor
    /// `close` ab), wird es versteckt und der Container bis zum Prozessende gehalten. Nach einem
    /// regulären `close` (Wurzel-Controller schon gelöst) tut sie nichts.
    static func abandonIfOpen(_ window: UIWindow, retaining retained: [AnyObject]) {
        guard window.rootViewController != nil else { return }
        abandon(window, retained)
    }

    /// Ausgang der Modalphase vor dem Lösen der Wurzel. `.timedOut` ist kein Fehler: Der Abbau prüft
    /// danach, ob der präsentierte Controller mit der Wurzel verschwindet.
    private enum ModalPhase { case closed, timedOut, cancelled }

    /// Alle während des Abbaus je beobachteten präsentierten Controller, schwach gehalten.
    private struct WeakPresented { weak var value: UIViewController? }

    /// Intern statt privat, damit die Tests des Helfers die Erfassung direkt belegen.
    final class PresentedWatch {
        private var entries: [WeakPresented] = []

        /// Nimmt die Präsentationskette ab `root` auf; schon bekannte Controller zählen einmal.
        func collect(from root: UIViewController?) {
            var next = root?.presentedViewController
            while let current = next {
                if !entries.contains(where: { $0.value === current }) { entries.append(WeakPresented(value: current)) }
                next = current.presentedViewController
            }
        }

        /// Lebt einer noch und hängt an einer Präsentation oder einem Fenster?
        var anyAttached: Bool {
            entries.contains { entry in
                guard let value = entry.value else { return false }
                return value.presentingViewController != nil || value.viewIfLoaded?.window != nil
            }
        }
    }

    /// Schließt alles, was der Wurzel-Controller präsentiert, ohne Animation, und wartet, bis
    /// `presentedViewController` leer ist. Bewusst ohne Abschlussrückruf von `dismiss`: Läuft das
    /// Schließen schon (die App schließt den Dialog selbst), kommt der Rückruf nicht verlässlich,
    /// und ein Warten darauf hing im Probelauf (`a5DeckOhneDieGezeigteFassungSchliesstDenDialog`).
    /// - Returns: `.closed` erst, wenn nachweislich nichts mehr präsentiert ist; `.timedOut`, wenn
    ///   der Controller bis zur Obergrenze stehen bleibt; `.cancelled` bei abgebrochener Aufgabe.
    private static func dismissPresented(of window: UIWindow, into watch: PresentedWatch) async -> ModalPhase {
        guard let root = window.rootViewController, root.presentedViewController != nil else { return .closed }
        root.dismiss(animated: false)
        var waited = 0
        while root.presentedViewController != nil {
            guard waited < maxTurns else { return .timedOut }
            guard await turnOrCancel() else { return .cancelled }
            watch.collect(from: root)
            waited += 1
        }
        return .closed
    }

    /// Eine Schleifendrehung; `false`, wenn die Aufgabe abgebrochen ist (dann dreht `Task.sleep` nicht mehr).
    private static func turnOrCancel() async -> Bool {
        do {
            try await Task.sleep(for: turn)
            return true
        } catch {
            return false
        }
    }

    /// Gemeinsamer Fehlerpfad: versteckt das Fenster und hält es samt `retained` bis zum Prozessende.
    /// Mehrfache Aufrufe für dasselbe Fenster führen die Halter nach Identität zusammen: Nichts wird
    /// doppelt geparkt, ein neu übergebener Halter aber nachgetragen. Das Fenster selbst wird
    /// mitgehalten, damit seine Kennung nicht an ein neues Fenster fällt.
    @discardableResult
    private static func abandon(_ window: UIWindow, _ retained: [AnyObject]) -> Bool {
        window.isHidden = true
        for object in [window as AnyObject] + retained where !parked.contains(where: { $0 === object }) {
            parked.append(object)
        }
        return false
    }

    /// Nur für die Tests des Helfers: gibt ihre absichtlich geparkten Objekte wieder frei.
    static func unparkForTests(_ objects: [AnyObject]) {
        parked.removeAll { parkedObject in objects.contains { $0 === parkedObject } }
    }

    /// Für die Tests des Helfers: Hält der Fehlerpfad dieses Fenster fest?
    static func isAbandoned(_ window: UIWindow) -> Bool { parked.contains { $0 === window } }
}

/// Ein Prüfaufbau, der sein Fenster samt Container hält (`DetailVersionHosted`, `M3UHosted`, `SeriesHosted` …):
/// Das Ende eines Tests ruft `await hosted.close()` statt `window.isHidden = true`.
@MainActor
protocol HostedWindowOwner {
    var window: UIWindow { get }
    /// Alles, was die Ansicht beim Abbau noch lesen darf; wird erst nach dem Abbau freigegeben.
    var retainedUntilTeardown: [AnyObject] { get }
}

extension HostedWindowOwner {
    @discardableResult
    func close(sourceLocation: SourceLocation = #_sourceLocation) async -> Bool {
        await HostedWindowTeardown.close(window, retaining: retainedUntilTeardown, sourceLocation: sourceLocation)
    }

    /// Fehlerpfad: siehe `HostedWindowTeardown.abandonIfOpen`.
    func abandonIfOpen() {
        HostedWindowTeardown.abandonIfOpen(window, retaining: retainedUntilTeardown)
    }
}

/// Belegt die Modalphase des Helfers: Ein Dialog, der nicht schließt und nicht zerfällt, oder ein
/// Abbruch während des Wartens darf den Container nicht freigeben.
@MainActor @Suite(.serialized)
struct HostedWindowTeardownModalPhaseTests {
    /// Wurzel, deren `dismiss` nichts tut: Der präsentierte Controller bleibt über jede Frist stehen.
    private final class StuckRoot: UIViewController {
        /// Erst das Aufräumen am Testende lässt das Schließen wieder zu.
        var allowsDismiss = false
        override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
            guard allowsDismiss else { return }
            super.dismiss(animated: flag, completion: completion)
        }
    }

    /// Räumt das absichtlich festgehaltene Testfenster wieder ab, damit kein offener Dialog in
    /// späteren Suiten weiterlebt (der Fehlerpfad hält es sonst bis zum Prozessende).
    private func cleanUp(_ window: UIWindow, root: StuckRoot, holders: [AnyObject]) async {
        root.allowsDismiss = true
        root.dismiss(animated: false)
        _ = await settled { root.presentedViewController == nil }
        window.rootViewController = nil
        HostedWindowTeardown.unparkForTests([window] + holders)
    }

    private final class Holder {}

    private func openWindowWithStuckDialog() -> (UIWindow, StuckRoot) {
        let root = StuckRoot()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = root
        window.makeKeyAndVisible()
        root.present(UIViewController(), animated: false)
        return (window, root)
    }

    @Test func einDialogUeberDieFristHaeltDenContainer() async throws {
        // Ein präsentierter Controller hält über seine Präsentation die Wurzel fest (gemessen: Wurzel und
        // View überleben den Abbau, solange der Dialog präsentiert bleibt). Der Abbau läuft deshalb in
        // die Frist des Baums und hält den Container.
        let (window, root) = openWindowWithStuckDialog()
        let dialog = try #require(root.presentedViewController)
        weak var weakHolder: Holder?
        var closed = true
        do {
            let holder = Holder()
            weakHolder = holder
            await withKnownIssue("Der Dialog bleibt absichtlich präsentiert") {
                closed = await HostedWindowTeardown.close(window, retaining: [holder])
            }
        }
        #expect(dialog.presentingViewController != nil, "der Dialog ist am Ende noch präsentiert")
        #expect(closed == false)
        #expect(window.isHidden)
        #expect(weakHolder != nil, "Der Container wurde trotz präsentiertem Dialog freigegeben")
        #expect(HostedWindowTeardown.isAbandoned(window))
        await cleanUp(window, root: root, holders: weakHolder.map { [$0] } ?? [])
    }

    /// Die Erfassung nimmt auch einen später präsentierten Controller auf und zählt
    /// einen geschlossenen, aber noch lebenden Controller nicht als Halter.
    @Test func dieErfassungSiehtSpaeterePraesentationenUndLaesstGeschlosseneLos() async throws {
        let root = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let watch = HostedWindowTeardown.PresentedWatch()
        watch.collect(from: root)
        #expect(watch.anyAttached == false, "ohne Präsentation hängt nichts")

        let first = UIViewController()
        root.present(first, animated: false)
        watch.collect(from: root)
        #expect(watch.anyAttached, "der präsentierte Controller hängt")

        root.dismiss(animated: false)
        try #require(await settled { root.presentedViewController == nil && first.presentingViewController == nil })
        #expect(watch.anyAttached == false, "geschlossen, aber lebendig: kein Halter mehr")

        // Ein neuer Dialog während des Wartens: Erst die erneute Erfassung kennt ihn.
        let second = UIViewController()
        root.present(second, animated: false)
        try #require(await settled { root.presentedViewController === second })
        #expect(watch.anyAttached == false, "vor der erneuten Erfassung unbekannt")
        watch.collect(from: root)
        #expect(watch.anyAttached, "nach der erneuten Erfassung erkannt")
        root.dismiss(animated: false)
        _ = await settled { root.presentedViewController == nil }
        withExtendedLifetime((first, second)) {}
    }

    /// Wartet bis zu einer Sekunde, bis UIKit ein Präsentieren oder Schließen abgeschlossen hat.
    private func settled(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @Test func einAbbruchInDerModalphaseHaeltWurzelUndContainerOhneIssue() async throws {
        let (window, root) = openWindowWithStuckDialog()
        try #require(root.presentedViewController != nil)
        weak var weakHolder: Holder?
        let task: Task<Bool, Never>
        do {
            let holder = Holder()
            weakHolder = holder
            task = Task { await HostedWindowTeardown.close(window, retaining: [holder]) }
        }
        task.cancel()
        let closed = await task.value
        #expect(closed == false)
        #expect(window.isHidden)
        #expect(window.rootViewController === root)
        #expect(weakHolder != nil, "Der Container wurde beim Abbruch freigegeben")
        #expect(HostedWindowTeardown.isAbandoned(window))
        await cleanUp(window, root: root, holders: weakHolder.map { [$0] } ?? [])
    }
}
