import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-4 (P-Lifecycle, P-Watch): Der Lebenslauf von B über die Rohereignisse des Übersetzers und die Charakterisierung
/// der Übertragungswache beim Abriss (M7).
@Suite("Archiv – Lebenslauf von B über Ereignisse, Abriss der Übertragung")
struct ArchiveStandbyLifecycleEventTests {
    typealias Event = VLC4SignalTranslator.Event

    static let events: [Event] = [
        .nothingSpecial, .opening, .playing, .paused, .stopping, .stopped, .error, .buffering(0.5),
        .trackAdded, .trackRemoved, .trackUpdated, .trackSelected
    ]

    /// Bringt eine frische Lebenslaufkarte in die Phase.
    private func lifecycle(in phase: ArchiveStandbyLifecycle.Phase) -> ArchiveStandbyLifecycle {
        var value = ArchiveStandbyLifecycle()
        switch phase {
        case .preparing: break
        case .ready: value.note(.paused)
        case .failed: value.note(.error)
        }
        return value
    }

    /// Die Tabelle, von Hand aus dem Plan geschrieben (Plan 3.5 Punkt 1): Ereignis × Phase → neue Phase.
    private func expected(_ event: Event, in phase: ArchiveStandbyLifecycle.Phase) -> ArchiveStandbyLifecycle.Phase {
        switch (phase, event) {
        case (.failed, _): .failed
        case (.preparing, .paused): .ready
        case (.preparing, .stopping), (.preparing, .stopped), (.preparing, .error): .failed
        case (.preparing, _): .preparing
        case (.ready, .playing), (.ready, .stopping), (.ready, .stopped), (.ready, .error): .failed
        case (.ready, _): .ready
        }
    }

    @Test("Tabelle: alle zwölf Ereignisse in allen drei Phasen")
    func fullTable() {
        for phase in [ArchiveStandbyLifecycle.Phase.preparing, .ready, .failed] {
            for event in Self.events {
                var value = lifecycle(in: phase)
                let changed = value.note(event: event)
                let target = expected(event, in: phase)
                #expect(value.phase == target, "\(phase) + \(event)")
                #expect(changed == (target != phase), "\(phase) + \(event): Meldung der Änderung")
            }
        }
    }

    @Test("Kein Zustand von B: Spuren, Puffer und „nichts Besonderes“ ändern nichts")
    func nonStatesChangeNothing() {
        for event: Event in [.nothingSpecial, .buffering(0), .buffering(1), .trackAdded, .trackRemoved, .trackUpdated, .trackSelected] {
            #expect(ArchiveStandbyLifecycle.rawState(for: event) == nil, "\(event)")
        }
    }

    @Test("Bs Stopping und Stopped zählen beide als gestoppt")
    func stoppingAndStoppedAreBothStopped() {
        #expect(ArchiveStandbyLifecycle.rawState(for: .stopping) == .stopped)
        #expect(ArchiveStandbyLifecycle.rawState(for: .stopped) == .stopped)
    }

    @Test("Die Abbildung der Ereignisse stimmt mit der alten Engine-Abbildung überein (kein Verhalten verloren)")
    func mappingMatchesTheFormerEngineTable() {
        let former: [(Event, ArchiveSeamlessSwitch.RawState?)] = [
            (.opening, .opening), (.playing, .playing), (.paused, .paused), (.stopping, .stopped), (.stopped, .stopped),
            (.error, .error), (.nothingSpecial, nil), (.buffering(0.3), nil), (.trackAdded, nil), (.trackRemoved, nil),
            (.trackUpdated, nil), (.trackSelected, nil)
        ]
        for (event, raw) in former { #expect(ArchiveStandbyLifecycle.rawState(for: event) == raw, "\(event)") }
    }

    // MARK: - P-Watch: Abriss (M7)

    /// Beim Abriss (RST/FIN ohne `Error`) kommt „end of stream“ wie beim echten Ende; die Zähler verhalten sich gleich.
    /// Die Wache kann beides **nicht** unterscheiden (M7) — das Urteil über das Ende liegt bei der Sitzung (A6).
    @Test("M7: Die Abriss-Folge erfüllt die Dreifachbedingung wie das echte Ende (Charakterisierung)")
    func abortedTransferSatisfiesTheTripleCondition() {
        func complete(remainingAtMessage: TimeInterval) -> Bool {
            var watch = ArchiveTransferWatch()
            var uptime: TimeInterval = 0
            var remaining = remainingAtMessage
            let read: UInt32 = 1_000
            var demux: UInt32 = 5_000
            var result = false
            for _ in 0..<5 {
                uptime += 1
                remaining -= 1
                demux &+= 100
                result = watch.observe(
                    .init(
                        remaining: remaining, hasEndOfStreamMessage: true, readBytes: read, demuxReadBytes: demux,
                        isPlaying: true, hasPendingSeek: false, secondsSinceLastSeek: nil
                    ),
                    nowUptime: uptime
                )
            }
            return result
        }
        // Echtes Ende: etwa 30 s vor dem Abschnittsende. Abriss: an irgendeiner Stelle im Fenster, hier 39 s.
        #expect(complete(remainingAtMessage: 30))
        #expect(complete(remainingAtMessage: 39), "ein Abriss weit vor dem Ende ist von außen nicht zu unterscheiden")
    }

    @Test("M7: Außerhalb des Fensters (mehr als 40 s oder weniger als 6 s Restzeit) gibt es keine Freigabe, auch nicht beim Abriss")
    func abortOutsideTheWindowIsNotComplete() {
        for remaining: TimeInterval in [200, 45, 5] {
            var watch = ArchiveTransferWatch()
            var result = false
            var uptime: TimeInterval = 0
            var demux: UInt32 = 0
            for _ in 0..<5 {
                uptime += 1
                demux &+= 100
                result = watch.observe(
                    .init(
                        remaining: remaining, hasEndOfStreamMessage: true, readBytes: 1_000, demuxReadBytes: demux,
                        isPlaying: true, hasPendingSeek: false, secondsSinceLastSeek: nil
                    ),
                    nowUptime: uptime
                )
            }
            #expect(!result, "\(remaining) s")
        }
    }
}
