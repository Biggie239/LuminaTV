import Testing
import Foundation
@testable import IPTVSync

/// B-511: Weiterschauen bündelt offene Episoden derselben Serie auf EINE Karte — pure Regel:
/// erster Eintrag je Serien-Identität gewinnt (Eingabe ist bereits „jüngster zuerst" sortiert),
/// Einträge ohne Identität (Filme, Live, Episoden ohne Ableitung) bleiben alle, Reihenfolge
/// bleibt erhalten (B-511).
@Suite struct ContinueWatchingBundlingTests {
    private let sourceA = UUID()
    private let sourceB = UUID()

    private func identity(
        source: UUID? = nil, group: String? = "Serien DE", key: String
    ) -> ContinueWatchingSeriesIdentity {
        ContinueWatchingSeriesIdentity(
            sourceID: source ?? sourceA, groupTitle: group, seriesKey: key
        )
    }

    @Test func sameSeriesCollapsesToFirstEntry() {
        let identities: [ContinueWatchingSeriesIdentity?] = [
            identity(key: "dark"),
            identity(key: "dark"),
            identity(key: "dark")
        ]
        #expect(ContinueWatchingBundling.keptIndices(of: identities) == [0])
    }

    @Test func entriesWithoutIdentityAllStay() {
        let identities: [ContinueWatchingSeriesIdentity?] = [nil, identity(key: "dark"), nil]
        #expect(ContinueWatchingBundling.keptIndices(of: identities) == [0, 1, 2])
    }

    @Test func orderIsPreservedAcrossMixedEntries() {
        // Film, Dark E3, Film, Dark E2, The Wire E1, Dark E1 → Dark kollabiert auf Index 1.
        let identities: [ContinueWatchingSeriesIdentity?] = [
            nil,
            identity(key: "dark"),
            nil,
            identity(key: "dark"),
            identity(key: "the wire"),
            identity(key: "dark")
        ]
        #expect(ContinueWatchingBundling.keptIndices(of: identities) == [0, 1, 2, 4])
    }

    @Test func groupsAndSourcesStaySeparate() {
        // Sprach-/Qualitätsvarianten (andere Gruppe) und andere Quellen bündeln NICHT.
        let identities: [ContinueWatchingSeriesIdentity?] = [
            identity(group: "Serien DE", key: "dark"),
            identity(group: "Serien EN", key: "dark"),
            identity(source: sourceB, group: "Serien DE", key: "dark"),
            identity(group: "Serien DE", key: "dark")
        ]
        #expect(ContinueWatchingBundling.keptIndices(of: identities) == [0, 1, 2])
    }

    @Test func nilGroupTitleBundlesXtreamTitles() {
        // Xtream-Identität: Gruppe nil, Schlüssel = Serientitel — bündelt je Quelle.
        let identities: [ContinueWatchingSeriesIdentity?] = [
            identity(group: nil, key: "Breaking Bad"),
            identity(group: nil, key: "Breaking Bad"),
            identity(group: nil, key: "Better Call Saul")
        ]
        #expect(ContinueWatchingBundling.keptIndices(of: identities) == [0, 2])
    }
}
