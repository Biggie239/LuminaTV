#if DEBUG
import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Warum der Leser keine Menge liefert (GF3, GF10).
enum GoneGuard: CaseIterable, Sendable, CustomTestStringConvertible {
    case readGateClosed, switchOff, enforced, lockEverything
    var testDescription: String { "\(self)" }
}

/// B-908 P6-7a (Plan §30.q.7, GF1 bis GF15): Die entfernte Fassung — Leser, Zählnaht und Regel. Jeder Test läuft in den
/// Ankerformen der Bühne (Film, Xtream-Serie, M3U-Serie). Die Suite hängt im seriellen Stamm der Stempel-Suiten: Schreib-Gate und
/// Schalter sind ein Zustand im Prozess.
extension WatchProgressTitleStamp {
    @Suite struct TitleFavoriteGoneReads {
        // MARK: - Die Regel

        @Test(arguments: TitleFavoriteMembershipRule.vectors)
        func gf1OhneMengeIstDieRegelBitgleichZurBestandsmatrix(_ vector: FavoriteRuleVector) async throws {
            let bed = try FavoriteBed()
            let foreign = UUID()
            var ids: [UUID] = []
            for spec in vector.rows {
                ids.append(try bed.favorite(
                    spec.stream, key: spec.key, kind: spec.kind, source: spec.foreignSource ? foreign : nil, seriesKey: spec.seriesKey
                ))
            }
            let deck = try await bed.favoriteDeck()
            let rows = try bed.rows()
            let plain = TitleFavoriteMembership.members(rows: rows, deck: deck).map(\.id)
            #expect(TitleFavoriteMembership.members(rows: rows, deck: deck, gone: .none).map(\.id) == plain)
            let gone = try await GoneRig(wrapping: bed, form: .film).gone(deck)
            #expect(Set(TitleFavoriteMembership.members(rows: rows, deck: deck, gone: gone).map(\.id)) == Set(vector.members.map { ids[$0] }))
        }

        @Test(arguments: TitleForm.allCases)
        func gf2gf6gf7NurDieGesetzteKennungDesTitelsZaehltAufEinemEntferntenAnker(_ form: TitleForm) async throws {
            let rig = try GoneRig(form)
            try rig.removed("90")
            try rig.bed.anchor("91")
            try rig.removed("92", key: "t:fremd")
            let deck = try await rig.deck()
            let gone = try await rig.gone(deck)
            #expect(rig.ids(gone) == ["90"], "GF6 leere und GF7 fremde Kennung zählen nicht")
            #expect(try rig.members(deck, gone) == ["90"])
            #expect(try rig.members(deck, .none) == [], "ohne Menge ist ein entfernter Anker nie Mitglied (D4)")
        }

        @Test(arguments: TitleForm.allCases, [false, true])
        func gf1gf4gf5EineVorhandeneGesperrteOderAusgeblendeteFassungIstNichtEntfernt(_ form: TitleForm, hidden: Bool) async throws {
            let source = UUID()
            let rig = try GoneRig(form, source: source)
            var locks = ContentLockSnapshot.off
            let anchor: String
            if hidden {
                anchor = "13"
                try rig.bed.channel("13", group: form == .directory ? nil : "Versteckt")
                try rig.bed.hide(form == .directory ? "G13" : "Versteckt")
            } else {
                anchor = "12"
                locks = FavoriteBed.locked(versions: ["12"], form: form, source: source)
            }
            try rig.bed.anchor(anchor, key: rig.bed.key)
            let deck = try await rig.deck(locks: locks)
            #expect(!deck.contains(rig.bed.origin(anchor)), "die Fassung steht nicht im freien Deck")
            let gone = try rig.rawRead(deck)
            #expect(gone.applies(to: deck) && gone.isEmpty, "sie hat eine Katalogzeile, ist also nicht entfernt")
            #expect(try rig.members(deck, gone) == [], "Kennung allein genügt nicht: der Anker muss entfernt sein")
        }

