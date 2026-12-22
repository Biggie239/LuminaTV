import Foundation
import SwiftData
import Testing
@testable import IPTVModels
@testable import IPTVPlayer_iOS
@testable import IPTVSync

#if DEBUG
/// B-908 P6-7c-2b (Plan §30.r.5.1 „Startseite“, §30.r.11 VH2, VH4, VH5, GH1, GH2): die Favoriten der Startseite mit **entfernten Fassungen**
/// an der echten Startseite (Prüfnaht `HomeTitleListProbe`, Schreib-Tor über `writeGate`, Gruppenlesung über `groupRead`). Katalog
/// (erfunden): „Moonlit Platform“ (a, b), „Quiet Orbit“ (c), „Orbit Gate“ (y, nicht favorisiert); Favoriten c, a, b sowie die entfernten
/// Zeilen `z` (Orbit Gate) und `zc` (Quiet Orbit). Jede Aussage hängt an Quittungen und Zählern, nie an Fristen.
@MainActor
@Suite(.serialized) struct HomeFavoriteGoneHostedTests {
    private struct Boom: Error {}

    private func cards(_ rebuild: HomeTitleListProbe.Rebuild) -> [String] { ids(rebuild.favoriteCards) }
    private func ids(_ cards: [String]) -> [String] { cards.map { String($0.split(separator: "|").last ?? "") } }
    private let closed = TitleGroupingReleaseGate.Snapshot(isOpen: false, generation: 0)
    private let open = TitleGroupingReleaseGate.Snapshot(isOpen: true, generation: 0)

    /// GH1: Schreib-Tor offen: „Orbit Gate“ steht als Karte seiner vorhandenen Fassung `y` in der Reihe, an der Stelle des Sterns der
    /// entfernten Zeile (400 = oben); „Quiet Orbit“ bleibt eine Karte (die entfernte Zeile `zc` ist nur Mitglied und rückt es nach hinten).
    /// Die Lesung ist **eine** je (Quelle, Art) und deckelt ihre Karten auf die ersten Plätze der Reihe.
    @Test func gh1AGoneOnlyTitleIsACardInTheRail() async throws {
        let bed = try await HomeBed(gateOpen: true, gone: true, writeGateOpen: true, deadRows: 45)
        defer { bed.tearDown() }
        let rebuild = try #require(await bed.waitPublished())
        #expect(cards(rebuild) == ["y", "b", "c"], "tote Sterne (45 neuere ohne Kennung) belegen keinen Platz")
        await bed.waitQuiet()
        let started = HomeRebuildProbe.startedIdentities[bed.sceneID]?.count ?? 0
        #expect(!bed.groupReads.isEmpty && bed.groupReads.count <= started, "höchstens eine Lesung je Reihenbau und Gruppe, trotz 45 toter Zeilen")
        #expect(bed.groupReads.allSatisfy { $0.demand == .cards(limit: HomeContent.favoritesRailLimit) })
    }

    /// VH5 (E49): Schreib-Tor zu: die Basis wie heute (der Weg von P6-3c), und die Startseite liest keine Gruppe (Zählnaht 0).
    @Test func vh5TheClosedWriteGateIsTheBaseAndReadsNothing() async throws {
        let bed = try await HomeBed(gateOpen: true, gone: true, writeGateOpen: false)
        defer { bed.tearDown() }
        let rebuild = try #require(await bed.waitPublished())
        #expect(cards(rebuild) == ["c", "b"])
        #expect(bed.groupReads.isEmpty)
    }

    /// GH1b: Wechselt **nur** das Schreib-Tor, baut die Startseite neu und zeigt die Karte (der Auslöser steht im Schlüssel).
    @Test func gh1bAWriteGateChangeAloneRebuildsTheRail() async throws {
        let bed = try await HomeBed(gateOpen: true, gone: true, writeGateOpen: false)
        defer { bed.tearDown() }
        let first = try #require(await bed.waitPublished())
        #expect(cards(first) == ["c", "b"])
        await bed.waitQuiet()
        let count = bed.rebuilds.count
        bed.writeGate = open
        await bed.redraw()
        let second = try #require(await bed.waitPublished(after: count))
        #expect(cards(second) == ["y", "b", "c"])
    }

