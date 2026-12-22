import Foundation
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// **B-780 PR 3** — reine Entscheidungsfunktion `TrendingResolution` → Sprungziel
/// (`TrendingSelectionRouting`, `Apple/Shared/HomeScreen+Trending.swift`). Kein UI: die Funktion
/// kennt weder View noch Store, deshalb hier ohne Simulator/Host-Aufbau testbar.
///
/// Lebt hier und nicht im Paket, weil sie die App-eigenen Ziel-Typen (`ChannelDetailTarget`,
/// `M3USeriesDetailTarget`) nutzt — dasselbe Muster wie `TopShelfStageMappingHostedTests`.
@Suite struct TrendingSelectionRoutingHostedTests {
    // Als gespeicherte Werte statt berechneter Eigenschaften: `SourceSnapshot` trägt `createdAt`
    // in der `Equatable`-Konformanz — ein `.now` je Zugriff hätte zwei Aufrufe derselben
    // Eigenschaft (Bau der Erwartung vs. Bau des Vergleichswerts) millisekundengenau
    // auseinanderlaufen lassen und den Test scheinbar flaky gemacht.
    private let sourceID: UUID
    private let source: SourceSnapshot

    init() {
        let id = UUID()
        sourceID = id
        source = SourceSnapshot(id: id, kind: .xtream, displayName: "Test", credentialRef: nil, createdAt: .now)
    }

    private func kanal(_ name: String, groupTitle: String? = nil, streamID: String? = nil) -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: streamID ?? name, name: name, groupTitle: groupTitle, kind: .vod, sourceID: sourceID
        )
    }

    private func serie(_ displayTitle: String, groupTitle: String? = nil, seriesKey: String? = nil) -> CachedSeriesSnapshot {
        CachedSeriesSnapshot(
            sourceID: sourceID, groupTitle: groupTitle, seriesKey: seriesKey ?? displayTitle,
            displayTitle: displayTitle, logoURL: nil, episodeCount: 3
        )
    }

    private func decide(
        _ resolution: TrendingResolution, hidden: Set<String?> = []
    ) -> TrendingSelectionOutcome {
        TrendingSelectionRouting.decide(resolution: resolution, source: source) { hidden.contains($0) }
    }

    // MARK: - Treffer

    @Test func aSingleMovieHitBecomesTheMovieTarget() {
        let channel = kanal("Avatar 4K")
        guard case .movie(let target) = decide(.movie([channel])) else {
            Issue.record("kein Filmziel")
            return
        }
        #expect(target.channel == channel)
        #expect(target.source == source)
    }

    @Test func aSingleXtreamSeriesHitBecomesTheSeriesTarget() {
        let channel = kanal("Breaking Bad", streamID: "bb")
        guard case .xtreamSeries(let target) = decide(.xtreamSeries([channel])) else {
            Issue.record("kein Xtream-Serienziel")
            return
        }
        #expect(target.channel == channel)
    }

    @Test func aSingleM3USeriesHitBecomesTheM3USeriesTarget() {
        let series = serie("Dark")
        guard case .m3uSeries(let target) = decide(.m3uSeries([series])) else {
            Issue.record("kein M3U-Serienziel")
            return
        }
        #expect(target.series == series)
    }

    // MARK: - Mehrfachtreffer

    @Test func multipleVersionsOpenTheChoiceSheetSortedByRawName() {
        let outcome = decide(.movie([kanal("Avatar SD"), kanal("Avatar 4K")]))
        guard case .chooseVersion(let choices) = outcome else {
            Issue.record("kein Auswahlblatt")
            return
        }
        #expect(choices.map(\.displayName) == ["Avatar 4K", "Avatar SD"])
        // Jede Wahl trägt bereits das fertige Einzelergebnis dieser EINEN Fassung.
        guard case .movie(let target) = choices[0].outcome else {
            Issue.record("Einzelwahl liefert kein Filmziel")
            return
        }
        #expect(target.channel.name == "Avatar 4K")
    }

    // MARK: - Nicht-Treffer

    @Test func aPlainMissStaysAMiss() {
        #expect(decide(.miss).isMiss)
    }

    /// **Ausgeblendete Gruppe → Nicht-Treffer** (Plan, Testliste PR 3): Der Matcher selbst wendet
    /// `HiddenGroup` bewusst nicht an (kein neuer Scan durchs Ausblenden) — die Routing-Funktion
    /// muss die einzige verbliebene Fassung deshalb hier herausfiltern.
    @Test func aHitInAHiddenGroupBecomesAMiss() {
        let outcome = decide(.movie([kanal("Avatar", groupTitle: "Ausgeblendet")]), hidden: ["Ausgeblendet"])
        #expect(outcome.isMiss)
    }

    /// Eine von zwei Fassungen ist ausgeblendet: die verbliebene wird zum direkten Treffer, kein
    /// Auswahlblatt mehr nötig.
    @Test func hidingOneOfTwoVersionsLeavesASingleHit() {
        let outcome = decide(
            .movie([kanal("Avatar 4K", groupTitle: "Sichtbar"), kanal("Avatar SD", groupTitle: "Ausgeblendet")]),
            hidden: ["Ausgeblendet"]
        )
        guard case .movie(let target) = outcome else {
            Issue.record("kein Filmziel nach dem Ausblenden")
            return
        }
        #expect(target.channel.name == "Avatar 4K")
    }

    // MARK: - Karte nur bei sichtbarem Treffer (B-822, PR 7)

    private func hatSichtbare(_ resolution: TrendingResolution, hidden: Set<String?> = []) -> Bool {
        TrendingSelectionRouting.hasVisibleVersion(resolution) { hidden.contains($0) }
    }

    @Test func aMissNeverGetsACard() {
        #expect(!hatSichtbare(.miss))
    }

    @Test func aHitInAVisibleGroupGetsACard() {
        #expect(hatSichtbare(.movie([kanal("Avatar", groupTitle: "Sichtbar")]), hidden: ["Ausgeblendet"]))
        #expect(hatSichtbare(.xtreamSeries([kanal("Dark", groupTitle: nil)])))
        #expect(hatSichtbare(.m3uSeries([serie("Dark", groupTitle: "Sichtbar")]), hidden: ["Ausgeblendet"]))
    }

    @Test func aHitOnlyInHiddenGroupsGetsNoCard() {
        #expect(!hatSichtbare(.movie([kanal("Avatar", groupTitle: "Ausgeblendet")]), hidden: ["Ausgeblendet"]))
        #expect(!hatSichtbare(.m3uSeries([serie("Dark", groupTitle: "Ausgeblendet")]), hidden: ["Ausgeblendet"]))
    }

    /// Karte und Tipp sind einig: Wo `hasVisibleVersion` verneint, ist das Tipp-Ergebnis `.miss`.
    @Test func theCardRuleAgreesWithTheTapRule() {
        let alle: [TrendingResolution] = [
            .miss, .movie([kanal("A", groupTitle: "Ausgeblendet")]), .movie([kanal("B", groupTitle: "Sichtbar")]),
            .m3uSeries([serie("C", groupTitle: "Ausgeblendet")])
        ]
        for resolution in alle {
            let hidden: Set<String?> = ["Ausgeblendet"]
            #expect(hatSichtbare(resolution, hidden: hidden) == !decide(resolution, hidden: hidden).isMiss)
        }
    }
}

private extension TrendingSelectionOutcome {
    var isMiss: Bool {
        if case .miss = self { return true }
        return false
    }
}
