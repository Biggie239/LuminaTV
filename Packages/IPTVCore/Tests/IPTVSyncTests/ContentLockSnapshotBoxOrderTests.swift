#if DEBUG
import Foundation
import Synchronization
import Testing
@testable import IPTVSync

private final class OrderTestFlag: Sendable {
    let value = Mutex(false)
}

/// Das gemeinsame Protokoll der Schritte (Kiste) und Schreibereignisse (Test).
private final class OrderTestLog: Sendable {
    private let events = Mutex<[String]>([])
    func add(_ event: String) { events.withLock { $0.append(event) } }
    var all: [String] { events.withLock { $0 } }
}

private final class OrderTestLatch: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    func open() { semaphore.signal() }
    /// `false`: Frist abgelaufen (Notausgang, kein Beweis).
    func wait() -> Bool { semaphore.wait(timeout: .now() + orderTestTimeout) == .success }
}

/// Der Wächterfaden: Läuft die Frist ab, öffnet er die Haken (damit nichts ewig hängt) und merkt es sich.
private final class OrderTestWatchdog: Sendable {
    private let done = DispatchSemaphore(value: 0)
    private let fired = OrderTestFlag()
    var didFire: Bool { fired.value.withLock { $0 } }

    init(opening latches: [OrderTestLatch]) {
        let done = done
        let fired = fired
        Thread.detachNewThread {
            if done.wait(timeout: .now() + orderTestTimeout) == .timedOut {
                fired.value.withLock { $0 = true }
                latches.forEach { $0.open() }
                // Hängt danach immer noch etwas (etwa ein `store`, das nie zurückkehrt), bricht der Lauf hart ab.
                if done.wait(timeout: .now() + 5) == .timedOut {
                    fatalError("Sperrordnung hängt: store kehrt nicht zurück")
                }
            }
        }
    }

    func disarm() { done.signal() }
}

private func observed(_ box: ContentLockSnapshotBox, log: OrderTestLog, onPending: OrderTestLatch? = nil, onRegistered: OrderTestLatch? = nil) {
    box.installTrace { step in
        switch step {
        case .registered: log.add("registered"); onRegistered?.open()
        case .changePending: log.add("changePending"); onPending?.open()
        case .waitEntered: break
        case .unregistered: log.add("unregistered")
        case .published: log.add("published")
        }
    }
}

/// Führt `work` auf einem eigenen Faden aus und meldet das Ende.
private func onThread(_ work: @escaping @Sendable () -> Void) -> OrderTestLatch {
    let done = OrderTestLatch()
    Thread.detachNewThread {
        work()
        done.open()
    }
    return done
}

/// B-908 P5b-1 (Plan §29.17.2, §29.17.7 SO1 bis SO5): Die Ordnung von Sperrwechsel und Schreiben
/// in der Kiste.
///
/// **`store` gehört dem Hauptakteur** (`@MainActor`): Die Tests rufen es auf dem Hauptakteur und blockieren ihn
/// dabei wie `ParentalControlModel.publishChange`; die angemeldeten Abschnitte laufen auf eigenen Fäden.
///
/// **Ordnung nur über Haken und Protokoll, nie über Wartezeiten.** Die Prüfnaht der Kiste meldet die Schritte
/// innerhalb ihrer Sperre; die Schreiber warten auf Quittungen, nicht auf Zeit. Die Frist (`timeout`) ist nur der
/// Notausgang gegen einen hängenden Lauf, nie der Beweis: Ein Wächterfaden öffnet nach ihr die gehaltenen Haken und
/// meldet das; der Test scheitert dann.
/// Notausgang gegen einen hängenden Lauf (nie der Beweis).
private let orderTestTimeout: TimeInterval = 10

@MainActor
@Suite struct ContentLockSnapshotBoxOrderTests {
    // MARK: - SO1

