import Testing
import Foundation
import IPTVEPG
@testable import IPTVPresentation

/// Die vier Fälle der Senderzeilen-Darstellung.
/// mitgewandert (Umzug der Regel aus dem EPG-Kern in die
/// Praesentationsschicht). Sie bleiben Pakettests und laufen damit weiterhin schnell und fuer
/// beide Plattformen; das war der Grund fuer ein eigenes Modul statt `Apple/Shared`.
@Suite struct LiveProgrammePresentationTests {
    private let fensterStart = Date(timeIntervalSince1970: 1_700_000_000)

    private func sendung(
        _ titel: String,
        startOffset: TimeInterval,
        stopOffset: TimeInterval
    ) -> ProgrammeInfo {
        ProgrammeInfo(
            title: titel,
            start: fensterStart.addingTimeInterval(startOffset),
            stop: fensterStart.addingTimeInterval(stopOffset)
        )
    }

    @Test func ohneProgrammZeigtSendernameInHauptzeile() {
        let zustand = LiveProgrammePresentation.make(for: nil, channelName: "BBC One")

        #expect(zustand.channelName == "BBC One")
        #expect(zustand.mainLine == "BBC One")
        #expect(zustand.showsChannelNameAboveMain == false)
        #expect(zustand.showsProgress == false)
        #expect(zustand.nextTitle == nil)
        #expect(zustand.nowTitle == nil)
        #expect(zustand.nowStop == nil)
    }

    @Test func mitNurNowZeigtTitelUndBalkenOhneNaechste() {
        let jetzt = sendung("Tagesschau", startOffset: 0, stopOffset: 900)
        let zustand = LiveProgrammePresentation.make(
            for: NowNext(now: jetzt, next: nil),
            channelName: "Das Erste"
        )

        #expect(zustand.mainLine == "Tagesschau")
        #expect(zustand.showsChannelNameAboveMain == true)
        #expect(zustand.showsProgress == true)
        #expect(zustand.nextTitle == nil)
        #expect(zustand.nowTitle == "Tagesschau")
        #expect(zustand.nowStop == jetzt.stop)
    }

    @Test func mitNowUndNextZeigtBeides() {
        let jetzt = sendung("Tagesschau", startOffset: 0, stopOffset: 900)
        let danach = sendung("Tatort", startOffset: 900, stopOffset: 5_400)
        let zustand = LiveProgrammePresentation.make(
            for: NowNext(now: jetzt, next: danach),
            channelName: "Das Erste"
        )

        #expect(zustand.mainLine == "Tagesschau")
        #expect(zustand.showsChannelNameAboveMain == true)
        #expect(zustand.showsProgress == true)
        #expect(zustand.nextTitle == "Tatort")
        #expect(zustand.nowTitle == "Tagesschau")
        #expect(zustand.nowStop == jetzt.stop)
    }

    /// Belegt den Fall aus PR #474/#476: Bei einer Luecke (`now == nil`, `next != nil`)
    /// muss die Ansage dieselbe naechste Sendung nennen wie die Anzeige — `nextTitle` bleibt
    /// gesetzt, obwohl `nowTitle`/`nowStop` `nil` sind.
    @Test func beiLueckeZeigtSendernameUndTrotzdemNaechste() {
        let danach = sendung("Tatort", startOffset: 900, stopOffset: 5_400)
        let zustand = LiveProgrammePresentation.make(
            for: NowNext(now: nil, next: danach),
            channelName: "Das Erste"
        )

        #expect(zustand.mainLine == "Das Erste")
        #expect(zustand.showsChannelNameAboveMain == false)
        #expect(zustand.showsProgress == false)
        #expect(zustand.nextTitle == "Tatort")
        #expect(zustand.nowTitle == nil)
        #expect(zustand.nowStop == nil)
    }

    /// N8: Der Beginn der nächsten Sendung kommt aus derselben Quelle wie ihr Titel — auch bei einer Lücke.
    @Test func nextStartTravelsWithNextTitle() {
        let danach = sendung("Tatort", startOffset: 900, stopOffset: 5_400)
        let mitJetzt = LiveProgrammePresentation.make(
            for: NowNext(now: sendung("Tagesschau", startOffset: 0, stopOffset: 900), next: danach), channelName: "X"
        )
        #expect(mitJetzt.nextStart == danach.start)
        let luecke = LiveProgrammePresentation.make(for: NowNext(now: nil, next: danach), channelName: "X")
        #expect(luecke.nextStart == danach.start && luecke.nextTitle == "Tatort")
        let ohne = LiveProgrammePresentation.make(for: nil, channelName: "X")
        #expect(ohne.nextStart == nil && ohne.nextTitle == nil)
    }
}
