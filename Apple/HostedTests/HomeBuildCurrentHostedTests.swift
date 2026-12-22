import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import IPTVModels
@testable import IPTVPlayer_iOS
@testable import IPTVSync

#if DEBUG
/// B-908 P6-7c-2b, Fehlerklasse „**Ein Aufbau schreibt nur, solange er der aktuelle ist**“: Jede Größe des Auftrags (die Erfassung
/// der Favoriten samt Lese-Epoche) beendet einen Aufbau an **jeder** Wirkstelle (Abfrage, Veröffentlichung, Bilderkette). Die Wirkstellen sind
/// über die Prüfnähte `atSite`, `afterBackground` und `wrote` beobachtbar, nicht nur ihr Ergebnis in der gefilterten Ansicht.
@MainActor
@Suite(.serialized) struct HomeBuildCurrentHostedTests {
    private let closed = TitleGroupingReleaseGate.Snapshot(isOpen: false, generation: 0)

    private func ids(_ cards: [String]) -> [String] { cards.map { String($0.split(separator: "|").last ?? "") } }

    /// Eine ruhige Startseite mit der Karte „nur entfernt“ (`y`); liefert die Quittung des Aufbaus.
    private func quietBed(pin: Bool = false, ownVersion: Bool = false) async throws -> (HomeBed, HomeTitleListProbe.Rebuild) {
        let bed = try await HomeBed(gateOpen: true, pin: pin, gone: true, writeGateOpen: true, ownVersion: ownVersion)
        guard let rebuild = await bed.waitPublished() else {
            bed.tearDown()
            throw Quiet.noBuild
        }
        await bed.waitQuiet()
        return (bed, rebuild)
    }

    private enum Quiet: Error { case noBuild }

    // MARK: Favoritenabdruck

    /// D-24: Wird eine **gespeicherte** Favoritenzeile am Ort geändert (gleiche ID, gleiches Datum: Titelkennung oder Anker), ist das ein
    /// anderer Auftrag: Die Erfassung ändert sich, der Auslöser (`HomeDataChangeID`) trägt sie, und die Karte „nur entfernt“ ist bei
    /// angehaltenem Nachfolger sofort weg.
    @Test(arguments: ["titleKey", "anchor"]) func aFavoriteRowChangedInPlaceIsAnotherRun(change: String) async throws {
        let (bed, rebuild) = try await quietBed()
        defer { bed.tearDown() }
        let before = try #require(rebuild.currentStamp())
        #expect(ids(rebuild.shownFavoriteCards()) == ["y", "b", "c"])
        bed.holdStarts = true
        let context = bed.container.mainContext
        let row = try #require(try context.fetch(FetchDescriptor<FavoriteChannel>()).first { $0.channelStreamID == "z" })
        if change == "titleKey" { row.titleKey = "t:anders" } else { row.channelStreamID = "z9" }
        try context.save()
        await bed.redraw()
        #expect(rebuild.currentStamp() != before)
        #expect(rebuild.changeIDKey() == rebuild.currentStamp(), "der Auslöser trägt die ganze Erfassung")
        #expect(ids(rebuild.shownFavoriteCards()) == ["b", "c"])
    }

    /// Eine **fehlende** Seriengruppe und eine echte Gruppe namens „-“ sind zwei Verzeichnisanker. Wechselt bei gleicher ID,
    /// gleichem Datum und gleicher Serienkennung nur diese Gruppe, ist das ein anderer Auftrag (Erfassung und Auslöser ändern sich).
    @Test func aMissingSeriesGroupIsNotAGroupNamedDash() async throws {
        let (bed, rebuild) = try await quietBed()
        defer { bed.tearDown() }
        let context = bed.container.mainContext
        let row = FavoriteChannel(channelStreamID: "", sourceID: bed.sourceID, kind: .series, seriesKey: "serie-1", seriesGroupTitle: nil)
        context.insert(row)
        try context.save()
        await bed.redraw()
        let before = try #require(rebuild.currentStamp())
        row.seriesGroupTitle = "-"
        try context.save()
        await bed.redraw()
        #expect(rebuild.currentStamp() != before)
        #expect(rebuild.changeIDKey() == rebuild.currentStamp(), "der Auslöser trägt die Änderung")
    }

