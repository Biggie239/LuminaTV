import SwiftData
import Testing
import UIKit
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-3c (Plan §30.d HF2 bis HF4, F-16): die echte Startseite (`HomeContent`) im Host mit der Prüfnaht
/// `HomeTitleListProbe`. Jede Aussage hängt an Quittungen und Starts des Aufbaus, nie an Fristen.
@MainActor
@Suite(.serialized) struct HomeTitleListHostedTests {
    /// HF3: Katalogwechsel ohne PIN startet einen neuen Reihenbau — der Katalogzähler steht auch ohne Sperre im Auslöser.
    /// Rot, wenn `titleList` im Fingerabdruck fehlt (oder der Zähler nur unter Sperre zählt).
    @Test func hf3ACatalogChangeWithoutAPINStartsANewRebuild() async throws {
        let bed = try await HomeBed(gateOpen: true)
        defer { bed.tearDown() }
        let first = try #require(await bed.waitPublished())
        #expect(first.isGrouping)
        await bed.settle()
        bed.parental.noteCatalogChanged()
        await bed.waitStart(containing: "catalogEpoch: 1")
        let startsBefore = (HomeRebuildProbe.startedIdentities[bed.sceneID] ?? []).count
        #expect(startsBefore >= 2, "ein zweiter Aufbau ist gestartet")
    }

    /// HF3 (Gegenprobe): Tor zu — derselbe Katalogwechsel startet **keinen** Aufbau (`titleList` ist `nil`, kein
    /// zusätzlicher Lauf). Die Grenze ist ein **Ereignis**, keine Zahl von Schleifenrunden: Nach dem Katalogwechsel setzt der
    /// Test einen zweiten, gewollten Auslöser (Zähler der Bereichs-Sichtbarkeit) und wartet auf den dadurch gestarteten
    /// Aufbau. Hätte der Katalogwechsel einen eigenen Aufbau gestartet, stünde er vor diesem (zwei neue Starts) oder trüge
    /// `catalogEpoch: 1` in der Kennung; beides ist hier ausgeschlossen.
    @Test func hf3TheGateClosedStartsNoRebuildOnACatalogChange() async throws {
        let bed = try await HomeBed(gateOpen: false)
        let revisionBefore = UserDefaults.standard.object(forKey: HomeSectionVisibility.revisionKey)
        defer {
            if let revisionBefore { UserDefaults.standard.set(revisionBefore, forKey: HomeSectionVisibility.revisionKey) } else {
                UserDefaults.standard.removeObject(forKey: HomeSectionVisibility.revisionKey)
            }
            bed.tearDown()
        }
        let first = try #require(await bed.waitPublished())
        #expect(!first.isGrouping)
        await bed.settle()
        let startsBefore = (HomeRebuildProbe.startedIdentities[bed.sceneID] ?? []).count
        bed.parental.noteCatalogChanged()
        let revision = UserDefaults.standard.integer(forKey: HomeSectionVisibility.revisionKey)
        UserDefaults.standard.set(revision + 1, forKey: HomeSectionVisibility.revisionKey)
        await bed.waitStarts(startsBefore + 1)
        let starts = HomeRebuildProbe.startedIdentities[bed.sceneID] ?? []
        #expect(starts.count == startsBefore + 1, "genau der gewollte Auslöser hat einen Aufbau gestartet")
        #expect(starts.last.map { !$0.contains("catalogEpoch") } == true, "der Katalogzähler steht ohne Betriebsart nicht in der Kennung")
    }

    /// HF4: Der Nutzerschalter geht bei offener Startseite aus: ein neuer Reihenbau, ohne Betriebsart (Basis). Rot, wenn
    /// der `@AppStorage`-Wecker fehlt (die Seite zeichnet sich nicht neu, der Schlüssel bleibt).
    @Test func hf4TheUserSwitchTurnedOffRebuildsWithoutAMode() async throws {
        let bed = try await HomeBed(gateOpen: true)
        defer { bed.tearDown() }
        let first = try #require(await bed.waitPublished())
        #expect(first.isGrouping)
        let count = bed.rebuilds.count
        TitleGroupingUserSetting.setEnabled(false)
        await bed.waitStart(containing: "titleList: nil")
        let second = try #require(await bed.waitPublished(after: count))
        #expect(!second.isGrouping, "der neue Aufbau läuft ohne Betriebsart")
    }

    private func cardIDs(_ rebuild: HomeTitleListProbe.Rebuild, bed: HomeBed) -> [String] {
        rebuild.favoriteCards.map { String($0.split(separator: "|").last ?? "") }
    }

    /// HF2: Tor auf: eine Karte je Titel in der Reihe, der Vertreter ist die Fassung mit dem frühesten Stern (b, 100) und
    /// steht an dessen Stelle; Tor zu: drei Karten wie heute. Der Tipp setzt das Ziel dieser Karte (eigene Werte).
    @Test func hf2OneCardPerTitleInTheRailAndTheTapOpensTheRepresentative() async throws {
        let bed = try await HomeBed(gateOpen: true)
        defer { bed.tearDown() }
        let rebuild = try #require(await bed.waitPublished())
        #expect(cardIDs(rebuild, bed: bed) == ["c", "b"])
        let card = try #require(rebuild.favoriteCards.first { $0.hasSuffix("|b") })
        rebuild.tap(card)
        #expect(rebuild.targets().movie == "b", "die Karte zeigt und öffnet ihre eigene Fassung")
        #expect(bed.selected.last?.0 == card && bed.selected.last?.1.movie == "b")
    }

    @Test func hf2TheGateClosedShowsEveryVersionAsToday() async throws {
        let bed = try await HomeBed(gateOpen: false)
        defer { bed.tearDown() }
        let rebuild = try #require(await bed.waitPublished())
        #expect(cardIDs(rebuild, bed: bed) == ["c", "a", "b"])
        #expect(bed.anchorCalls.isEmpty, "ohne Betriebsart kein Ankerabruf")
    }

    /// HF2/F-16: Die Übersicht zeigt dieselben Karten und faltet **nicht im body**: Jede weitere Auswertung der Übersicht
    /// kostet keinen Ankerabruf (Zählwert „Blocklauf je Auswertung der Übersicht“ = 0).
    @Test func hf2TheOverviewShowsOneCardPerTitleAndRunsNoBlockPerEvaluation() async throws {
        let bed = try await HomeBed(gateOpen: true, stack: true)
        defer { bed.tearDown() }
        let rebuild = try #require(await bed.waitPublished())
        await bed.waitQuiet()
        // Jeder Aufbau ruft die Anker genau je einmal je (Quelle, Art): Ankerabrufe = Abrufe je Aufbau × gestartete Aufbauten.
        let starts = (HomeRebuildProbe.startedIdentities[bed.sceneID] ?? []).count
        let perBuild = bed.anchorCalls.count / max(starts, 1)
        try #require(perBuild >= 1 && bed.anchorCalls.count == perBuild * starts, "der Reihenbau hat die Anker gerufen")
        rebuild.openOverview()
        await bed.waitOverview(count: 1)
        #expect(bed.overviews.last.map { $0.map { String($0.split(separator: "|").last ?? "") } } == ["c", "b"])
        await bed.settle()
        let startsNow = (HomeRebuildProbe.startedIdentities[bed.sceneID] ?? []).count
        #expect(bed.anchorCalls.count == perBuild * startsNow, "keine Faltung und kein Ankerabruf beim Öffnen oder Auswerten der Übersicht")
    }
}
#endif
