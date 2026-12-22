import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// ST1 bis ST6, ST8 bis ST12 und ST14, A14: Gate, Schalter, Film-Nachweis, Sperre, Reset, Quellenlöschung, Download.
/// Ein Fehler des Nachweises (ST12).
private struct StampProofFailure: Error {}

extension WatchProgressTitleStamp {
    @Suite struct Film: StampTestBed {
    // MARK: - ST1, ST2: Gate zu, Schalter aus

    @Test func st1GateZuMitBehauptungLaeuftWoertlichDenHeutigenWeg() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        let filmClaim = claim(in: world)
        try await play(world, "11", .vod, claim: filmClaim, gateOpen: false)
        #expect(try fields(world, "11") == .none)
        try await play(world, "11", .vod, position: 5900, claim: filmClaim, gateOpen: false)
        #expect(try world.progressIDs().isEmpty, "ein Film wird ab 95 % gelöscht wie heute")

        let xtream = try xtreamWorld()
        let episode = claim(episode: "501", parent: "P1", in: xtream)
        try await play(xtream, "501", .series, claim: episode, gateOpen: false)
        try await finish(xtream, "501", claim: episode, gateOpen: false)
        #expect(try fields(xtream, "501") == .none)
    }

    @Test func st1ZaehltKeinenKatalogzugriffBeiGeschlossenemGate() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        let proofs = DeckReadCounter()
        let filmClaim = claim(in: world)
        try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(proofStarted: { proofs.hit() })) {
            try await play(world, "11", .vod, claim: filmClaim, gateOpen: false)
        }
        #expect(proofs.value == 0)
    }

    @Test func st2SchalterAusStempeltNichtUndLoeschtDenFilm() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        let filmClaim = claim(in: world)
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: TitleGroupingUserSetting.key) as? Bool
        TitleGroupingUserSetting.setEnabled(false)
        defer {
            if let previous { TitleGroupingUserSetting.setEnabled(previous) } else {
                TitleGroupingUserSetting.reset()
            }
        }
        try await play(world, "11", .vod, claim: filmClaim)
        #expect(try fields(world, "11") == .none)
        try await play(world, "11", .vod, position: 5900, claim: filmClaim)
        #expect(try world.progressIDs().isEmpty, "ohne Ziel der Fabrik wird wie heute gelöscht")
    }

    // MARK: - ST3 bis ST6: Film

    @Test func st3FilmAnkerBestaetigtStempeltNurDieKennung() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        try await play(world, "11", .vod, position: 100, claim: claim(in: world))
        #expect(try fields(world, "11") == Fields(key: world.key, season: nil, episode: nil, parent: nil))
        #expect(try position(world, "11") == 100, "der Fortschritt selbst wird gespeichert")
    }

    @Test func st3bGestempelteZeilenBraucheKeinenKatalogzugriffMehr() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        let filmClaim = claim(in: world)
        let proofs = DeckReadCounter()
        try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(proofStarted: { proofs.hit() })) {
            try await play(world, "11", .vod, position: 100, claim: filmClaim)
            try await play(world, "11", .vod, position: 200, claim: filmClaim)
            try await play(world, "11", .vod, position: 300, claim: filmClaim)
        }
        #expect(proofs.value == 1, "ein Film braucht weder Staffel noch Folge: nach dem ersten Stempel kein Nachweis mehr")
        #expect(try position(world, "11") == 300)
    }

    @Test func st4AnkerTraegtEineAndereKennung() async throws {
        let world = try TitleWorld()
        try world.channel("11", key: "t:anderer")
        try await play(world, "11", .vod, position: 100, claim: claim(in: world))
        #expect(try fields(world, "11") == .none)
        #expect(try position(world, "11") == 100)
    }

    @Test func st5StempelDerArtIstAlt() async throws {
        let world = try TitleWorld(stamped: false)
        try world.channel("11")
        try await play(world, "11", .vod, claim: claim(in: world))
        #expect(try fields(world, "11") == .none)
    }

    @Test func st6MarkerOderStempelWechseltInDerKlammer() async throws {
        let filmWorld = { () throws -> TitleWorld in
            let world = try TitleWorld()
            try world.channel("11")
            return world
        }
        // Marker unstet: jede Lesung ein anderer Wert, nach drei Versuchen kein Nachweis.
        let unstable = try filmWorld()
        let reads = DeckReadCounter()
        try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(generationReader: { _, _ in
            reads.hit()
            return UUID()
        })) {
            try await play(unstable, "11", .vod, claim: claim(in: unstable))
        }
        #expect(try fields(unstable, "11") == .none)
        #expect(reads.value >= 2)

        // Stempel kippt zwischen Anker und Nachlesen.
        let flipped = try filmWorld()
        let container = flipped.container
        let source = flipped.source
        try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(afterAnchor: {
            let context = ModelContext(container)
            let metas = (try? context.fetch(FetchDescriptor<CachedSourceMeta>())) ?? []
            for meta in metas where meta.sourceID == source { meta.setTitleKeyVersion(0, for: .vod) }
            try? context.save()
        })) {
            try await play(flipped, "11", .vod, claim: claim(in: flipped))
        }
        #expect(try fields(flipped, "11") == .none, "ein Stempel, der in der Lesung abweicht, belegt nichts")
        #expect(try position(flipped, "11") == 100)

        // Kontrolle: stabil heißt Stempel.
        let stable = try filmWorld()
        try await play(stable, "11", .vod, claim: claim(in: stable))
        #expect(try fields(stable, "11").key == stable.key)
    }

    // MARK: - ST9: vorbelegt und Duplikate

    @Test func st9VorbelegteZeileBleibtUndLeereDuplikateWerdenJeZeileGefuellt() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        try world.progress("11", kind: .vod)
        try world.progress("11", kind: .vod)
        try await play(world, "11", .vod, claim: claim(in: world))
        let rows = try world.progressRows().filter { $0.streamID == "11" }
        #expect(rows.count == 2 && rows.allSatisfy { $0.titleKey == world.key }, "beide Duplikate gefüllt")

        let prefilled = try TitleWorld()
        try prefilled.channel("11")
        try prefilled.progress("11", kind: .vod, key: prefilled.key)
        let proofs = DeckReadCounter()
        try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(proofStarted: { proofs.hit() })) {
            try await play(prefilled, "11", .vod, claim: claim(in: prefilled, key: prefilled.key))
        }
        #expect(proofs.value == 0, "eine vollständige Zeile braucht keinen Katalogzugriff")
        #expect(try fields(prefilled, "11").key == prefilled.key)
    }

    // MARK: - ST8: Sperre greift

    @Test func st8GestempeltAberImLeserUnsichtbarWennGesperrt() async throws {
        let world = try TitleWorld()
        try world.channel("11", group: "Frei")
        try world.channel("12", group: "Gesperrt")
        try await play(world, "12", .vod, position: 3000, claim: claim(film: "12", in: world))
        #expect(try fields(world, "12").key == world.key, "die eigene Zeile wird auch in der gesperrten Fassung gestempelt")
        let repository = ChannelCacheRepository.make(modelContainer: world.container)
        let entry = TitleEntryRef.film(sourceID: world.source, streamID: "11")
        let open = try await TitleGroupingReadGate.$testOverride.withValue(true) {
            try await repository.titleStand(entry: entry, locks: .off, userEnabled: true)
        }
        if case .foreign(let snapshot) = open.title { #expect(snapshot.streamID == "12") } else { Issue.record("freier Fremdstand erwartet") }
        let locked = try await TitleGroupingReleaseGate.$testOverride.withValue(true) {
            try await repository.titleStand(entry: entry, locks: world.locked(["Gesperrt"]), userEnabled: true)
        }
        #expect(locked == .own, "unter der Sperre ist der gestempelte Stand unsichtbar")
    }

    // MARK: - ST10, ST11, ST12

    @Test func st10ResetLaeuftSchreibtNichts() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        let filmClaim = claim(in: world)
        let gate = ActivityQuiesce()
        gate.engage()
        try await TitleGroupingReleaseGate.$testOverride.withValue(true) {
            try await ActivityQuiesce.$current.withValue(gate) {
                await #expect(throws: ActivityQuiesced.self) {
                    try await world.progressRepository().record(
                        streamID: "11", sourceID: world.source, kind: .vod, position: 100, duration: 6000, title: filmClaim
                    )
                }
            }
        }
        #expect(try world.progressRows().isEmpty, "weder Fortschritt noch Stempel")
    }

    @Test func st11QuellenloeschungVorDemTorSchreibtNichts() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        let filmClaim = claim(in: world)
        _ = try await SourceRepository.make(modelContainer: world.container).delete(id: world.source)
        await #expect(throws: (any Error).self) {
            try await play(world, "11", .vod, claim: filmClaim)
        }
        #expect(try world.progressRows().isEmpty)
    }

    @Test func st11bQuellenloeschungNachDemTorLaesstKeineZeileStehen() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        try await play(world, "11", .vod, claim: claim(in: world))
        #expect(try fields(world, "11").key == world.key)
        _ = try await SourceRepository.make(modelContainer: world.container).delete(id: world.source)
        #expect(try world.progressRows().isEmpty, "die gestempelte Zeile wird mit der Quelle gelöscht")
    }

    @Test func st12NachweisWirftFortschrittGespeichertKeinStempel() async throws {
        let world = try TitleWorld()
        try world.channel("11")
        try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(generationReader: { _, _ in throw StampProofFailure() })) {
            try await play(world, "11", .vod, position: 123, claim: claim(in: world))
        }
        #expect(try fields(world, "11") == .none)
        #expect(try position(world, "11") == 123)
    }

    @Test func st14DownloadOhneKatalogzeileStempeltNichts() async throws {
        let world = try TitleWorld()
        let filmClaim = claim(in: world)
        try await play(world, "11", .vod, position: 100, claim: filmClaim)
        #expect(try fields(world, "11") == .none, "ohne Katalogzeile kein Anker")
        #expect(try position(world, "11") == 100)
    }

    // MARK: - A14: Katalogzugriffe je Tick, getrennt nach Fall

    @Test func a14GestempelteUndDauerhaftNichtBelegbareZeilenWerdenGetrenntGezaehlt() async throws {
        let ticks = 10
        // Gestempelt (Film): ein Nachweis im ganzen Leben der Zeile, danach null je Tick.
        let stamped = try TitleWorld()
        try stamped.channel("11")
        let stampedProofs = DeckReadCounter()
        let filmClaim = claim(in: stamped)
        try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(proofStarted: { stampedProofs.hit() })) {
            for tick in 1...ticks { try await play(stamped, "11", .vod, position: Double(tick), claim: filmClaim) }
        }
        #expect(stampedProofs.value == 1)

        // Dauerhaft nicht belegbar (Katalogzeile fehlt): Jeder Tick wiederholt den Nachweis. Das ist der gemessene Preis,
        // keine Zusage von null Zugriffen (A14).
        let unprovable = try TitleWorld()
        let unprovableProofs = DeckReadCounter()
        let unprovableClaim = claim(in: unprovable)
        try await WatchProgressRepository.TitleStampProbe.$current.withValue(.init(proofStarted: { unprovableProofs.hit() })) {
            for tick in 1...ticks { try await play(unprovable, "11", .vod, position: Double(tick), claim: unprovableClaim) }
        }
        #expect(unprovableProofs.value == ticks)
        #expect(try fields(unprovable, "11") == .none)
    }
    }
}