    @Test func so1GleicherWertZaehltNichtUndWartetNicht() {
        let box = ContentLockSnapshotBox(.off)
        let log = OrderTestLog()
        observed(box, log: log)
        let sectionRegistered = OrderTestLatch()
        let release = OrderTestLatch()
        let watchdog = OrderTestWatchdog(opening: [release])
        let sectionDone = onThread {
            box.performOrderedMutation(at: 0) {
                sectionRegistered.open()
                _ = release.wait()
            }
        }
        #expect(sectionRegistered.wait())
        // Mit angemeldetem Abschnitt: ein gleicher Wert kehrt sofort zurück, ohne Zähler und ohne „steht an“.
        box.store(.off)
        let returnedBeforeWatchdog = !watchdog.didFire
        release.open()
        #expect(sectionDone.wait())
        watchdog.disarm()
        #expect(returnedBeforeWatchdog, "ein gleicher Wert wartet nicht auf den angemeldeten Abschnitt")
        #expect(box.reading == .init(snapshot: .off, revision: 0), "ein gleicher Wert zählt nicht")
        #expect(!log.all.contains("changePending") && !log.all.contains("published"))
    }

    // MARK: - SO2

    @Test func so2AdurchBdurchAZaehltZweimal() {
        let box = ContentLockSnapshotBox(.off)
        box.store(.lockEverything)
        #expect(box.reading == .init(snapshot: .lockEverything, revision: 1))
        box.store(.off)
        #expect(box.reading == .init(snapshot: .off, revision: 2), "dieselbe Rückkehr zum alten Wert ist ein neuer Zähler")
    }

    // MARK: - SO3

    @Test func so3AnmeldungMitAltemZaehlerWirdAbgelehnt() {
        let box = ContentLockSnapshotBox(.off)
        let stale = box.reading.revision
        box.store(.lockEverything)
        let ran = Mutex(false)
        let admitted = box.performOrderedMutation(at: stale) { ran.withLock { $0 = true } }
        #expect(!admitted)
        #expect(!ran.withLock { $0 }, "der Rumpf eines abgelehnten Abschnitts läuft nicht")
        let current = box.reading.revision
        #expect(box.performOrderedMutation(at: current) { ran.withLock { $0 = true } })
        #expect(ran.withLock { $0 })
    }

    // MARK: - SO4

    @Test func so4AnmeldungBeiAnstehendemWechselWirdAbgelehnt() {
        let box = ContentLockSnapshotBox(.off)
        let log = OrderTestLog()
        let pending = OrderTestLatch()
        let sectionRegistered = OrderTestLatch()
        observed(box, log: log, onPending: pending, onRegistered: sectionRegistered)
        let lateDone = OrderTestLatch()
        let lateAdmitted = Mutex(true)
        let lateRan = Mutex(false)
        let readingAtLateAttempt = Mutex<ContentLockSnapshotBox.Reading?>(nil)
        let watchdog = OrderTestWatchdog(opening: [pending, lateDone])
        // Der späte Schreiber versucht die Anmeldung erst, wenn der Wechsel ansteht (Quittung der Kiste).
        _ = onThread {
            _ = pending.wait()
            readingAtLateAttempt.withLock { $0 = box.reading }
            let admitted = box.performOrderedMutation(at: 0) { lateRan.withLock { $0 = true } }
            lateAdmitted.withLock { $0 = admitted }
            lateDone.open()
        }
        let sectionDone = onThread {
            box.performOrderedMutation(at: 0) {
                _ = lateDone.wait()
            }
        }
        #expect(sectionRegistered.wait())
        box.store(.lockEverything)
        #expect(sectionDone.wait())
        watchdog.disarm()
        #expect(!watchdog.didFire)
        // Zähler und Wert sind beim Versuch noch die alten — nur „steht an“ kann diese Anmeldung ablehnen.
        #expect(readingAtLateAttempt.withLock { $0 } == .init(snapshot: .off, revision: 0))
        #expect(!lateAdmitted.withLock { $0 }, "bei anstehendem Wechsel nimmt die Kiste keinen neuen Abschnitt an")
        #expect(!lateRan.withLock { $0 })
        #expect(box.reading == .init(snapshot: .lockEverything, revision: 1))
    }