    // MARK: Jede Größe an der Prüfung

    /// Je Größe des Auftrags: Ein Aufbau, der unter der Erfassung von vorher begann, darf danach nicht mehr schreiben
    /// (`isRailBuildCurrent(_:)`, dieselbe Prüfung an allen Wirkstellen). Quelle, Art (Bereich), Betriebsart, Lese-Tor, Schreib-Tor samt
    /// Generation, Sperrzähler, Katalog, Favoriten, Ausblendung und Quellbestand. Der Import stellt keine Größe der Erfassung dar: Er ändert
    /// die Aufbau-Kennung (`importActive`) und bricht den Task ab.
    @Test(arguments: [
        "source", "section", "switch", "readGate", "writeGate", "writeGateGeneration", "lock", "catalog", "favorite", "hidden", "sources"
    ])
    func everySizeOfTheRunEndsABuild(size: String) async throws {
        let (bed, rebuild) = try await quietBed(pin: true)
        defer {
            ContentSectionVisibility.setVisible(true, for: .films)
            bed.tearDown()
        }
        let before = rebuild.currentStamp()
        #expect(rebuild.isCurrent(before), "Voraussetzung: unverändert gilt der Auftrag")
        try change(size, in: bed)
        await bed.redraw()
        #expect(!rebuild.isCurrent(before), "\(size): ein Aufbau unter der alten Erfassung schreibt nicht mehr")
    }