    /// GH2 (L-28): Unter greifender Sperre liest die Startseite keine Gruppe und zeigt keine entfernte Fassung.
    @Test func gh2UnderALockThereIsNoGonePart() async throws {
        let bed = try await HomeBed(gateOpen: true, pin: true, gone: true, writeGateOpen: true)
        defer { bed.tearDown() }
        let first = try #require(await bed.waitPublished())
        #expect(cards(first) == ["y", "b", "c"], "Voraussetzung: ohne Sperre steht die Karte da")
        await bed.waitQuiet()
        let count = bed.rebuilds.count
        let pin = try #require(ParentalPIN("1234"))
        #expect(await bed.parental.verify(pin) == .verified)
        #expect(await bed.parental.closeLock(
            group: HiddenGroupKey(sourceID: bed.sourceID, kind: .vod, groupTitle: "Movies EN"), isRecognized: false
        ))
        bed.parental.relock()
        let locked = try #require(await bed.waitPublished(foldedUnderRevision: bed.parental.revision))
        #expect(bed.rebuilds.count > count)
        #expect(cards(locked) == ["c", "a"], "nur, was der Katalog ohnehin freigibt")
        #expect(bed.groupReads.allSatisfy { !$0.locks.isEnforcing }, "keine Gruppenlesung unter greifender Sperre")
    }

    /// VH2 (E46): Ist die entfernte Seite einer Lesung nicht ganz gelesen (Lesefehler, Budget, nicht gelesen), gilt nur der eigene Stand der
    /// Gruppe: keine Karte „nur entfernt“, auch wenn die Lesung welche enthielte.
    @Test(arguments: [TitleFavoriteGroupReading.Gone.failed(.read), .failed(.budget), .notRead])
    func vh2AGroupWithoutTheWholeGonePartHasNoGoneCard(gone: TitleFavoriteGroupReading.Gone) async throws {
        let bed = try await HomeBed(gateOpen: true, gone: true, writeGateOpen: true, parkStarts: true)
        defer { bed.tearDown() }
        bed.groupRead = { [bed] request in
            let real = try await bed.realRead(request)
            return TitleFavoriteGroupReading(
                star: real.star, stand: real.stand, listing: real.listing, rowIdentities: real.rowIdentities,
                representatives: real.representatives, titles: real.titles, cardIdentities: real.cardIdentities, gone: gone
            )
        }
        await bed.unpark()
        let rebuild = try #require(await bed.waitPublished())
        #expect(cards(rebuild) == ["c", "b"])
    }

    /// R36: Ein Lesefehler der Gruppe lässt ihren Gone-Anteil weg (der Aufbau steht trotzdem); ein Abbruch beendet den Aufbau ohne
    /// Veröffentlichung.
    @Test func r36AnErrorDropsTheGonePartAndACancellationEndsTheBuild() async throws {
        let failing = try await HomeBed(gateOpen: true, gone: true, writeGateOpen: true, parkStarts: true)
        defer { failing.tearDown() }
        failing.groupRead = { _ in throw Boom() }
        await failing.unpark()
        #expect(cards(try #require(await failing.waitPublished())) == ["c", "b"])
        let cancelled = try await HomeBed(gateOpen: true, gone: true, writeGateOpen: true, parkStarts: true)
        defer { cancelled.tearDown() }
        cancelled.groupRead = { _ in throw CancellationError() }
        await cancelled.unpark()
        let last = try #require(await cancelled.waitAllRebuilt())
        #expect(!last.published, "ein Abbruch veröffentlicht nichts")
    }

    /// ÜV1-Klasse an der Startseite: Ändert sich der Schlüssel (hier das Schreib-Tor) **während** der Lesung, gehört die Antwort einem
    /// ersetzten Auftrag: weder die Lesung noch ein später Fehler setzt etwas, der Aufbau veröffentlicht **nichts** (auch keine Basis aus dem
    /// alten Auftrag); der Nachfolger kommt aus dem Schlüssel (Neuzeichnen) und zeigt die Basis.
    @Test(arguments: [false, true])
    func aReplacedRunSetsNothing(failsLate: Bool) async throws {
        let bed = try await HomeBed(gateOpen: true, gone: true, writeGateOpen: true, parkStarts: true)
        defer { bed.tearDown() }
        bed.groupRead = { [bed] request in
            let real = try await bed.realRead(request)
            bed.replaceRun { bed.writeGate = closed }
            if failsLate { throw Boom() }
            return real
        }
        await bed.unpark()
        let replaced = try #require(await bed.waitReplacedRuns())
        #expect(
            replaced.allSatisfy { !$0.published },
            "die Lesung unter dem alten Schlüssel zählt nicht, der ersetzte Lauf veröffentlicht nichts"
        )
        let count = bed.rebuilds.count
        await bed.unpark()
        await bed.redraw()
        #expect(cards(try #require(await bed.waitPublished(after: count))) == ["c", "b"])
    }

    /// L-48-Klasse: Sperrt sich die Sitzung **während** der Lesung wieder, endet der Aufbau (nichts veröffentlicht); der Nachfolger unter
    /// Sperre zeigt keine entfernte Fassung.
    @Test func aLockDuringTheReadEndsTheBuild() async throws {
        let bed = try await HomeBed(gateOpen: true, pin: true, gone: true, writeGateOpen: true)
        defer { bed.tearDown() }
        let pin = try #require(ParentalPIN("1234"))
        #expect(await bed.parental.verify(pin) == .verified)
        _ = try #require(await bed.waitPublished(foldedUnderRevision: bed.parental.revision))
        await bed.waitQuiet()
        var pending: Range<Int>?
        bed.groupRead = { [bed] request in
            let real = try await bed.realRead(request)
            if pending == nil, !Task.isCancelled {
                pending = bed.parkFollowingStarts()
                bed.parental.relock()
            }
            return real
        }
        var count = bed.rebuilds.count
        #expect(await bed.parental.closeLock(
            group: HiddenGroupKey(sourceID: bed.sourceID, kind: .vod, groupTitle: "Movies EN"), isRecognized: false
        ))
        // Ein überholter Entdecken-Aufbau kann schon vor dem Sperren quittieren.
        while pending == nil {
            _ = try #require(await bed.waitRebuilt(after: count))
            count = bed.rebuilds.count
        }
        // Der Leser ist noch in der Prüfnaht. Er gehört zwingend zu den offenen
        // Aufbauten. Auch wenn ein anderer zuerst quittiert, müssen ALLE verwerfen.
        let outstanding = try #require(pending)
        try #require(!outstanding.isEmpty)
        for index in outstanding {
            let receipt = try #require(await bed.waitRebuilt(after: index))
            #expect(!receipt.published, "die Sperre griff während der Lesung")
        }
        await bed.unpark()
        let locked = try #require(await bed.waitPublished(foldedUnderRevision: bed.parental.revision))
        #expect(!cards(locked).contains("y"))
    }

    /// VH4: Schließt sich das Schreib-Tor, **nachdem** der Aufbau die Karte „nur entfernt“ veröffentlicht hat (zwischen den Durchgängen,
    /// beim Vorwärmen oder bei jedem späteren Lesen), zeigt die Ansicht sie sofort nicht mehr, ohne dass ein neuer Aufbau veröffentlicht
    /// ist: Alle Leser gehen über `shownRailData` und damit über den gehaltenen Wert unter Schlüssel und Epoche.
    @Test func vh4AGateClosingAfterThePublishHidesTheGoneCardAtOnce() async throws {
        let bed = try await HomeBed(gateOpen: true, gone: true, writeGateOpen: true)
        defer { bed.tearDown() }
        await bed.waitQuiet()
        let rebuild = try #require(bed.rebuilds.last)
        #expect(ids(rebuild.shownFavoriteCards()) == ["y", "b", "c"], "Voraussetzung: sie steht da")
        bed.holdStarts = true
        bed.writeGate = closed
        // Derselbe synchrone Leser wie in der Ansicht, noch vor jedem möglichen Nachlauf.
        #expect(rebuild.currentStamp()?.writeGate == closed)
        #expect(ids(rebuild.shownFavoriteCards()) == ["b", "c"], "ohne die Karte „nur entfernt“, die übrigen Karten bleiben")
    }

    /// GH1c: Die Übersicht zeigt dieselbe Karte „nur entfernt“; legt sich das Schreib-Tor um, gilt der gespeicherte Übersichtsteil nicht
    /// mehr (Erfassung mit Tor): Basisweg ohne die Karte, bevor ein neuer Aufbau veröffentlicht ist.
    @Test func gh1cTheOverviewShowsTheGoneCardAndDropsItWhenTheGateCloses() async throws {
        let bed = try await HomeBed(gateOpen: true, stack: true, gone: true, writeGateOpen: true)
        defer { bed.tearDown() }
        let rebuild = try #require(await bed.waitPublished())
        await bed.waitQuiet()
        rebuild.openOverview()
        await bed.waitOverviewShows(["y", "b", "c"])
        #expect(bed.overviewIDs == ["y", "b", "c"], "bei offenem Tor steht die Karte in der Übersicht")
        bed.holdStarts = true
        bed.writeGate = closed
        await bed.redraw()
        await bed.waitOverviewShows(["c", "a", "b"])
        #expect(bed.overviewIDs == ["c", "a", "b"], "Tor zu: der gespeicherte Teil mit der Karte gilt nicht mehr")
    }
}
#endif
