import Foundation
import Testing
@testable import IPTVPlayback

/// B-891 PR 3c: Regeln des Vorausladens als reine Logik — Lebenslauf von B, Mithörer-Signal mit
/// Generation und Sperrfrist (Plan 11.2, 12.1, 12.6) und die verworfene Pausenmeldung bei der Übernahme.
@Suite("Archiv – Vorausladen (Engine-Regeln)")
struct ArchiveStandbyTests {
    // MARK: - Lebenslauf von B

    @Test("B wird mit seiner Pausenmeldung bereit; Öffnen und Puffern ändern nichts")
    func pausedMakesTheStandbyReady() {
        var lifecycle = ArchiveStandbyLifecycle()
        let changed1 = lifecycle.note(.opening)
        #expect(!changed1)
        let changed2 = lifecycle.note(.buffering)
        #expect(!changed2)
        #expect(lifecycle.phase == .preparing)
        let changed3 = lifecycle.note(.paused)
        #expect(changed3)
        #expect(lifecycle.phase == .ready)
        // Weiteres Puffern im pausierten Zustand bleibt „bereit".
        let changed4 = lifecycle.note(.buffering)
        #expect(!changed4)
        let changed5 = lifecycle.note(.paused)
        #expect(!changed5)
        #expect(lifecycle.phase == .ready)
    }

    @Test("B-912: VLCs echte Folge beim pausierten Start macht B bereit, das kurze Spielen vor der Pause zählt nicht")
    func vlcStartPausedSequenceMakesTheStandbyReady() {
        var lifecycle = ArchiveStandbyLifecycle()
        // So meldet VLCKit 3.7.4 B im gehosteten Test (Zustand beim Eingang der Meldung).
        let sequence: [ArchiveSeamlessSwitch.RawState] = [.opening, .buffering, .other, .other, .playing]
        for raw in sequence {
            let changed = lifecycle.note(raw)
            #expect(!changed)
        }
        #expect(lifecycle.phase == .preparing)
        let paused = lifecycle.note(.paused)
        #expect(paused)
        #expect(lifecycle.phase == .ready)
        let filling = lifecycle.note(.buffering)
        #expect(!filling)
        #expect(lifecycle.phase == .ready)
    }

    @Test("Ende, Stopp und Fehler heißen schon in der Vorbereitung gescheitert", arguments: [
        ArchiveSeamlessSwitch.RawState.ended, .stopped, .error
    ])
    func terminalStatesFailWhilePreparing(_ raw: ArchiveSeamlessSwitch.RawState) {
        var preparing = ArchiveStandbyLifecycle()
        let changed6 = preparing.note(raw)
        #expect(changed6)
        #expect(preparing.phase == .failed)
    }

    @Test("Ende, Stopp, Fehler und jedes Spielen nach „bereit“ heißen gescheitert", arguments: [
        ArchiveSeamlessSwitch.RawState.ended, .stopped, .error, .playing
    ])
    func terminalOrAudibleStatesFail(_ raw: ArchiveSeamlessSwitch.RawState) {
        var ready = ArchiveStandbyLifecycle()
        ready.note(.paused)
        let changed7 = ready.note(raw)
        #expect(changed7)
        #expect(ready.phase == .failed)
        // Gescheitert bleibt gescheitert.
        let changed8 = ready.note(.paused)
        #expect(!changed8)
        #expect(ready.phase == .failed)
    }

    // MARK: - Mithörer-Signal

    @Test("Nur die Objektart „stream“ mit genau „end of stream“ zählt")
    func onlyTheStreamEndOfStreamMatches() {
        #expect(ArchiveTransferSignal.isEndOfStream(objectType: "stream filter", message: "end of stream"))
        #expect(!ArchiveTransferSignal.isEndOfStream(objectType: "demux", message: "end of stream"))
        #expect(!ArchiveTransferSignal.isEndOfStream(objectType: nil, message: "end of stream"))
        // B-930 D2-2: Der 3.x-Objekttyp „stream“ ist kein Marker mehr (4.x: „stream filter“, D0b Punkt 2).
        #expect(!ArchiveTransferSignal.isEndOfStream(objectType: "stream", message: "end of stream"))
        #expect(!ArchiveTransferSignal.isEndOfStream(objectType: "stream filter", message: "end of stream reached"))
        #expect(!ArchiveTransferSignal.isEndOfStream(objectType: "stream filter", message: "reading at https://u:p@x/1.ts"))
    }

    @Test("Eine Meldung gilt für die Generation beim Eingang; ein Sprung danach entwertet sie")
    func messageIsStampedWithTheGenerationAtReceipt() {
        let signal = ArchiveTransferSignal()
        #expect(!signal.hasEndOfStreamForCurrentGeneration)
        signal.receive(objectType: "stream filter", message: "end of stream", nowUptime: 100)
        #expect(signal.hasEndOfStreamForCurrentGeneration)

        let next = signal.advanceGeneration(nowUptime: 200)
        #expect(next == 1)
        #expect(signal.generation == 1)
        #expect(!signal.hasEndOfStreamForCurrentGeneration)
    }

    @Test("Sperrfrist: in den ersten 3 s nach einem Sprung zählt keine Meldung")
    func lockoutAfterASeek() {
        let signal = ArchiveTransferSignal()
        signal.advanceGeneration(nowUptime: 50)
        signal.receive(objectType: "stream filter", message: "end of stream", nowUptime: 52.9)
        #expect(!signal.hasEndOfStreamForCurrentGeneration)
        signal.receive(objectType: "stream filter", message: "end of stream", nowUptime: 53)
        #expect(signal.hasEndOfStreamForCurrentGeneration)
    }

    @Test("Andere Meldungen setzen nichts, auch nicht zurück")
    func otherMessagesAreIgnored() {
        let signal = ArchiveTransferSignal()
        signal.receive(objectType: "stream filter", message: "end of stream", nowUptime: 10)
        signal.receive(objectType: "demux", message: "discontinuity", nowUptime: 11)
        #expect(signal.hasEndOfStreamForCurrentGeneration)
    }

    @Test("Meldungen von fremden Threads: die Sperre hält, der Zähler bleibt stimmig")
    func concurrentReceiptIsSafe() async {
        let signal = ArchiveTransferSignal()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<200 {
                group.addTask {
                    signal.receive(objectType: index.isMultiple(of: 2) ? "stream filter" : "demux", message: "end of stream", nowUptime: 1)
                }
            }
            group.addTask { signal.advanceGeneration(nowUptime: -10) }
        }
        #expect(signal.generation == 1)
    }

    // MARK: - Übernahme: Bs alte Pausenmeldung

    @Test("Bei der Übernahme gilt Bs Pausenmeldung aus der Vorbereitung bis zum ersten Lebenszeichen nicht")
    func stalePauseIsDroppedOnlyWhenRequested() {
        var takeover = ArchiveSeamlessSwitch(dropsStalePause: true)
        let admission9 = takeover.admit(.paused)
        #expect(admission9 == .drop)
        #expect(takeover.awaitsOpening)
        let admission10 = takeover.admit(.buffering)
        #expect(admission10 == .process)
        let admission11 = takeover.admit(.paused)
        #expect(admission11 == .process)

        var sameInstance = ArchiveSeamlessSwitch()
        let admission12 = sameInstance.admit(.paused)
        #expect(admission12 == .process)
    }
}