    /// Ändert die Größe `size` des Auftrags an der Startseite von `bed`.
    private func change(_ size: String, in bed: HomeBed) throws { // swiftlint:disable:this cyclomatic_complexity
        let context = bed.container.mainContext
        switch size {
        case "source":
            let other = Source(kind: .xtream, displayName: "Zweite", credentialRef: UUID())
            context.insert(other)
            try context.save()
            bed.activeSource.id = other.id
        case "section": ContentSectionVisibility.setVisible(false, for: .films)
        case "switch": TitleGroupingUserSetting.setEnabled(false)
        case "readGate": TitleGroupingReadGate.setDebugOverride(false)
        case "writeGate": bed.writeGate = closed
        case "writeGateGeneration": bed.writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: true, generation: 7)
        case "lock": bed.parental.relock()
        case "catalog": bed.parental.noteCatalogChanged()
        case "favorite":
            context.insert(FavoriteChannel(channelStreamID: "neu", sourceID: bed.sourceID, kind: .vod))
            try context.save()
        case "hidden":
            context.insert(HiddenGroup(sourceID: bed.sourceID, kind: .vod, groupTitle: "Movies EN"))
            try context.save()
        default:
            for source in try context.fetch(FetchDescriptor<Source>()) { context.delete(source) }
            try context.save()
        }
    }

    // MARK: Die Wirkstellen

    /// Veröffentlichung: Schließt das Tor **nach** der Faltung und vor der Veröffentlichung, wird nichts veröffentlicht (kein veralteter Zustand
    /// in `railData`, auch wenn die Ansicht ihn filterte).
    @Test func thePublishSiteChecksTheRun() async throws {
        let bed = try await HomeBed(gateOpen: true, gone: true, writeGateOpen: true, parkStarts: true)
        defer { bed.tearDown() }
        bed.atSite = { [bed] site in if site == "publish" { bed.replaceRun { bed.writeGate = closed } } }
        await bed.unpark()
        let replaced = try #require(await bed.waitReplacedRuns())
        #expect(bed.sitesSeen.contains("publish"), "Voraussetzung: die Stelle wurde erreicht")
        #expect(replaced.allSatisfy { !$0.published }, "nach dem Torwechsel wird nichts veröffentlicht")
    }

    /// Bilderkette: Ändert sich der Auftrag nach der Veröffentlichung und vor dem Poster-Lauf (Warten auf die Bühnenbilder), beginnt kein
    /// Poster-Nachschlag für Titel des alten Auftrags.
    @Test func thePosterSiteChecksTheRun() async throws {
        let bed = try await HomeBed(gateOpen: true, gone: true, writeGateOpen: true, parkStarts: true)
        defer { bed.tearDown() }
        bed.passMid = true
        bed.atSite = { [bed] site in if site == "posters" { bed.writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: false, generation: 0) } }
        await bed.unpark()
        _ = try #require(await bed.waitPublished())
        while !bed.sitesSeen.contains("posters") { await bed.settle() }
        #expect(!bed.wrote.contains("posters"), "kein Poster-Nachschlag unter der alten Erfassung")
    }

    /// Abfrage: Ändert sich der Auftrag **während des Wartens** auf das Hintergrund-Repository, beginnt keine Gruppenabfrage mehr.
    @Test func theQuerySiteChecksTheRunBeforeEveryRead() async throws {
        let bed = try await HomeBed(gateOpen: true, gone: true, writeGateOpen: true, parkStarts: true)
        defer { bed.tearDown() }
        bed.afterBackground = { [bed] in bed.replaceRun { bed.writeGate = closed } }
        await bed.unpark()
        let replaced = try #require(await bed.waitReplacedRuns())
        #expect(bed.groupReads.isEmpty, "keine Abfrage unter dem alten Schlüssel")
        #expect(replaced.allSatisfy { !$0.published })
    }

    /// Ein ersetzter Lauf endet (`nil`) und veröffentlicht **keine** Basis aus dem alten Auftrag; sein Nachfolger kommt aus dem Schlüssel
    /// (Neuzeichnen) und zeigt die Basis.
    @Test func aReplacedRunEndsAndItsSuccessorShowsTheBase() async throws {
        let bed = try await HomeBed(gateOpen: true, gone: true, writeGateOpen: true, parkStarts: true)
        defer { bed.tearDown() }
        bed.groupRead = { [bed] request in
            let real = try await bed.realRead(request)
            // Der Nachfolger darf erst nach der Quittung des ersetzten Laufs veröffentlichen.
            bed.replaceRun { bed.writeGate = closed }
            return real
        }
        await bed.unpark()
        let replaced = try #require(await bed.waitReplacedRuns())
        #expect(replaced.allSatisfy { !$0.published }, "der ersetzte Lauf veröffentlicht nichts")
        let count = bed.rebuilds.count
        await bed.unpark()
        await bed.redraw()
        let next = try #require(await bed.waitPublished(after: count))
        #expect(ids(next.favoriteCards) == ["c", "b"])
    }

    // MARK: Jeder Schlüsselwechsel startet einen Aufbau (B-984)

    /// Wechselt der Schlüssel mehrmals im selben Bild, startet der Aufbau für den **letzten** Stand. Mit `.task(id:)` verwarf SwiftUI ab dem
    /// dritten Wechsel jeden weiteren Neustart endgültig: Der laufende Aufbau endete als überholt, und kein Nachfolger kam.
    @Test func severalKeyChangesInOneFrameBuildTheLastState() async throws {
        let (bed, rebuild) = try await quietBed(pin: true)
        defer { bed.tearDown() }
        for _ in 0..<6 {
            bed.parental.noteCatalogChanged()
            await Task.yield()
        }
        let key = String(describing: rebuild.changeIDKey())
        let deadline = ContinuousClock.now + .seconds(5)
        func lastStart() -> String { HomeRebuildProbe.startedIdentities[bed.sceneID]?.last ?? "" }
        while !lastStart().contains(key), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(lastStart().contains(key), "kein Aufbau für den letzten Stand gestartet")
    }

    // MARK: Entdopplung

    /// Die eigene Karte bleibt: Ist die erste freie Fassung eines Titels „nur entfernt“ zugleich eine eigene Karte (fremde gespeicherte
    /// Kennung), steht genau **eine** Karte da, und sie ist die eigene; sie bleibt sichtbar, wenn das Tor schließt und die Karte „nur
    /// entfernt“ ausgeblendet wird (bei angehaltenem Nachfolger).
    @Test func anOwnCardSurvivesTheDeduplicationAndTheGateClosing() async throws {
        let (bed, rebuild) = try await quietBed(ownVersion: true)
        defer { bed.tearDown() }
        #expect(ids(rebuild.shownFavoriteCards()).filter { $0 == "y" }.count == 1)
        bed.holdStarts = true
        bed.writeGate = closed
        await bed.redraw()
        #expect(ids(rebuild.shownFavoriteCards()).filter { $0 == "y" }.count == 1, "die eigene Karte bleibt nach dem Torschluss")
    }

    // MARK: Quelltext

    /// Jede Wirkstelle der Startseite prüft über `isRailBuildCurrent(_:)` den ganzen Auftrag: Keine Prüfung mit der Epoche allein in den
    /// Dateien des Aufbaus der Favoriten-Reihe.
    @Test func noSiteOfTheBuildChecksTheEpochAlone() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for name in ["Shared/HomeScreen+RailData.swift", "Shared/HomeFavoriteGone.swift"] {
            let text = try String(contentsOf: root.appendingPathComponent("Apple/" + name), encoding: .utf8)
            let lines = text.split(separator: "\n")
            let code = lines.map { $0.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "" }
            let alone = code.filter {
                ($0.contains("isRailBuildCurrent(epoch") || $0.contains("isRailBuildCurrent(run.epoch")) && !$0.contains("== run.key")
            }
            #expect(alone.isEmpty,
                    "\(name): nur `isRailBuildCurrent(run)`")
        }
    }
}

