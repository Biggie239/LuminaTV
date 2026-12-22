#if DEBUG
import Foundation
import Observation
import Testing
import SwiftUI
import UIKit
import IPTVDesignSystem
import IPTVModels
import IPTVPlayback
@testable import IPTVPlayer_iOS

/// B-898 R9-7 (Plan §6.3): Verdrahtung der Markierung auf der Spulleiste, ohne Engine, Sitzung, Netz und Wartezeit.
/// Geprüft: Regeln der Darstellung (Abdeckung, Live, Dauer), der Umgebungswert erreicht die echte Spulleiste
/// (`PhonePlayerOverlay`, Messnaht `player.segmentMarks`), Live und zeitversetzt zeichnen keine Marken, ein reiner
/// Positionswechsel ändert nichts an der Zeichnung (Fassung 2 F7), die Marken ändern den Rahmen der Spulleiste nicht.
///
/// Nicht hier prüfbar: der eine Modifier an `PlayerScreen` (er braucht die ganze Wiedergabe-Ebene) und die Spulleiste des Apple TV
/// (für tvOS gibt es keine gehosteten Tests); beides belegen Prüfstand-Bilder und die echte Wiedergabe mit Testanbieter.
@Suite @MainActor struct PlayerSegmentMarksHostedTests {
    private let measure = PhonePlayerChromeMeasureHostedTests()

    // MARK: - Regeln

    @Test("Abdeckung: unter dem Jugendschutz-Tor sind die Marken leer, sonst unverändert")
    func coveredShowsNothing() {
        let marks = PlayerStageMarks.normal
        #expect(!marks.isEmpty)
        #expect(PlayerSegmentMarksRule.shown(marks, isCovered: true).isEmpty)
        #expect(PlayerSegmentMarksRule.shown(marks, isCovered: false) == marks)
    }

    @Test("Live und unbekannte Dauer zeichnen keine Bereiche, bekannte Dauer außerhalb von Live alle")
    func spansRule() {
        let marks = PlayerStageMarks.normal
        let spans = PlayerSegmentMarksRule.spans(marks, isLive: false, duration: 5_400)
        #expect(spans == marks.spans && spans.count == 3)
        #expect(PlayerSegmentMarksRule.spans(marks, isLive: true, duration: 5_400).isEmpty)
        #expect(PlayerSegmentMarksRule.spans(marks, isLive: false, duration: nil).isEmpty)
        #expect(PlayerSegmentMarksRule.spans(marks, isLive: false, duration: 0).isEmpty)
        #expect(PlayerSegmentMarksRule.spans(marks, isLive: false, duration: -1).isEmpty)
        #expect(PlayerSegmentMarksRule.spans(marks, isLive: false, duration: .nan).isEmpty)
        #expect(PlayerSegmentMarksRule.spans(marks, isLive: false, duration: .infinity).isEmpty)
        #expect(PlayerSegmentMarksRule.report([]) == "leer")
    }

    // MARK: - Bühne

    @Observable final class Holder {
        var value: TimeInterval = 754
        var binding: Binding<TimeInterval> { Binding(get: { self.value }, set: { self.value = $0 }) }
    }

    private func stage(
        _ content: PhonePlayerChromeMeasureHostedTests.Content, marks: EpisodeSegmentMarks?, isCovered: Bool = false,
        holder: Holder = Holder()
    ) async throws -> PhonePlayerChromeMeasureHostedTests.Stage {
        let sink = PhonePlayerChromeMeasureHostedTests.Sink()
        let overlay = measure.overlay(content, scrub: holder.binding, sheetOpen: false)
        let root = ZStack {
            Color.black
            if let marks {
                overlay.playerSegmentMarks(marks, isCovered: isCovered)
            } else {
                overlay
            }
        }
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
        .onPreferenceChange(DesignTextKey.self) { sink.texts = $0 }
        let stage = try PhonePlayerChromeMeasureHostedTests.Stage(root: root, sink: sink, size: CGSize(width: 393, height: 852))
        await stage.settle()
        return stage
    }

    private static let key = "player.segmentMarks="

    /// Die gemeldeten Anteile der Spur (Teil des Markennamens, siehe `PhonePlayerOverlay.scrubberControl`); `nil` ohne Spulleiste.
    private func reported(_ stage: PhonePlayerChromeMeasureHostedTests.Stage) -> String? {
        let hits = stage.frames.keys.filter { $0.hasPrefix(Self.key) }
        return hits.count == 1 ? String(hits[0].dropFirst(Self.key.count)) : nil
    }

