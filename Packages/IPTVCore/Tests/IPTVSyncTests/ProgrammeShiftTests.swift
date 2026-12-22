import Testing
import Foundation
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// B-893 PR 2: EPG-Zeitversatz (`tvg-shift`). Gespeichert wird unverschoben; gelesen wird bei
/// „jetzt minus Versatz" und das Ergebnis um den Versatz verschoben.
@Suite struct ProgrammeShiftTests {
    private let hour = 3600

    /// Zwei Sendungen unter einer Kennung: „Show" 0–60 min, „Danach" 60–120 min (gespeicherte Zeit).
    private func fixture() async throws -> WindowFixture {
        let f = try WindowFixture()
        try await f.insert(.init(id: "a", title: "Show", from: 0, to: 60, desc: "Beschreibung", sourceID: f.sourceID))
        try await f.insert(.init(id: "a", title: "Danach", from: 60, to: 120, sourceID: f.sourceID))
        return f
    }

    // MARK: - Now/Next

    @Test func positiverVersatzSchiebtDieAnzeigeNachHinten() async throws {
        let f = try await fixture()
        // Mit +1 h läuft „Show" von 60 bis 120 — um 90 min also genau sie, „Danach" folgt 120–180.
        let result = try await f.store.nowNext(
            lookup: f.lookup("a", shiftSeconds: hour), sourceID: f.sourceID, at: f.at(90)
        )
        #expect(result.now?.title == "Show")
        #expect(result.now?.start == f.at(60))
        #expect(result.now?.stop == f.at(120))
        #expect(result.next?.title == "Danach")
        #expect(result.next?.start == f.at(120))
    }

    @Test func negativerVersatzSchiebtDieAnzeigeNachVorn() async throws {
        let f = try await fixture()
        // Mit −1 h läuft „Danach" von 0 bis 60: um 30 min läuft „Danach", „Show" ist verschwunden.
        let result = try await f.store.nowNext(
            lookup: f.lookup("a", shiftSeconds: -hour), sourceID: f.sourceID, at: f.at(30)
        )
        #expect(result.now?.title == "Danach")
        #expect(result.now?.start == f.at(0))
        #expect(result.now?.stop == f.at(60))
    }

    @Test func senderOhneVersatzBleibtUnveraendert() async throws {
        let f = try await fixture()
        let ohne = try await f.store.nowNext(lookup: f.lookup("a"), sourceID: f.sourceID, at: f.at(30))
        #expect(ohne.now?.title == "Show")
        #expect(ohne.now?.start == f.at(0))
        #expect(ohne.next?.title == "Danach")
        // `nil` und `0` sind derselbe Schlüssel.
        #expect(f.lookup("a", shiftSeconds: 0) == f.lookup("a"))
    }

    // MARK: - Zwischenspeicher-Schlüssel

    @Test func gleicheKennungVerschiedenerVersatzSindVerschiedeneSchluessel() {
        let f = try? WindowFixture()
        let eins = f?.lookup("a", shiftSeconds: hour)
        let zwei = f?.lookup("a", shiftSeconds: 2 * hour)
        #expect(eins != zwei)
        #expect(eins != f?.lookup("a"))
        var eimer: [LiveProgrammeLayout.ChannelLookup: String] = [:]
        if let eins, let zwei, let ohne = f?.lookup("a") {
            eimer[eins] = "eins"
            eimer[zwei] = "zwei"
            eimer[ohne] = "ohne"
            #expect(eimer.count == 3)
        }
    }

    // MARK: - Raster

    @Test func zweiSenderGleicheKennungVerschiedenerVersatzLiefernVerschiedeneSpuren() async throws {
        let f = try await fixture()
        let ohne = f.lookup("a")
        let plusEins = f.lookup("a", shiftSeconds: hour)
        let read = try await f.store.programmes(
            lookups: [ohne, plusEins], sourceID: f.sourceID, window: f.at(0)..<f.at(180), resolvingAt: f.at(30)
        )
        #expect(read.lanes[ohne]?.map(\.title) == ["Show", "Danach"])
        #expect(read.lanes[ohne]?.first?.start == f.at(0))
        #expect(read.lanes[plusEins]?.map(\.title) == ["Show", "Danach"])
        #expect(read.lanes[plusEins]?.first?.start == f.at(60))
        #expect(read.lanes[plusEins]?.last?.stop == f.at(180))
    }

    @Test func fensterGiltInAngezeigterZeit() async throws {
        let f = try await fixture()
        // Fenster 0–60 min angezeigt: mit +1 h liegt dort noch nichts („Show" beginnt erst bei 60).
        let plusEins = f.lookup("a", shiftSeconds: hour)
        let read = try await f.store.programmes(
            lookups: [plusEins], sourceID: f.sourceID, window: f.at(0)..<f.at(60), resolvingAt: f.at(90)
        )
        #expect(read.lanes[plusEins]?.isEmpty == true)
    }

    @Test func listeUndRasterNennenDieselbeLaufendeSendung() async throws {
        let f = try await fixture()
        let sender = f.lookup("a", shiftSeconds: hour)
        let jetzt = f.at(90)
        let liste = try await f.store.nowNext(lookup: sender, sourceID: f.sourceID, at: jetzt)
        let raster = try await f.store.programmes(
            lookups: [sender], sourceID: f.sourceID, window: f.at(0)..<f.at(240), resolvingAt: jetzt
        )
        let laufend = raster.lanes[sender]?.first { $0.start <= jetzt && jetzt < $0.stop }
        #expect(laufend?.title == liste.now?.title)
        #expect(laufend?.start == liste.now?.start)
        #expect(laufend?.stop == liste.now?.stop)
    }

    @Test func beschreibungEinerVerschobenenSendungWirdGefunden() async throws {
        let f = try await fixture()
        let sender = f.lookup("a", shiftSeconds: hour)
        let read = try await f.store.programmes(
            lookups: [sender], sourceID: f.sourceID, window: f.at(0)..<f.at(240), resolvingAt: f.at(90)
        )
        let show = try #require(read.lanes[sender]?.first { $0.title == "Show" })
        let kanal = try #require(read.channels[sender])
        let text = try await f.store.programmeDescription(channel: kanal, programme: show, sourceID: f.sourceID)
        #expect(text == "Beschreibung")
    }

    // MARK: - Weg über das Abspiel-Element

    @Test func abspielElementTraegtDenVersatzInSeinenSchluessel() {
        let snapshot = CachedChannelSnapshot(
            streamID: "1", name: "Sport", tvgID: "a", kind: .live, sourceID: UUID(), epgShiftSeconds: 5400
        )
        let item = PlayableItem(channelSnapshot: snapshot, title: "Sport")
        #expect(item.epgShiftSeconds == 5400)
        #expect(item.epgChannelLookup?.shiftSeconds == 5400)
        #expect(item.epgChannelLookup == LiveProgrammeLayout.channelLookup(
            tvgID: "a", name: "Sport", epgName: nil, shiftSeconds: 5400
        ))
    }
}
