import Testing
import Foundation
@testable import IPTVSync

/// B-908 P5d-1 (Plan §29.29.4, CR1 bis CR3; Befund F3): die Herkunft von Zielfolge und Staffel in der Übernahme.
/// Die bestehenden `SeriesVersionCarryTests` bleiben im Namen und Text unverändert.
@Suite struct SeriesVersionCarryOriginTests {
    private typealias Episode = SeriesEpisodeProgressResolver.Episode

    private let list: [Episode] = [
        Episode(streamID: "b11", seasonLabel: "Staffel 1", seasonNumber: 1, episodeLabel: "Folge 1", episodeNumber: 1),
        Episode(streamID: "b21", seasonLabel: "Staffel 2", seasonNumber: 2, episodeLabel: "Folge 1", episodeNumber: 1),
        Episode(streamID: "b22", seasonLabel: "Staffel 2", seasonNumber: 2, episodeLabel: "Folge 2", episodeNumber: 2)
    ]

    @Test func cr1CaptureOhneNeueParameterTraegtHerkunftOwn() {
        let captured = SeriesVersionCarryResolution.capture(
            episodes: list, selectedSeasonLabel: "Staffel 2", buttonEpisode: list[2], received: nil, lockRevision: 3
        )
        #expect(captured?.targetOrigin == .own && captured?.seasonOrigin == .own)
        #expect(captured == SeriesVersionCarry(
            seasonNumber: 2, targetEpisode: .init(season: 2, episode: 2), lockRevision: 3
        ), "wie der Initialisierer ohne Herkunft")
        #expect(SeriesVersionCarry(seasonNumber: 1, targetEpisode: nil, lockRevision: 0).targetOrigin == .own)
        #expect(SeriesVersionCarry(seasonNumber: 1, targetEpisode: nil, lockRevision: 0).seasonOrigin == .own)
    }

    @Test func cr2HerkunftTitleStandWirdGetragenUndGehtInDieGleichheitEin() {
        let captured = SeriesVersionCarryResolution.capture(
            episodes: list, selectedSeasonLabel: "Staffel 2", buttonEpisode: list[2], received: nil, lockRevision: 3,
            targetOrigin: .titleStand, seasonOrigin: .titleStand
        )
        #expect(captured?.targetOrigin == .titleStand && captured?.seasonOrigin == .titleStand)
        let own = SeriesVersionCarryResolution.capture(
            episodes: list, selectedSeasonLabel: "Staffel 2", buttonEpisode: list[2], received: nil, lockRevision: 3
        )
        #expect(captured != own, "die Herkunft gehört zur Gleichheit")
        let targetOnly = SeriesVersionCarryResolution.capture(
            episodes: list, selectedSeasonLabel: "Staffel 2", buttonEpisode: list[2], received: nil, lockRevision: 3,
            targetOrigin: .titleStand
        )
        #expect(targetOnly?.targetOrigin == .titleStand && targetOnly?.seasonOrigin == .own, "die beiden Herkünfte sind getrennt")
        #expect(targetOnly != captured && targetOnly != own)
        // Die Prüfung der Schreibstelle (S5) lässt die Herkunft unberührt.
        #expect(SeriesVersionCarryResolution.applicable(captured, lockRevision: 3) == captured)
        #expect(SeriesVersionCarryResolution.applicable(captured, lockRevision: 4) == nil)
    }

    @Test func cr3LeereFolgenlisteReichtDieEmpfangeneUebernahmeSamtHerkunftWeiter() {
        let received = SeriesVersionCarry(
            seasonNumber: 2, targetEpisode: .init(season: 2, episode: 2), lockRevision: 5,
            targetOrigin: .titleStand, seasonOrigin: .titleStand
        )
        let passed = SeriesVersionCarryResolution.capture(
            episodes: [], selectedSeasonLabel: nil, buttonEpisode: nil, received: received, lockRevision: 9,
            targetOrigin: .own, seasonOrigin: .own
        )
        #expect(passed == received, "unverändert, auch mit der Herkunft und dem alten Sperrzähler")
        #expect(passed?.targetOrigin == .titleStand && passed?.seasonOrigin == .titleStand && passed?.lockRevision == 5)
    }
}
