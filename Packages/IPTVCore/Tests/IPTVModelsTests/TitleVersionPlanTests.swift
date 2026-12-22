import Testing
import Foundation
@testable import IPTVModels

/// B-908 P4a: die reine Rechnung der Fassungswahl (`TitleVersionPlan`) — Reihenfolge, Vorauswahl online und offline
/// (E6, L14), gültige Wahl, Listen mit einer und mit keiner Fassung.
@Suite struct TitleVersionPlanTests {
    private func candidate(_ id: String, name: String = "Film", category: String? = nil, language: String? = nil, position: Int)
        -> TitleVersionCandidate {
        TitleVersionCandidate(id: id, name: name, categoryName: category, languageCode: language, playlistPosition: position)
    }

    private var three: [TitleVersionCandidate] {
        [
            candidate("x", name: "Film 4K", category: "DE | Filme", language: "DE", position: 1),
            candidate("a", name: "Film HD", category: "EN | Movies", language: "EN", position: 2),
            candidate("y", name: "Film", category: "FR | Films", language: "FR", position: 3)
        ]
    }

    private func plan(
        _ candidates: [TitleVersionCandidate]? = nil, selected: String? = nil, offline: Bool = false,
        downloaded: Set<String> = []
    ) -> TitleVersionPlan {
        TitleVersionPlan.make(
            candidates: candidates ?? three, entryID: "a", selectedID: selected, isOffline: offline,
            downloadedIDs: downloaded, preferredLanguages: ["de-DE"], locale: Locale(identifier: "de_DE")
        )
    }

    @Test func dieAngetippteFassungStehtZuerstUndIstOnlineVorausgewaehlt() {
        let result = plan()
        #expect(result.options.map(\.id) == ["a", "x", "y"], "E2: angetippt zuerst, dann Playlist-Reihenfolge")
        #expect(result.activeID == "a")
        #expect(result.options.filter(\.isActive).map(\.id) == ["a"])
        #expect(result.offersChoice)
        #expect(result.options.allSatisfy { !$0.title.isEmpty })
    }

    @Test func onlineBleibtDerEinstiegAuchMitFertigemDownload() {
        #expect(plan(downloaded: ["x"]).activeID == "a")
    }

    @Test func offlineWirdDieFertigGeladeneFassungVorausgewaehlt() {
        #expect(plan(offline: true, downloaded: ["x"]).activeID == "x")
        #expect(plan(offline: true, downloaded: ["a"]).activeID == "a", "der Einstieg selbst ist fertig geladen")
    }

    @Test func eineGueltigeWahlBleibtAuchOffline() {
        #expect(plan(selected: "y", offline: true, downloaded: ["x"]).activeID == "y")
        #expect(plan(selected: "fremd").activeID == "a", "nicht in der Liste: die Vorauswahl gilt")
    }

    @Test func eineNichtGelisteteFassungBeeinflusstDieVorauswahlNicht() {
        let result = plan(offline: true, downloaded: ["gesperrt"])
        #expect(result.activeID == "a")
        #expect(!result.options.contains { $0.id == "gesperrt" })
    }

    @Test func eineFassungBietetKeineWahlUndLeereListeKeineAktive() {
        let single = plan([candidate("a", position: 1)])
        #expect(single.options.isEmpty && !single.offersChoice)
        #expect(single.activeID == "a")
        #expect(plan([]).activeID == nil)
    }

    @Test func offlineOhneFertigeFassungBleibtBeimEinstieg() {
        #expect(plan(offline: true).activeID == "a")
    }

    @Test func unsortierteEingabeWirdNachPlaylistPositionAngezeigtUndGleichwertigeDownloadsEntscheidenNachPosition() {
        let unsorted = [
            candidate("c", category: "C", position: 9),
            candidate("a", category: "A", position: 5),
            candidate("b", category: "B", position: 2),
            candidate("d", category: "D", position: 7)
        ]
        let online = plan(unsorted)
        #expect(online.options.map(\.id) == ["a", "b", "d", "c"], "Einstieg zuerst, dann nach Position")
        // Zwei gleichwertige fertige Downloads, keiner ist der Einstieg: die frühere echte Position gewinnt.
        let offline = plan(unsorted, offline: true, downloaded: ["c", "d"])
        #expect(offline.activeID == "d")
    }
}
