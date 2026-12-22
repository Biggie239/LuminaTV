import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// B-908 P3: Die Identität der titelweiten Wege (Plan §21.3 A, E2) — die Fabrik lehnt ab, was kein
/// titelweiter Weg sein darf.
@Suite struct TitleTargetTests {
    private let source = UUID()

    private func make(
        kind: ChannelKind = .vod, key: String = "t:1", episode: TitleEpisode? = nil, userEnabled: Bool = true
    ) -> TitleTarget? {
        TitleTarget.make(sourceID: source, kind: kind, titleKey: key, episode: episode, userEnabled: userEnabled)
    }

    @Test func geschlossenesBuildGateLiefertNichts() {
        #expect((make() == nil) == !TitleGroupingReleaseGate.buildIsOpen, "ohne Naht gilt der Build-Wert")
        TitleGroupingReleaseGate.$testOverride.withValue(false) { #expect(make() == nil) }
    }

    @Test func offenesGateLiefertDasZiel() {
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            let target = make(kind: .series, episode: TitleEpisode(season: 1, number: 2))
            #expect(target?.sourceID == source)
            #expect(target?.kind == .series)
            #expect(target?.titleKey == "t:1")
            #expect(target?.episode == TitleEpisode(season: 1, number: 2))
        }
    }

    @Test func nutzerschalterAusLiefertNichts() {
        TitleGroupingReleaseGate.$testOverride.withValue(true) { #expect(make(userEnabled: false) == nil) }
    }

    @Test func leereKennungUndLiveWerdenAbgelehnt() {
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            #expect(make(key: "") == nil)
            #expect(make(kind: .live) == nil)
            #expect(make(kind: .vod) != nil)
        }
    }

    @Test func eineAnfrageTraegtDieQuelleNurEinmal() {
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            guard let target = make() else {
                Issue.record("Ziel erwartet")
                return
            }
            let request = TitleRequest(target: target, origin: .stream("a"), lock: .gesture(revision: 3))
            #expect(request.target.sourceID == source)
            #expect(request.lock == .gesture(revision: 3))
        }
    }
}