/// B-985, Quelltext: welche Stellen über `restartingTask` laufen. Eigene Suite ohne Fenster (die Suite oben baut je Test eines auf).
@MainActor
@Suite struct RestartingTaskSourceTests {
    /// B-985 Teil 2a, Quelltext: Jugendschutz und Listen starten über `restartingTask` (keine Rückkehr zu `.task(id:)`), und ihre Schreibstellen,
    /// die bisher nur den Abbruch kannten, prüfen auch die Laufmarke. Das Verhalten bei vielen Wechseln je Bild belegen die Tests des Modifiers
    /// (`RestartingTaskHostedTests`); an diesen Ansichten ließ sich der verlorene Neustart im Test nicht nachstellen (Nutzerentscheid 2026-12-18).
    @Test func listsAndParentalControlUseRestartingTask() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sites: [(file: String, key: String)] = [
            ("Shared/SettingsDiscoverSection.swift", "loadID) { await loadSelections() }"),
            ("Shared/DiscoverGroupSelectionScreen.swift", "loadID) { await loadGroups() }"),
            ("tvOS/Settings/TVCategorySelectionScreen.swift", "loadID) { await loadGroups() }"),
            ("tvOS/Settings/TVSourceDetailScreen.swift", "startseiteLoadID(for: source))"),
            ("Shared/LiveListScreen.swift", "LiveGroupLoadTaskID("),
            ("Shared/CatalogGridScreen.swift", "CatalogGroupLoadTaskID("),
            ("Shared/SearchScreen.swift", "SearchTaskKey("),
            ("Shared/CatalogHeroHeader.swift", "BuildID("),
            ("Shared/ChannelGroupScreen+Page.swift", "ChannelGroupLoadID("),
            ("Shared/SourceChannelListView.swift", "loadIDs.groups)"),
            ("Shared/SourceChannelListView.swift", "loadIDs.favorites)"),
            ("iOS/DownloadsScreen.swift", "artworkTaskKey)"),
            ("iOS/DownloadsScreen.swift", "LockVerdictKey("),
            ("iOS/ContentOverview/ContentOverviewPage.swift", "LoadKey(job: job"),
            ("tvOS/ContentOverview/TVContentOverviewScreen.swift", "LoadKey(job: job"),
            ("Shared/ParentalControl/ParentalContentGate.swift", "currentLookup)"),
            ("iOS/ContentOverview/LockedChannelsScreen.swift", "LoadKey(isOpen: isOpen"),
            ("tvOS/ContentOverview/TVLockedChannelsScreen.swift", "LoadKey(isOpen: isOpen"),
            ("tvOS/ChannelGroupScreen+TVLayout.swift", "parentalControl.lockEpoch)"),
        ]
        for site in sites {
            let text = try String(contentsOf: root.appendingPathComponent("Apple/" + site.file), encoding: .utf8)
            #expect(text.contains(".restartingTask(id: " + site.key), "\(site.file): \(site.key)")
            #expect(!text.contains(".task(id: " + site.key), "\(site.file): zurück auf .task(id:)")
        }
        // Schreibstellen, die vorher nur den Abbruch prüften (Auswahl der tragenden Stellen).
        let guards: [(file: String, text: String)] = [
            ("Shared/ParentalControl/ParentalContentGate.swift", "guard !Task.isCancelled, RestartingTaskRun.isCurrentRun, lookup == currentLookup"),
            ("iOS/DownloadsScreen.swift", "guard !Task.isCancelled, RestartingTaskRun.isCurrentRun, epoch == parentalControl.lockEpoch"),
            ("Shared/DiscoverGroupSelectionScreen.swift", "guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }"),
            ("tvOS/Settings/TVCategorySelectionScreen.swift", "guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }"),
            ("Shared/ChannelGroupScreen+Loading.swift", "guard !Task.isCancelled, RestartingTaskRun.isCurrentRun, current() == started"),
            ("Shared/CatalogHeroHeader.swift", "isCancelled: Task.isCancelled || !RestartingTaskRun.isCurrentRun"),
            ("Shared/ChannelGroupScreen+Grid.swift", "guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }\n        invalidateGrid(marker)"),
            ("Shared/ChannelGroupScreen+Grid.swift", "isCancelled: Task.isCancelled || !RestartingTaskRun.isCurrentRun, isActive: true"),
            ("Shared/ChannelGroupScreen+Grid.swift", "readSourceSignal(read, onFailure: onFailure), RestartingTaskRun.isCurrentRun else { return }"),
            ("tvOS/ChannelGroupScreen+TVLayout.swift", "RestartingTaskRun.isCurrentRun else { return }\n        let sourceID = sourceID"),
            ("Shared/ChannelGroupScreen.swift", "func isCurrentLoad(_ epoch: Int) -> Bool { epoch == loadEpoch && RestartingTaskRun.isCurrentRun }"),
        ]
        // Sendergruppe: Keine Epochen-Prüfung ohne Laufmarke, weil ein Nachfolger bei offenem Import die Epoche nicht erhöht.
        for file in ["Shared/ChannelGroupScreen+Loading.swift", "tvOS/ChannelGroupScreen+TVLayout.swift"] {
            let text = try String(contentsOf: root.appendingPathComponent("Apple/" + file), encoding: .utf8)
            #expect(!text.contains("guard epoch == loadEpoch") && !text.contains(", epoch == loadEpoch,"), "\(file): Epoche ohne Laufmarke")
        }
        for site in guards {
            let text = try String(contentsOf: root.appendingPathComponent("Apple/" + site.file), encoding: .utf8)
            #expect(text.contains(site.text), "\(site.file): Schreibstelle ohne Laufmarke")
        }
    }

    /// B-985 Teil 2b, Quelltext: Fassungsfach und Titelstand der Detailseiten sowie die Sterne mit entfernten Fassungen starten über
    /// `restartingTask`, und ihre Abschlüsse (`finish(…isCancelled:)`, `orderHolds`) behandeln einen überholten Lauf wie einen abgebrochenen.
    @Test func detailPagesAndStarsUseRestartingTask() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func text(_ file: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("Apple/Shared/" + file), encoding: .utf8)
        }
        let sites: [(file: String, key: String)] = [
            ("MovieDetailScreen.swift", "deckTaskKey)"), ("MovieDetailScreen.swift", "standTaskKey)"),
            ("SeriesDetailScreen.swift", "deckTaskKey)"), ("SeriesDetailScreen.swift", "standRunKey)"),
            ("M3USeriesDetailScreen.swift", "deckTaskKey)"), ("M3USeriesDetailScreen.swift", "standRunKey)"),
            ("TitleFavoriteSlot.swift", "key) { await loadGone() }"), ("TitleFavoriteStar.swift", "key) { await load(key) }"),
        ]
        for site in sites {
            let source = try text(site.file)
            #expect(source.contains(".restartingTask(id: " + site.key), "\(site.file): \(site.key)")
            #expect(!source.contains(".task(id: " + site.key), "\(site.file): zurück auf .task(id:)")
        }
        let marked = "isCancelled: Task.isCancelled || !RestartingTaskRun.isCurrentRun"
        for file in ["MovieDetailScreen+Versions.swift", "SeriesDetailScreen+Versions.swift", "M3USeriesDetailScreen+Versions.swift",
                     "TitleFavoriteGoneRunner.swift", "SeriesDetailScreen+EpisodeStand.swift", "M3USeriesDetailScreen+EpisodeStand.swift"] {
            let source = try text(file)
            #expect(source.contains(marked), "\(file): Abschluss ohne Laufmarke")
            #expect(!source.contains("isCancelled: Task.isCancelled)"), "\(file): Abschluss nur mit Abbruch")
        }
        for file in ["SeriesDetailScreen+EpisodeStand.swift", "M3USeriesDetailScreen+EpisodeStand.swift"] {
            #expect(try text(file).contains("guard !Task.isCancelled, RestartingTaskRun.isCurrentRun, standApplies"), "\(file): orderHolds")
            #expect(try text(file).contains("let holds = orderHolds(order) && standState.slot.run == run"), "\(file): Laufnummer vor der Auffrischung")
        }
    }

    /// B-985 Teil 2c, Quelltext: Die Hintergrund-Abgleiche starten über `restartingTask`; Bewertung der Auto-Aktualisierung und Abgleich der
    /// Zeitmarken behandeln einen überholten Lauf wie einen abgebrochenen.
    @Test func backgroundReconcilesUseRestartingTask() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func text(_ file: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("Apple/Shared/" + file), encoding: .utf8)
        }
        let sites: [(file: String, key: String)] = [
            ("AppRootView+AutoRefresh.swift", "trigger) {"),
            ("AppRootView+AutoRefresh.swift", "AppRootView.AutoRefreshTriggerID("),
            ("AppRootView.swift", "SourceReconcileID("),
            ("AppRootView.swift", "allSources.map(\\.id)) {\n            // Der Plakat-Kopf"),
            ("EpisodeSegmentSourceSync.swift", "Trigger(sourceIDs: sourceIDs, phase: scenePhase, retry: reopenRetry))"),
        ]
        for site in sites {
            let source = try text(site.file)
            #expect(source.contains(".restartingTask(id: " + site.key), "\(site.file): \(site.key)")
            #expect(!source.contains(".task(id: " + site.key), "\(site.file): zurück auf .task(id:)")
        }
        #expect(try text("AppRootView+AutoRefresh.swift").contains("isCancelled: Task.isCancelled || !RestartingTaskRun.isCurrentRun"))
        let sync = try text("EpisodeSegmentSourceSync.swift")
        #expect(!sync.contains("guard !Task.isCancelled else"), "Zeitmarken-Abgleich: Abbruchprüfung ohne Laufmarke")
    }

    /// B-985, Quelltext: Die Programm-Automatik und die Bereitschaftsmeldung ohne Startseite starten über `restartingTask`, und die Runden der
    /// Automatik enden, sobald ihr Lauf überholt ist. (Ihr Verhalten bei vielen Wechseln je Bild belegen die Tests oben am Modifier selbst; eine
    /// eigene Bühne für Programmführer und Quellenwechsel gibt es dafür nicht.)
    @Test func programmeRefreshAndHeadlessReportUseRestartingTask() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func text(_ name: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("Apple/Shared/" + name), encoding: .utf8)
        }
        let refresh = try text("AppRootView+AutoRefresh.swift")
        #expect(refresh.contains(".restartingTask(\n                id: AppRootView.ProgrammeRefreshTriggerID("))
        #expect(!refresh.contains(".task(\n                id: AppRootView.ProgrammeRefreshTriggerID("))
        #expect(refresh.contains("while !Task.isCancelled, RestartingTaskRun.isCurrentRun {"))
        #expect(refresh.contains("guard !Task.isCancelled, await isTriggerCurrent() else { return }"))
        #expect(refresh.contains("cache: seams?.cache, download: seams?.download, isTriggerCurrent: isTriggerCurrent"))
        #expect(refresh.contains("!Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }\n        ProgrammeRefreshAttempts.lastAttempt"))
        let headless = try text("AppRootView+HeadlessHome.swift")
        #expect(headless.contains(".restartingTask(id: ReportKey(") && !headless.contains(".task(id: ReportKey("))
    }
}
#endif
