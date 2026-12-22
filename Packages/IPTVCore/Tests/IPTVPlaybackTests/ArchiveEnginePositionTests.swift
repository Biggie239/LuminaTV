import Foundation
import Testing
@testable import IPTVPlayback

/// B-891 (Plan K3): Der Sprung-Zweig der VLC-Engine als reine Regel. Ohne `parse` kennt VLC keine
/// Länge; dann gilt die Position aus der zugesagten Abschnittslänge, sonst der gewohnte Weg.
@Suite("Archiv – Position für den Engine-Sprung")
struct ArchiveEnginePositionTests {
    @Test("Länge unbekannt, Zusage vorhanden: Position aus der Zusage (Messwert 0,5 von 60 min = 30 min)")
    func promiseGivesThePosition() {
        #expect(ArchiveTimeline.enginePosition(forSeconds: 1800, knownLengthSeconds: 0, promisedDuration: 3600) == 0.5)
        #expect(ArchiveTimeline.enginePosition(forSeconds: 30, knownLengthSeconds: nil, promisedDuration: 1680) == 30.0 / 1680)
    }

    @Test("Bekannte Länge oder keine Zusage: kein Archiv-Sprung")
    func knownLengthOrNoPromiseKeepsTheUsualPath() {
        #expect(ArchiveTimeline.enginePosition(forSeconds: 30, knownLengthSeconds: 3600, promisedDuration: 3600) == nil)
        #expect(ArchiveTimeline.enginePosition(forSeconds: 30, knownLengthSeconds: 0, promisedDuration: nil) == nil)
        #expect(ArchiveTimeline.enginePosition(forSeconds: 30, knownLengthSeconds: 0, promisedDuration: 0) == nil)
        #expect(ArchiveTimeline.enginePosition(forSeconds: .nan, knownLengthSeconds: 0, promisedDuration: 60) == nil)
    }

    @Test("Position bleibt in 0…1")
    func positionIsClamped() {
        #expect(ArchiveTimeline.enginePosition(forSeconds: -5, knownLengthSeconds: 0, promisedDuration: 60) == 0)
        #expect(ArchiveTimeline.enginePosition(forSeconds: 90, knownLengthSeconds: 0, promisedDuration: 60) == 1)
    }
}