        @Test(arguments: TitleForm.allCases)
        func gf12MischzeileAndereArtUndAndereQuelleSindNieEntfernteAnker(_ form: TitleForm) async throws {
            let rig = try GoneRig(form)
            let key = rig.bed.key
            let otherKind: ChannelKind = form == .film ? .series : .vod
            try rig.bed.favorite("90", key: key, kind: form.kind, seriesKey: "serie", group: "G90")
            for (id, kind, source) in [("91", otherKind, UUID?.none), ("92", form.kind, UUID())] {
                if form == .directory {
                    try rig.bed.favorite("", key: key, kind: kind, source: source, seriesKey: "serie", group: "G\(id)")
                } else {
                    try rig.bed.favorite(id, key: key, kind: kind, source: source)
                }
            }
            let deck = try await rig.deck()
            let gone = try await rig.gone(deck)
            #expect(gone.applies(to: deck) && gone.isEmpty)
            #expect(try rig.members(deck, gone) == [])
        }

        // MARK: - Generation und Rückkehr

        @Test(arguments: TitleForm.allCases)
        func gf8EineMengeGehoertNurZuDeckUndKlammerDerselbenGeneration(_ form: TitleForm) async throws {
            let rig = try GoneRig(form)
            try rig.removed("90")
            let deck = try await rig.deck()
            var seam = ChannelCacheRepository.DeckReadProbe()
            let other = UUID()
            seam.generationReader = { _, _ in other }
            #expect(try await rig.gone(deck, seam: seam) == .none, "die Klammer gehört nicht zur Generation des Decks")
            let gone = try await rig.gone(deck)
            let foreign = GoneRig.retagged(deck, generation: other)
            #expect(gone.applies(to: deck) && !gone.applies(to: foreign))
            #expect(try rig.members(foreign, gone) == [], "eine Menge einer anderen Generation macht keinen zum Mitglied")
        }

        @Test(arguments: TitleForm.allCases)
        func gf8bKehrtDieFassungZurueckGiltDerRegulaereWeg(_ form: TitleForm) async throws {
            let rig = try GoneRig(form)
            try rig.removed("90")
            #expect(rig.ids(try await rig.gone(try await rig.deck())) == ["90"])
            try rig.bed.channel("90")
            let deck = try await rig.deck()
            let gone = try await rig.gone(deck)
            #expect(gone.isEmpty && deck.contains(rig.bed.origin("90")))
            #expect(try rig.members(deck, gone) == ["90"], "jetzt über das Deck")
        }

        // MARK: - F-12, Stempel, Heilung, Tore

        @Test(arguments: [false, true])
        func gf11WandertEineM3USerieDannZaehltDieAlteIdentitaetNurOhneZeile(hiddenInstead: Bool) async throws {
            let rig = try GoneRig(.directory)
            try rig.bed.anchor("x", key: rig.bed.key, group: "Alt")
            if hiddenInstead {
                try rig.bed.channel("13", group: "Alt")
                try rig.bed.hide("Alt")
            }
            let deck = try await rig.deck()
            let gone = try await rig.gone(deck)
            #expect(gone.directories.count == (hiddenInstead ? 0 : 1), "ohne Zeile entfernt, mit Zeile (ausgeblendete Gruppe) nicht")
            #expect(try TitleFavoriteMembership.members(rows: rig.bed.rows(), deck: deck, gone: gone).count == (hiddenInstead ? 0 : 1))
        }

