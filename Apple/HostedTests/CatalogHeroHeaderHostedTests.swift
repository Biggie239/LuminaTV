import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-5-1 (Plan §30.b Grundsatz 7): die **Verdrahtung im echten Kopf** (`CatalogHeroHeader`): Der
/// Auslöser der Titel-Listen steht im Aufgabenschlüssel, und ein Aufbau, der unter einem anderen Auslöser begann, wird nicht
/// übernommen. Der Test hostet den Kopf, hält den ersten Scan des Stores an, ändert genau **einen** Bestandteil des Auslösers
/// und erwartet zwei Quittungen der Prüfnaht (`CatalogHeroProbe`): erst „verworfen“, dann „übernommen“. Ohne den Auslöser im
/// Schlüssel gäbe es keinen zweiten Lauf. Quittungen statt Wartezeiten; alle Fixtures erfunden.
@MainActor
@Suite(.serialized) struct CatalogHeroHeaderHostedTests {
    private let bed = HeroStoreBed()

    @MainActor
    final class Rig {
        let sourceID = UUID()
        let container: ModelContainer
        let parental: ParentalControlModel
        let store: CatalogHeroStore
        let scans = ScanCounter()
        private(set) var finished: [Bool] = []
        private let events: AsyncStream<Void>
        private let continuation: AsyncStream<Void>.Continuation
        private var window: UIWindow?
        private var braked = false
        private var brake: Task<Void, Never>?
        private var gateBefore: Bool?
        private var switchBefore: Bool?

        init(bed: HeroStoreBed) async throws {
            container = try bed.makeContainer()
            try bed.insertSource(container, id: sourceID)
            parental = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
            )
            await parental.load()
            gateBefore = UserDefaults.standard.object(forKey: TitleGroupingReadGate.debugKey) as? Bool
            switchBefore = UserDefaults.standard.object(forKey: TitleGroupingUserSetting.key) as? Bool
            TitleGroupingReadGate.setDebugOverride(true)
            TitleGroupingUserSetting.reset()
            (events, continuation) = AsyncStream.makeStream(of: Void.self)
            let scans = scans
            store = bed.makeStore(container, readStored: { _, _, _ in nil }, readRecentAdditions: { _, _ in
                await scans.enter()
                return RecentAdditionsRead(additions: .movies([]), generation: nil)
            })
            CatalogHeroProbe.onFinished[sourceID] = { [self] adopted in
                finished.append(adopted)
                continuation.yield()
            }
            brake = Task { [self] in
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled else { return }
                Issue.record("Notbremse: ein Warten des Tests wurde nie bedient")
                braked = true
                scans.release()
                continuation.yield()
            }
            let root = CatalogHeroHeader(
                kind: .vod, sourceID: sourceID, source: nil, hiddenGroupKeys: [], startGroupTitles: [], onMoveDown: nil
            )
                .environment(store)
                .environment(AppRouter())
                .environment(parental)
                .environment(SourceSwitchCoordinator.shared)
                .modelContainer(container)
            let host = UIHostingController(rootView: root)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            self.window = window
        }

        /// Wartet, bis der erste Scan angehalten ist, ändert dann `change`, gibt den Scan frei und liefert die Quittungen nach
        /// dem Ende von zwei Aufbauten.
        func finishes(afterChanging change: () async -> Void) async -> [Bool] {
            await scans.waitForEntries(1)
            await change()
            scans.release()
            // Bis ein verworfener **und** ein übernommener Aufbau gemeldet sind (ein Wechsel kann mehrere Zwischenstände haben,
            // z. B. die PIN-Einrichtung; die Reihenfolge der Quittungen ist nicht zugesichert).
            while !(finished.contains(true) && finished.contains(false)), !braked { for await _ in events { break } }
            return finished
        }

        /// Wartet auf `count` Quittungen; ohne sie greift nur die Notbremse des Tests.
        func waitFinished(_ count: Int) async {
            while finished.count < count, !braked { for await _ in events { break } }
        }

        func tearDown() {
            brake?.cancel()
            CatalogHeroProbe.onFinished[sourceID] = nil
            window?.isHidden = true
            window?.rootViewController = nil
            TitleGroupingReadGate.setDebugOverride(gateBefore)
            if let switchBefore { TitleGroupingUserSetting.setEnabled(switchBefore) } else {
                TitleGroupingUserSetting.reset()
            }
        }
    }

    /// Hält **jeden** Scan an, bis der Test freigibt (auch einen Neustart des Aufgabenschlüssels beim Erscheinen); danach
    /// laufen Scans durch.
    @MainActor
    final class ScanCounter {
        private var entries = 0
        private var held: [CheckedContinuation<Void, Never>] = []
        private var entryWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
        private var released = false

        func enter() async {
            entries += 1
            for (count, waiter) in entryWaiters where entries >= count { waiter.resume() }
            entryWaiters.removeAll { entries >= $0.0 }
            guard !released else { return }
            await withCheckedContinuation { held.append($0) }
        }

        func waitForEntries(_ count: Int) async {
            if entries >= count { return }
            await withCheckedContinuation { entryWaiters.append((count, $0)) }
        }

        func release() {
            released = true
            for continuation in held { continuation.resume() }
            held.removeAll()
        }
    }

    /// Jeder Bestandteil des Auslösers verwirft den laufenden Aufbau und startet einen neuen, der übernimmt. Rot, wenn der
    /// Kopf den Auslöser nicht in den Aufgabenschlüssel gibt (kein zweiter Lauf: eine Quittung „verworfen“, nie „übernommen“).
    /// Die Katalog-Generation allein ist nicht beobachtbar: Sie steigt in der App immer zusammen mit dem Katalogzähler
    /// (`noteCatalogStageCommitted`), der Auslöser liest sie nur zusammen mit ihm. Deshalb kein eigener Fall.
    @Test(arguments: ["epoch", "gate", "switch", "lock"])
    func eachComponentOfTheTriggerRestartsTheHeader(component: String) async throws {
        let rig = try await Rig(bed: bed)
        defer { rig.tearDown() }
        let result = await rig.finishes {
            switch component {
            case "epoch": rig.parental.noteCatalogChanged()
            case "gate":
                TitleGroupingReadGate.setDebugOverride(false)
                TitleGroupingReadGate.setDebugOverride(true)
            case "switch": TitleGroupingUserSetting.setEnabled(false)
            default: _ = await rig.parental.setUpPINForVersionTests("1234")
            }
        }
        #expect(result.contains(false) && result.contains(true), "\(component): ein Aufbau verworfen, ein späterer übernommen (\(result))")
    }

    /// Gegenprobe: Ohne Änderung wird der erste Aufbau übernommen (die Prüfnaht meldet „übernommen“).
    @Test func withoutAChangeTheFirstBuildIsAdopted() async throws {
        let rig = try await Rig(bed: bed)
        defer { rig.tearDown() }
        await rig.scans.waitForEntries(1)
        rig.scans.release()
        await rig.waitFinished(1)
        #expect(rig.finished == [true])
    }
}
#endif