    // MARK: - SO5

    @Test func so5StoreKehrtErstNachDerAbmeldungZurueck() {
        let box = ContentLockSnapshotBox(.off)
        let log = OrderTestLog()
        let pending = OrderTestLatch()
        let sectionRegistered = OrderTestLatch()
        observed(box, log: log, onPending: pending, onRegistered: sectionRegistered)
        let readerSawOldWhilePending = Mutex(false)
        let watchdog = OrderTestWatchdog(opening: [pending])
        let sectionDone = onThread {
            box.performOrderedMutation(at: 0) {
                // Quittung: erst wenn der Wechsel ansteht, wird „gespeichert“.
                _ = pending.wait()
                // Leser warten nie und sehen noch den alten Stand.
                readerSawOldWhilePending.withLock { $0 = box.reading == .init(snapshot: .off, revision: 0) }
                log.add("saved")
            }
        }
        #expect(sectionRegistered.wait())
        box.store(.lockEverything)
        #expect(sectionDone.wait())
        watchdog.disarm()
        #expect(log.all == ["registered", "changePending", "saved", "unregistered", "published"],
                "Reihenfolge: angemeldet, Wechsel steht an, gespeichert, abgemeldet, veröffentlicht — \(log.all)")
        #expect(readerSawOldWhilePending.withLock { $0 }, "während des Wartens liefert die Kiste den alten Stand")
        #expect(box.reading == .init(snapshot: .lockEverything, revision: 1))
    }

    // MARK: - SO7 (genau ein Veröffentlicher)

    @Test func so7ZweiWechselMitAbschnittDazwischenUndGleicherWertZweimal() {
        let box = ContentLockSnapshotBox(.off)
        let log = OrderTestLog()
        let pending = OrderTestLatch()
        let sectionRegistered = OrderTestLatch()
        observed(box, log: log)
        // Wechsel B ohne Abschnitt: sofort veröffentlicht; B, B zählt genau einmal.
        box.store(.lockEverything)
        box.store(.lockEverything)
        #expect(box.reading == .init(snapshot: .lockEverything, revision: 1), "B, B zählt genau einmal")
        let revisionAfterB = box.reading.revision
        // Die Quittungen gelten erst ab hier (sonst löste schon der Wechsel B den Haken aus).
        observed(box, log: log, onPending: pending, onRegistered: sectionRegistered)
        let watchdog = OrderTestWatchdog(opening: [pending])
        // Ein Abschnitt, der NACH B und VOR C angemeldet ist, hält die Veröffentlichung von C zurück.
        let sectionDone = onThread {
            box.performOrderedMutation(at: revisionAfterB) {
                _ = pending.wait()
                log.add("saved")
            }
        }
        #expect(sectionRegistered.wait())
        box.store(.unlocked)
        #expect(sectionDone.wait())
        watchdog.disarm()
        #expect(!watchdog.didFire)
        #expect(log.all == ["changePending", "published", "registered", "changePending", "saved", "unregistered", "published"],
                "B sofort, C erst nach der Abmeldung des Abschnitts — \(log.all)")
        #expect(box.reading == .init(snapshot: .unlocked, revision: 2))
        box.store(.unlocked)
        #expect(box.reading.revision == 2, "C, C zählt nicht erneut")
    }

    // MARK: - SO8 (store aus einem angemeldeten Rumpf)

    @Test func so8StoreAusAngemeldetemRumpfBrichtAbStattZuWartenOderZuVeroeffentlichen() {
        let box = ContentLockSnapshotBox(.off)
        let handled = Mutex(0)
        box.installNestedStoreHandler { handled.withLock { $0 += 1 } }
        // Wächter außerhalb: Würde `store` auf den eigenen Abschnitt warten, bräche er den Prozess hart ab.
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            if done.wait(timeout: .now() + orderTestTimeout) == .timedOut {
                fatalError("so8: store aus einem angemeldeten Rumpf wartet auf sich selbst")
            }
        }
        let admitted = box.performOrderedMutation(at: 0) {
            box.store(.lockEverything)
        }
        done.signal()
        #expect(admitted)
        #expect(handled.withLock { $0 } == 1, "der verbotene Aufruf wird gemeldet (ohne Prüfnaht: fatalError)")
        // Fail-closed: Am laufenden Abschnitt vorbei wird nichts veröffentlicht.
        #expect(box.reading == .init(snapshot: .off, revision: 0))
    }

    // MARK: - SO9 / SO10 (Wurf und Verschachtelung)

    private struct Boom: Error {}

    @Test func so9VerschachtelterRumpfWirftBeideAbmeldungenVorDerVeroeffentlichung() {
        let box = ContentLockSnapshotBox(.off)
        let log = OrderTestLog()
        let pending = OrderTestLatch()
        let innerFinished = OrderTestLatch()
        observed(box, log: log, onPending: pending)
        let outerThrew = Mutex(false)
        let watchdog = OrderTestWatchdog(opening: [pending, innerFinished])
        let sectionDone = onThread {
            do {
                try box.performOrderedMutation(at: 0) {
                    // Der innere Abschnitt wirft; der Wurf läuft durch `performOrderedMutation` nach außen.
                    do {
                        try box.performOrderedMutation(at: 0) { throw Boom() }
                    } catch {
                        log.add("innerThrew")
                    }
                    innerFinished.open()
                    _ = pending.wait()
                    log.add("saved")
                    throw Boom() // auch der äußere wirft
                }
            } catch {
                outerThrew.withLock { $0 = true }
            }
        }
        // Erst wenn der innere Abschnitt wieder abgemeldet ist, steht der Wechsel an.
        #expect(innerFinished.wait())
        box.store(.lockEverything)
        #expect(sectionDone.wait())
        watchdog.disarm()
        #expect(outerThrew.withLock { $0 }, "der Wurf des äußeren Rumpfs läuft nach außen")
        #expect(log.all == ["registered", "registered", "unregistered", "innerThrew", "changePending", "saved",
                            "unregistered", "published"],
                "beide Abmeldungen quittiert, Veröffentlichung erst nach der äußeren Abmeldung — \(log.all)")
        #expect(box.reading == .init(snapshot: .lockEverything, revision: 1))
    }

    @Test func so10VerschachtelteAnmeldungNachStehtAnWirdAbgelehnt() {
        let box = ContentLockSnapshotBox(.off)
        let log = OrderTestLog()
        let pending = OrderTestLatch()
        let sectionRegistered = OrderTestLatch()
        observed(box, log: log, onPending: pending, onRegistered: sectionRegistered)
        let innerAdmitted = Mutex(true)
        let innerRan = Mutex(false)
        let watchdog = OrderTestWatchdog(opening: [pending])
        let sectionDone = onThread {
            box.performOrderedMutation(at: 0) {
                _ = pending.wait()
                // Der Wechsel steht an: auch ein verschachtelter Abschnitt desselben Fadens wird abgelehnt.
                let admitted = box.performOrderedMutation(at: 0) { innerRan.withLock { $0 = true } }
                innerAdmitted.withLock { $0 = admitted }
            }
        }
        #expect(sectionRegistered.wait())
        box.store(.lockEverything)
        #expect(sectionDone.wait())
        watchdog.disarm()
        #expect(!innerAdmitted.withLock { $0 })
        #expect(!innerRan.withLock { $0 })
        #expect(log.all == ["registered", "changePending", "unregistered", "published"], "\(log.all)")
    }
}
#endif