        @Test(arguments: TitleForm.allCases, [false, true])
        func gf9EinStempelDerNichtAktuellIstOderWechseltGibtKeineMenge(_ form: TitleForm, duringRead: Bool) async throws {
            let rig = try GoneRig(form)
            try rig.removed("90")
            let deck = try await rig.deck()
            let (container, flip) = (rig.bed.container, FavoriteTestLog())
            if !duringRead { GoneRig.invalidateStamp(form: form, container: container) }
            let probe = TitleFavoriteGoneRead.Probe(read: { step in
                if duringRead, step == .favoriteRows, flip.all.isEmpty {
                    flip.add("flipped")
                    GoneRig.invalidateStamp(form: form, container: container)
                }
            })
            let repository = ChannelCacheRepository.make(modelContainer: container)
            let gone = try await TitleGroupingReadGate.$testOverride.withValue(true) {
                try await TitleFavoriteGoneRead.Probe.$current.withValue(probe) {
                    try await repository.titleFavoriteGone(deck: deck, locks: .off, userEnabled: true)
                }
            }
            #expect(gone == .none)
        }

        @Test func gf15EineOffeneVerzeichnisHeilungGibtKeineMenge() async throws {
            let rig = try GoneRig(.directory)
            try rig.removed("90")
            let deck = try await rig.deck()
            let repository = ChannelCacheRepository.make(modelContainer: rig.bed.container)
            for version in [nil, SeriesGrouping.derivationVersion - 1, SeriesGrouping.derivationVersion] {
                try rig.stampDerivation(version)
                let pending = try await repository.needsSeriesDirectoryHeal(sourceID: rig.bed.source)
                #expect(try TitleFavoriteGoneRead.directoryHealPending(sourceID: rig.bed.source, in: ModelContext(rig.bed.container)) == pending,
                        "beide Fragen gleich (Vertrag)")
                #expect(try await rig.gone(deck).isEmpty == pending, "offene Heilung: keine Menge; sonst der entfernte Anker 90")
            }
            try rig.stampDerivation(SeriesGrouping.derivationVersion)
            let log = FavoriteTestLog()
            let flipper = TitleFavoriteGoneRead.Probe(read: { step in
                if step == .favoriteRows, log.all.isEmpty { log.add("1"); try? rig.stampDerivation(nil) }
            })
            let gone = try await TitleGroupingReadGate.$testOverride.withValue(true) {
                try await TitleFavoriteGoneRead.Probe.$current.withValue(flipper) {
                    try await repository.titleFavoriteGone(deck: deck, locks: .off, userEnabled: true)
                }
            }
            #expect(gone == .none, "die Heilung beginnt mitten in der Lesung")
        }

        @Test(arguments: TitleForm.allCases, GoneGuard.allCases)
        func gf3gf10ToreSchalterUndSperreLiefernKeineMengeUndLesenNichts(_ form: TitleForm, guardCase: GoneGuard) async throws {
            let source = UUID()
            let rig = try GoneRig(form, source: source)
            try rig.removed("90")
            let deck = try await rig.deck()
            let log = FavoriteTestLog()
            let locked = FavoriteBed.locked(versions: ["12"], form: form, source: source)
            let gone = try await rig.gone(
                deck, locks: guardCase == .enforced ? locked : guardCase == .lockEverything ? .lockEverything : .off,
                userEnabled: guardCase != .switchOff, gate: guardCase != .readGateClosed, log: log
            )
            #expect(gone == .none)
            #expect(log.all.isEmpty, "Zählnaht 0: vor der Abfrage entschieden")
        }

        @Test func gf14HundertzwanzigKandidatenWerdenInDreiBloeckenAufgeloest() async throws {
            let rig = try GoneRig(.film)
            for index in 0..<120 { try rig.removed("1\(100 + index)") }
            let deck = try await rig.deck()
            let log = FavoriteTestLog()
            let gone = try await rig.gone(deck, log: log)
            #expect(gone.streams.count == 120)
            #expect(log.all.filter { $0 == "streamBlock" }.count == 3, "Blöcke zu 50, nie ein Abruf ohne Blöcke: \(log.all)")
            #expect(log.all.filter { $0 == "favoriteRows" }.count == 1)
        }
    }
}
#endif
