import SwiftData
import Testing
import UIKit
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-3c: Die Favoriten-Übersicht zeigt die gefaltete Liste des letzten Reihenbaus nur
/// bei **gleicher Erfassung**. Jede Aussage: erst ein veröffentlichter Aufbau (Übersicht zeigt `["c", "b"]`), dann hält
/// `holdStarts` jeden folgenden Aufbau an seinem Start an (er kann nichts veröffentlichen), dann ändert sich genau ein
/// Zustand darunter, und die Übersicht muss den heutigen Weg zeigen (ungebündelt, aber richtig) statt der veralteten Liste.
/// Katalog: a und b sind zwei Fassungen desselben Titels („Moonlit Platform“), c ein anderer Titel. Ohne Betriebsart und
/// ohne Faltung stehen die Favoriten als `["c", "a", "b"]` da (neueste zuerst).
@MainActor
@Suite(.serialized) struct HomeFavoriteOverviewHostedTests {
    private let stale = ["c", "b"]
    private let unfolded = ["c", "a", "b"]

    /// Die Startseite im `NavigationStack`, die Übersicht offen, die Liste gefaltet — und jeder weitere Aufbau angehalten.
    private func openedBed(pin: Bool = false) async throws -> HomeBed {
        let bed = try await HomeBed(gateOpen: true, stack: true, pin: pin)
        guard let rebuild = await bed.waitPublished() else {
            bed.tearDown()
            throw OverviewBedError.noBuild
        }
        await bed.waitQuiet()
        rebuild.openOverview()
        // Auf die gefaltete Liste warten (Ereignis je Auswertung): Ein Reihenbau kann kurz nach dem ersten veröffentlichten
        // folgen, und die Übersicht zeigt bis dahin den Basisweg.
        await bed.waitOverviewShows(stale)
        guard bed.overviewIDs == stale else {
            bed.tearDown()
            throw OverviewBedError.notFolded(bed.overviewIDs)
        }
        bed.holdStarts = true
        return bed
    }

    private enum OverviewBedError: Error { case noBuild, notFolded([String]) }

    /// W1: Der Nutzerschalter geht bei offener Übersicht aus (Einstellungen und zurück): Basisweg, nicht die alte Liste.
    @Test func w1TheSwitchTurnedOffShowsTheBaseListAtOnce() async throws {
        let bed = try await openedBed()
        defer { bed.tearDown() }
        let shown = await bed.overviewAfter { TitleGroupingUserSetting.setEnabled(false) }
        #expect(shown == unfolded)
    }

    /// W2: Das Lese-Tor geht zu (Debug-Öffner): Basisweg. Der Stempel trägt ohne Betriebsart gar keinen Wert (`nil`), und `nil`
    /// ist nie gleich einem Stempel — der Schutz ist strukturell, es gibt keinen Bestandteil, dessen Entfernen den Test rot machte.
    @Test func w2TheGateClosedShowsTheBaseListAtOnce() async throws {
        let bed = try await openedBed()
        defer { bed.tearDown() }
        let shown = await bed.overviewAfter { TitleGroupingReadGate.setDebugOverride(false) }
        #expect(shown == unfolded)
    }

    /// W3: Ein Favorit wird über die Detailseite entfernt (hier: die Zeile verschwindet aus dem Speicher): Er steht nicht mehr da.
    @Test func w3AStarRemovedViaTheDetailPageIsGoneFromTheOverview() async throws {
        let bed = try await openedBed()
        defer { bed.tearDown() }
        let shown = await bed.overviewAfter {
            let context = bed.container.mainContext
            let rows = (try? context.fetch(FetchDescriptor<FavoriteChannel>())) ?? []
            for row in rows where row.channelStreamID == "b" { context.delete(row) }
            try? context.save()
        }
        #expect(shown == ["c", "a"])
    }

    /// W4: Ein Favorit kommt über die Detailseite hinzu: Er steht da (und die Liste ist nicht die alte).
    @Test func w4AStarAddedViaTheDetailPageShowsUp() async throws {
        let bed = try await openedBed()
        defer { bed.tearDown() }
        let shown = await bed.overviewAfter {
            let context = bed.container.mainContext
            let meta = (try? context.fetch(FetchDescriptor<CachedSourceMeta>()))?.first
            context.insert(CachedChannel(
                streamID: "d", name: "Quiet Orbit", groupTitle: "Frei", kind: .vod, sourceID: bed.sourceID,
                importOrder: 3, generation: meta?.activeChannelGeneration(for: .vod) ?? UUID(), titleKey: "t:2"
            ))
            let favorite = FavoriteChannel(channelStreamID: "d", sourceID: bed.sourceID, kind: .vod)
            favorite.addedAt = Date(timeIntervalSince1970: 400)
            context.insert(favorite)
            try? context.save()
        }
        #expect(shown == ["d", "c", "a", "b"], "die Karten sind die des heutigen Wegs, der neue Stern zuerst")
    }

    /// W5: Der Katalog wird ohne PIN gewechselt (Import oder Aktualisierung): Basisweg, bis der neue Aufbau veröffentlicht.
    @Test func w5ACatalogChangeWithoutAPINShowsTheBaseList() async throws {
        let bed = try await openedBed()
        defer { bed.tearDown() }
        let shown = await bed.overviewAfter { bed.parental.noteCatalogChanged() }
        #expect(shown == unfolded)
    }