    @Test("Der Umgebungswert erreicht die echte Spulleiste: die gemeldeten Anteile sind die der Marken")
    func environmentReachesTheScrubber() async throws {
        let marks = PlayerStageMarks.normal
        let stage = try await stage(.film, marks: marks)
        defer { stage.close() }
        #expect(reported(stage) == PlayerSegmentMarksRule.report(marks.spans))
        #expect(reported(stage) != "leer")
    }

    @Test("Ohne Wert in der Umgebung zeichnet die Spulleiste keine Marken")
    func withoutValueNothing() async throws {
        let stage = try await stage(.film, marks: nil)
        defer { stage.close() }
        #expect(reported(stage) == "leer")
    }

    @Test("Abgedeckt (Jugendschutz-Tor) zeichnet die Spulleiste keine Marken, obwohl die Sitzung welche trägt")
    func coveredDrawsNothing() async throws {
        let stage = try await stage(.film, marks: PlayerStageMarks.normal, isCovered: true)
        defer { stage.close() }
        #expect(reported(stage) == "leer")
    }

    @Test("Live hat keine Spulleiste; zeitversetzt hat sie, zeichnet aber trotz Wert keine Marken")
    func liveAndTimeShiftedHaveNoMarks() async throws {
        let live = try await stage(.live(nil), marks: PlayerStageMarks.normal)
        defer { live.close() }
        #expect(reported(live) == nil)
        let shifted = try await stage(.live(.timeShifted), marks: PlayerStageMarks.normal)
        defer { shifted.close() }
        #expect(reported(shifted) == "leer")
        #expect(shifted.frames["player.scrubber"] != nil)
    }

    /// Der Regler, den die Spulleiste für VoiceOver trägt (`Slider`, fast unsichtbar): sein Wert ist der gezeigte Zeitwert.
    private func sliderValue(_ stage: PhonePlayerChromeMeasureHostedTests.Stage) -> Float? {
        func find(_ view: UIView) -> UISlider? {
            if let slider = view as? UISlider { return slider }
            for child in view.subviews { if let hit = find(child) { return hit } }
            return nil
        }
        return find(stage.host.view)?.value
    }

    @Test("Fassung 2 F7: Ein beobachteter Positionswechsel ändert den gezeigten Zeitwert, aber nicht die gezeichneten Bereiche")
    func positionChangeDoesNotTouchTheMarks() async throws {
        let holder = Holder()
        let stage = try await stage(.film, marks: PlayerStageMarks.normal, holder: holder)
        defer { stage.close() }
        let before = try #require(reported(stage))
        let startValue = try #require(sliderValue(stage), "kein Regler in der Spulleiste")
        for position in [0.0, 36_000, 71_000] {
            holder.value = position
            await stage.settle()
            // Erst bestätigen, dass der Wechsel in der Ansicht angekommen ist (Zeitwert/Füllkante folgt) …
            let shown = try #require(sliderValue(stage))
            // Der Regler trägt den Anteil an der Dauer des Film-Overlays (35 999 + 35 999 s).
            #expect(abs(Double(shown) - position / 71_998) < 0.001, "Position \(position) nicht angekommen: \(shown)")
            #expect(shown != startValue, "Position \(position): Zeitwert unverändert")
            // … dann, dass die Marken gleich blieben.
            #expect(reported(stage) == before, "Position \(position)")
        }
        // Gleiche Eingabe, gleicher Wert: bei unveränderter Auswahl und Dauer gibt die Sitzung einen gleichen Wert weiter.
        #expect(PlayerStageMarks.normal.updated(segments: EpisodeSegments(
            intro: SkipSegment(kind: .intro, start: 700, end: 790),
            recap: SkipSegment(kind: .recap, start: 40, end: 130),
            outro: SkipSegment(kind: .outro, start: 5220, end: 5400)
        ), duration: 5_400.4) == PlayerStageMarks.normal)
    }

    @Test("Der Rahmen der Spulleiste ist mit und ohne Marken gleich")
    func frameIsTheSameWithAndWithoutMarks() async throws {
        let with = try await stage(.film, marks: PlayerStageMarks.normal)
        defer { with.close() }
        let without = try await stage(.film, marks: nil)
        defer { without.close() }
        let first = try #require(with.frames["player.scrubber"])
        let second = try #require(without.frames["player.scrubber"])
        #expect(first == second)
    }
}
#endif
