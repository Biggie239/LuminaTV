import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// FM1, FM3 bis FM5 und der Abschluss: die Film-Marke und der Abschluss-Schreiber.
extension WatchProgressTitleStamp {
    @Suite struct Marke: StampTestBed {
    // MARK: - FM1, FM3 bis FM5: Film-Marke

    @Test func fm1FilmBeiNeunzigfuenfProzentMitZielBehaeltDieMarke() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        try await play(world, "11", .vod, position: 5900, claim: claim(in: world))
        let row = try #require(try world.progressRows().first)
        #expect(row.finished && row.titleKey == world.key)
        #expect(try await world.progressRepository().progress(streamID: "11", sourceID: world.source, kind: .vod) == nil)
    }

    @Test func fm1bFilmMarkeOhneNachweisBleibtTrotzdemMarke() async throws {
        let world = try TitleWorld()
        try await play(world, "11", .vod, position: 5900, claim: claim(in: world))
        let row = try #require(try world.progressRows().first)
        #expect(row.finished, "die Marke betrifft nur die eigene Zeile und braucht keinen Katalognachweis")
        #expect(row.titleKey == nil)
    }

    @Test func fm1cFilmAbNeunzigfuenfProzentOhneBehauptungWirdWieHeuteGeloescht() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        try await play(world, "11", .vod, position: 100, claim: nil)
        try await play(world, "11", .vod, position: 5900, claim: nil)
        #expect(try world.progressIDs().isEmpty)
    }

    @Test func fm1dReactivateHebtDieMarkeAufAuchBeiUnbekannterDauer() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        let filmClaim = claim(in: world)
        try await play(world, "11", .vod, position: 5900, claim: filmClaim)
        try await play(world, "11", .vod, position: 50, duration: nil, claim: filmClaim)
        #expect(try #require(try world.progressRows().first).finished, "unbekannte Dauer nimmt die Marke nicht zurück")
        try await world.progressRepository().reactivate(streamID: "11", sourceID: world.source, kind: .vod)
        #expect(try #require(try world.progressRows().first).finished == false)
    }

    @Test func fm3DerTitelstandLeserLiefertGesehenFuerDieMarkeEinerAnderenFassung() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        try world.channel("12")
        try await play(world, "12", .vod, position: 5900, claim: claim(film: "12", in: world))
        let repository = ChannelCacheRepository.make(modelContainer: world.container)
        let reading = try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.titleStand(
                entry: .film(sourceID: world.source, streamID: "11"), locks: .off, userEnabled: true
            )
        }
        #expect(reading.title == .seen)
    }

    @Test func fm4GesperrteAndereFassungBleibtBitgleich() async throws {
        let world = try TitleWorld()
        try world.channel("11", group: "Frei")
        try world.channel("12", group: "Gesperrt")
        try world.progress("12", kind: .vod, key: world.key, position: 1234, updated: 5)
        let before = try #require(try world.progressRows().first { $0.streamID == "12" })
        let snapshot = (before.id, before.titleKey, before.positionSeconds, before.durationSeconds, before.finished, before.updatedAt)
        try await play(world, "11", .vod, position: 5900, claim: claim(in: world))
        let after = try #require(try world.progressRows().first { $0.streamID == "12" })
        #expect(snapshot == (after.id, after.titleKey, after.positionSeconds, after.durationSeconds, after.finished, after.updatedAt))
        #expect(try #require(try world.progressRows().first { $0.streamID == "11" }).finished)
    }

    @Test func fm5GateWiederZuProgressLiefertNichtsUndDieZeileBleibt() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        try await play(world, "11", .vod, position: 5900, claim: claim(in: world))
        let progress = try await TitleGroupingReleaseGate.$testOverride.withValue(false) {
            try await world.progressRepository().progress(streamID: "11", sourceID: world.source, kind: .vod)
        }
        #expect(progress == nil)
        #expect(try world.progressRows().count == 1)
        let recent = try await world.progressRepository().recent(limit: 10, visibleSourceIDs: [world.source])
        #expect(recent.isEmpty)
    }

    // MARK: - Abschluss (markFinished)

    @Test func markFinishedMitBehauptungStempeltEineAbgeschlosseneFolge() async throws {
        let world = try xtreamWorld()
        try await finish(world, "501", claim: claim(episode: "501", parent: "P1", in: world))
        let row = try #require(try world.progressRows().first)
        #expect(row.finished && row.titleKey == world.key && row.seasonNumber == 2 && row.parentSeriesStreamID == "P1")
    }

    @Test func derClaimEntstehtNurAusEinemItemMitKennung() {
        let world = TitleGroupingReleaseGate.$testOverride.withValue(true) { () -> [ProgressTitleClaim?] in
            let source = UUID()
            return [
                ProgressTitleClaim(item: PlayableItem(streamID: "1", title: "A", kind: .vod, sourceID: source)),
                ProgressTitleClaim(item: PlayableItem(streamID: "1", title: "A", kind: .live, sourceID: source, titleKey: "t:1")),
                ProgressTitleClaim(item: PlayableItem(streamID: "1", title: "A", kind: .series, sourceID: source, titleKey: "t:1")),
                ProgressTitleClaim(item: PlayableItem(streamID: "1", title: "A", kind: .vod, sourceID: source, titleKey: ""))
            ]
        }
        #expect(world.allSatisfy { $0 == nil }, "ohne Kennung, Live, Folge ohne Paar und leere Kennung: keine Behauptung")
        TitleGroupingReleaseGate.$testOverride.withValue(false) {
            let closed = PlayableItem(streamID: "1", title: "A", kind: .vod, titleKey: "t:1")
            #expect(closed.titleKey == nil && ProgressTitleClaim(item: closed) == nil, "bei geschlossenem Gate immer nil")
        }
    }

        // MARK: - Klasse B: Ordnung über die Runde, ohne Uhr

        private func filmWorld() throws -> TitleWorld {
            let world = try TitleWorld()
            try world.channel("11")
            return world
        }

        private func tick(
            _ world: TitleWorld, _ round: FilmRoundGuard?, position: Double, duration: Double?, id: String = "11"
        ) async throws {
            try await TitleGroupingReleaseGate.$testOverride.withValue(true) {
                try await world.progressRepository().record(
                    streamID: id, sourceID: world.source, kind: .vod, position: position, duration: duration,
                    title: claim(film: id, in: world), round: round
                )
            }
        }

        private func finished(_ world: TitleWorld, _ id: String = "11") throws -> Bool? {
            try world.progressRows().first { $0.streamID == id }?.finished
        }

        @Test func reactivateMitRundeHebtNurDieEigeneMarkeAuf() async throws {
            let world = try filmWorld()
            try world.progress("11", kind: .vod, finished: true)
            try world.progress("12", kind: .vod, finished: true)
            try await world.progressRepository().reactivate(
                streamID: "11", sourceID: world.source, kind: .vod, round: FilmRoundHolder().begin()
            )
            #expect(try finished(world) == false)
            #expect(try finished(world, "12") == true)
        }

        @Test func dieOrdnungHaengtNichtAnUpdatedAtOderDerUhr() async throws {
            let world = try filmWorld()
            // Eine Marke mit Aktualisierungsdatum weit in der Zukunft (verstellte Uhr) und ausgeblendet.
            try world.progress("11", kind: .vod, updated: 9_000_000_000, finished: true, hidden: true)
            try await world.progressRepository().setHiddenFromContinueWatching(streamID: "11", sourceID: world.source, kind: .vod)
            try await world.progressRepository().reactivate(
                streamID: "11", sourceID: world.source, kind: .vod, round: FilmRoundHolder().begin()
            )
            #expect(try finished(world) == false, "Ausblenden und ein künftiges Datum ändern die Ordnung nicht")
        }

        @Test func einTickOhneDauerNimmtDieAlteMarkeDerNeuenRundeMit() async throws {
            let world = try filmWorld()
            try world.progress("11", kind: .vod, finished: true)
            try await tick(world, FilmRoundHolder().begin(), position: 10, duration: nil)
            #expect(try finished(world) == false, "ohne Rücknahme: die Runde trägt keinen alten Abschluss weiter")
        }

        @Test func einTickOhneRundeBehaeltDieMarkeWieBisher() async throws {
            let world = try filmWorld()
            try world.progress("11", kind: .vod, finished: true)
            try await tick(world, nil, position: 10, duration: nil)
            #expect(try finished(world) == true)
        }

        @Test func einAbschlussDieserRundeBleibtNachTicksOhneDauerUndNachDerRuecknahme() async throws {
            let world = try filmWorld()
            let round = FilmRoundHolder().begin()
            try await tick(world, round, position: 5900, duration: 6000)
            #expect(try finished(world) == true)
            try await tick(world, round, position: 5950, duration: nil)
            #expect(try finished(world) == true)
            try await world.progressRepository().reactivate(streamID: "11", sourceID: world.source, kind: .vod, round: round)
            #expect(try finished(world) == true, "die Rücknahme der eigenen Runde lässt die eigene Marke stehen")
        }

        @Test func eineAbgeloesteRundeBeruehtEineNeueMarkeNicht() async throws {
            let world = try filmWorld()
            let holder = FilmRoundHolder()
            let old = holder.begin()
            let new = holder.begin()
            try await tick(world, new, position: 5900, duration: 6000)
            try await world.progressRepository().reactivate(streamID: "11", sourceID: world.source, kind: .vod, round: old)
            #expect(try finished(world) == true, "die verspätete Rücknahme einer alten Runde")
            try await tick(world, old, position: 5950, duration: nil)
            #expect(try finished(world) == true, "ein verspäteter Tick einer alten Runde schreibt kein false")
        }

        @Test func eineNeueRundeHebtDieMarkeDerVorigenAuf() async throws {
            let world = try filmWorld()
            let holder = FilmRoundHolder()
            try await tick(world, holder.begin(), position: 5900, duration: 6000)
            #expect(try finished(world) == true)
            let next = holder.begin()
            try await world.progressRepository().reactivate(streamID: "11", sourceID: world.source, kind: .vod, round: next)
            #expect(try finished(world) == false, "Rundenbeginn hebt nur Marken früherer Runden auf")
        }
    }
}