    /// W6: Sperre A → B → A (neu sperren, mit der PIN freigeben): Der Sperrstand ist wieder derselbe, der Sperrzähler nicht.
    /// Das ist der **vorübergehende** Zustand (der Aufbau ist angehalten); dass danach wieder gebündelt wird, belegt W6b.
    @Test func w6ALockRoundTripShowsTheBaseList() async throws {
        let bed = try await openedBed(pin: true)
        defer { bed.tearDown() }
        let epochA = bed.parental.lockEpoch
        let shown = await bed.overviewAfter {
            bed.parental.relock()
            _ = await bed.parental.verify(ParentalPIN("1234")!)
        }
        try #require(bed.parental.lockEpoch == epochA, "Voraussetzung: der Sperrstand ist wieder A")
        #expect(shown == unfolded)
    }

    /// W7: Eine Kategorie wird ausgeblendet („Movies EN“ trägt Fassung b): Die alte Liste stimmt nicht mehr.
    @Test func w7AHiddenCategoryDropsTheOldList() async throws {
        let bed = try await openedBed()
        defer { bed.tearDown() }
        let shown = await bed.overviewAfter {
            bed.container.mainContext.insert(HiddenGroup(sourceID: bed.sourceID, kind: .vod, groupTitle: "Movies EN"))
            try? bed.container.mainContext.save()
        }
        #expect(shown == unfolded)
    }

    /// W8: Der Bereich „Filme“ wird ausgeblendet: Die Übersicht zeigt keine Filmkarte mehr.
    @Test func w8AHiddenContentSectionEmptiesTheOverview() async throws {
        let bed = try await openedBed()
        defer {
            ContentSectionVisibility.setVisible(true, for: .films)
            bed.tearDown()
        }
        let shown = await bed.overviewAfter { ContentSectionVisibility.setVisible(false, for: .films) }
        #expect(shown.isEmpty)
    }

    /// W9: Die aktive Quelle wechselt: Die Favoriten der alten Quelle stehen nicht mehr da. Der Quellen-Bestandteil des Stempels
    /// trägt den Test nicht allein (die sichtbare Favoritenmenge ändert sich mit); ihn belegt W10 getrennt (Quelle gelöscht).
    @Test func w9ASourceSwitchDropsTheOldList() async throws {
        let bed = try await openedBed()
        defer { bed.tearDown() }
        let shown = await bed.overviewAfter {
            let other = Source(kind: .xtream, displayName: "Zweite", credentialRef: UUID())
            bed.container.mainContext.insert(other)
            try? bed.container.mainContext.save()
            bed.activeSource.id = other.id
        }
        #expect(shown.isEmpty)
    }

    /// W10: Die aktive Quelle wird gelöscht (ihre Favoritenzeilen bleiben im Speicher, der Join blendet sie aus): Die alte
    /// Liste stimmt nicht mehr, obwohl sich keine Favoritenzeile geändert hat.
    @Test func w10ADeletedSourceDropsTheOldList() async throws {
        let bed = try await openedBed()
        defer { bed.tearDown() }
        let shown = await bed.overviewAfter {
            let context = bed.container.mainContext
            for source in (try? context.fetch(FetchDescriptor<Source>())) ?? [] { context.delete(source) }
            try? context.save()
        }
        #expect(shown.isEmpty)
    }

    /// W6b (Fehlerklasse „Auslöser = Erfassung“): Ein falscher PIN-Versuch hebt den Sperrzähler, ohne den
    /// Sperrstand zu ändern. Der Auslöser trägt den Zähler, also folgt ein Neuaufbau, der die Übersicht unter dem neuen Zähler
    /// faltet. Der Test öffnet die Übersicht **erst nach** diesem Aufbau: Mit offener Übersicht verschwindet die Startseite
    /// (`NavigationStack`-Push, zu einem Zeitpunkt, den der Test nicht bestimmt), und SwiftUI bricht ihren `.task` ab; dann
    /// folgt bis zur Rückkehr kein Aufbau, und die Übersicht zeigt den ungebündelten Weg (das ist richtig, siehe W6). Dass
    /// der Zähler im Auslöser steht, sichert zusätzlich der Test `theTriggerCarriesEveryComponentOfTheCapture`.
    @Test func w6bAWrongPINRebuildsAndTheOverviewIsFoldedAgain() async throws {
        let bed = try await HomeBed(gateOpen: true, stack: true, pin: true)
        defer { bed.tearDown() }
        _ = try #require(await bed.waitPublished())
        let epoch = bed.parental.lockEpoch
        let revision = bed.parental.revision
        _ = await bed.parental.verify(try #require(ParentalPIN("9999")))
        try #require(bed.parental.lockEpoch == epoch, "Voraussetzung: kein Sperrwechsel")
        try #require(bed.parental.revision != revision, "Voraussetzung: der Sperrzähler stieg")
        let rebuild = try #require(await bed.waitPublished(foldedUnderRevision: bed.parental.revision))
        rebuild.openOverview()
        await bed.waitOverviewShows(stale)
        #expect(bed.overviewIDs == stale)
    }

    /// W6c: Dasselbe für A → B → A: Nach dem Aufbau unter dem neuen Zähler ist die Übersicht wieder gebündelt.
    @Test func w6cALockRoundTripIsFoldedAgainAfterTheRebuild() async throws {
        let bed = try await HomeBed(gateOpen: true, stack: true, pin: true)
        defer { bed.tearDown() }
        _ = try #require(await bed.waitPublished())
        let epochA = bed.parental.lockEpoch
        bed.parental.relock()
        _ = await bed.parental.verify(try #require(ParentalPIN("1234")))
        try #require(bed.parental.lockEpoch == epochA, "Voraussetzung: der Sperrstand ist wieder A")
        let rebuild = try #require(await bed.waitPublished(foldedUnderRevision: bed.parental.revision))
        rebuild.openOverview()
        await bed.waitOverviewShows(stale)
        #expect(bed.overviewIDs == stale)
    }
}
#endif
