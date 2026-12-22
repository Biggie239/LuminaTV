import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVDownloads
@testable import IPTVMetadata
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// M3U-Serienseite, Teil 2 (B-908 P4c-2, §26.8 und §26.15): Rückläufe gelten nur unter der Identität ihrer Entstehung.
///
/// Die Wege der Klasse und ihre Tests:
/// 1. Deck-Lauf (S1): `M3UVersionScreenHostedTests` HS5 bis HS7.
/// 2. Tipp und Wechsel (S2): HS10, HS13, Tipp mit anderer Gruppe.
/// 3. Folgenliste der ersetzten Seite: HS11.
/// 4. Fortschritt im Ladelauf und Player-Rückkehr gegen Neuladen: `a2VerspaeteteRueckkehr…`; Rückkehr gegen Rückkehr: `p2b…`.
/// 5. Abspielen aus altem Dialog (S4): HS20.
/// 6. Startabfrage, Retry, Staffel starten und Staffel löschen: HS21; ein angenommener Auftrag läuft weiter.
/// 7. Kontohinweis: bewusst Basisverhalten (B-933).
/// 8. Zugänge hinter dem Tor (Folgentexte, TMDB): HS16, HS17.
@Suite(.serialized) @MainActor struct M3UVersionClassHostedTests: M3UVersionWorld { // swiftlint:disable:this type_body_length
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    func script() -> M3ULoadScript {
        let script = M3ULoadScript()
        script.set(episodes("a", seasons: [1: 2, 2: 3]), for: dirRef("a"))
        script.set(episodes("b", seasons: [1: 2, 2: 3]), for: dirRef("b"))
        script.set(episodes("c", seasons: [1: 2]), for: dirRef("c"))
        script.set(episodes("x", seasons: [1: 2]), for: dirRef("x"))
        return script
    }

    func open(
        _ script: M3ULoadScript, keys: [String] = ["a", "b", "c", "x"], entry: String = "a", spy: SeriesDownloadSpy? = nil,
        model: ParentalControlModel? = nil, override: ParentalGateResolveOverride? = nil, preferred: String? = nil,
        tmdb: (@Sendable () -> TMDBAccess?)? = nil, size: DynamicTypeSize = .large,
        seed: @escaping (ModelContainer) throws -> Void = { _ in }
    ) async throws -> M3UHosted {
        let reader = DirectoryDeckReader()
        provideDirectory(reader, keys: keys)
        let hosted = try hostM3U(
            entry: entry, reader: reader, script: script, model: model, override: override, preferred: preferred, size: size,
            downloads: spy?.controller, tmdb: tmdb, seed: seed
        )
        hosted.probe.recordsOnly = true
        await settleLong { page(hosted)?.phase == .loaded && shownM3U(hosted) == menuID(entry) }
        return hosted
    }

    private func switchTo(_ hosted: M3UHosted, _ key: String) async throws {
        try pick(hosted, key)()
        await settleLong { shownKey(hosted) == key && page(hosted)?.phase == .loaded }
    }

    private func failedDownload(_ container: ModelContainer, address: String) throws {
        let row = OfflineDownload(
            streamID: address, sourceID: sourceSnapshot.id, kind: .series, displayTitle: "Folge",
            episodeSeriesTitle: "Serie a", groupTitle: "DE | Serien"
        )
        let attempt = DownloadAttempt(downloadID: row.id, status: .failed)
        container.mainContext.insert(row)
        container.mainContext.insert(attempt)
        attempt.download = row
        row.currentAttemptID = attempt.attemptID
        try container.mainContext.save()
    }

    // MARK: - HS11, HS13

    @Test func hs11SpaeteFolgenlisteFuerBNachAZuBZuAAendertAsFolgenNicht() async throws {
        try await withDebugGate(true) {
            let script = script()
            let hosted = try await open(script)
            script.hold(dirRef("b"), true)
            try pick(hosted, "b")()
            await settleLong { script.calls.contains("b") }
            await settle { hosted.probe.frames.last?.presentation != nil }
            if let back = try? pick(hosted, "a") { back() }
            await settleLong { shownKey(hosted) == "a" && page(hosted)?.phase == .loaded }
            script.release(dirRef("b"))
            await settle()
            #expect(shownKey(hosted) == "a")
            #expect(page(hosted)?.visibleEpisodes.allSatisfy { $0.hasPrefix("a-") } == true, "A zeigt A's Folgen")
            await hosted.close()
        }
    }

    @Test func hs13HuelleFuerAnderenEinstiegUebernimmtWederFassungNochUebernahme() async throws {
        try await withDebugGate(true) {
            let hosted = try await open(script())
            try await switchTo(hosted, "b")
            hosted.navigator.series = dirRow("x")
            await settleLong { shownKey(hosted) == "x" && page(hosted)?.phase == .loaded }
            #expect(shownKey(hosted) == "x" && page(hosted)?.visibleEpisodes == ["x-1-1", "x-1-2"], "X's eigene Folgen")
            await hosted.close()
        }
    }

    @Test func gleicherSeriesKeyInAndererGruppeIstEineEigeneFassung() async throws {
        try await withDebugGate(true) {
            let script = script()
            let sameKeyOther = SeriesDirectoryRef(sourceID: sourceSnapshot.id, groupTitle: "FR | Serien", seriesKey: "a")
            script.set(episodes("a", seasons: [1: 1]).map { $0 }, for: sameKeyOther)
            let reader = DirectoryDeckReader()
            let rows = [dirRow("a"), CachedSeriesSnapshot(
                sourceID: sourceSnapshot.id, groupTitle: "FR | Serien", seriesKey: "a", displayTitle: "Serie a", logoURL: nil,
                episodeCount: 1, titleKey: "n:serie|2020"
            )]
            for row in rows {
                let entry = try #require(SeriesDirectoryRef(row))
                reader.set(.deck(SeriesDirectoryDeck(entry: entry, titleKey: "n:serie|2020", generation: nil, versions: rows)), for: entry)
            }
            let hosted = try hostM3U(reader: reader, script: script)
            hosted.probe.recordsOnly = true
            await settleLong { hosted.probe.frames.last?.presentation != nil }
            let options = try #require(hosted.probe.frames.last?.presentation?.options)
            #expect(options.count == 2, "zwei Verzeichniszeilen mit gleichem seriesKey sind zwei Einträge")
            let target = try #require(options.first { $0.id != menuID("a") })
            let frame = try #require(hosted.probe.frames.last { $0.presentation != nil })
            frame.choose(DetailVersionChoice(streamID: target.id, token: try #require(frame.presentation).token))
            await settleLong { page(hosted)?.series?.groupTitle == "FR | Serien" && page(hosted)?.phase == .loaded }
            #expect(page(hosted)?.series?.groupTitle == "FR | Serien" && page(hosted)?.favoriteGroupTitle == "FR | Serien")
            await hosted.close()
        }
    }

    // MARK: - HS12: leere Liste, Ladezustand, eine Fassung

    @Test(arguments: [DynamicTypeSize.large, .accessibility3])
    func hs12FassungsknopfStehtAuchBeiLeererFolgenlisteUndFuehrtZurueck(size: DynamicTypeSize) async throws {
        try await withDebugGate(true) {
            let script = script()
            script.set([], for: dirRef("a"))
            let reader = DirectoryDeckReader()
            provideDirectory(reader, keys: ["a", "b"])
            let hosted = try hostM3U(reader: reader, script: script, size: size)
            await settleLong { page(hosted)?.versionMenuShown == true }
            #expect(page(hosted)?.phase == .empty && page(hosted)?.versionMenuShown == true, "\(size): Knopf in der Leerseite")
            hosted.probe.recordsOnly = true
            try pick(hosted, "b")()
            await settleLong { shownKey(hosted) == "b" && page(hosted)?.phase == .loaded }
            #expect(shownKey(hosted) == "b" && page(hosted)?.phase == .loaded, "Rückweg: B lädt regulär")
            await hosted.close()
        }
    }

    @Test func hs12DerKnopfStehtAuchImLadezustandUndFehltBeiEinerFassung() async throws {
        try await withDebugGate(true) {
            let script = script()
            script.hold(dirRef("a"), true)
            let reader = DirectoryDeckReader()
            provideDirectory(reader, keys: ["a", "b"])
            let hosted = try hostM3U(reader: reader, script: script)
            await settleLong { page(hosted)?.versionMenuShown == true }
            #expect(page(hosted)?.phase == .loading && page(hosted)?.versionMenuShown == true)
            script.release(dirRef("a"))
            await hosted.close()
            let solo = DirectoryDeckReader()
            provideDirectory(solo, keys: ["a"])
            let empty = script
            empty.set([], for: dirRef("a"))
            let alone = try hostM3U(reader: solo, script: empty)
            await settleLong { page(alone)?.phase == .empty }
            await settle()
            #expect(page(alone)?.versionMenuShown != true, "Eine Fassung: kein Knopf")
            await alone.close()
        }
    }

    // MARK: - HS16, HS17: Sperre hinter dem Tor

    func lockModel() async throws -> ParentalControlModel {
        let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true)
        await model.load()
        #expect(await model.setUpPINForVersionTests("1234") == .saved)
        model.appEnteredBackground()
        return model
    }

    func gate() -> (SeriesLockSwitch, ParentalGateResolveOverride) {
        let locked = SeriesLockSwitch()
        return (locked, ParentalGateResolveOverride { target, _, _ in
            if case .group(let key) = target, let title = key.groupTitle { return locked.verdict(title) ? .locked : .allowed }
            return .allowed
        })
    }

    /// B frisch gesperrt: Der Wechsel geschieht, das Tor sperrt B, nichts wird gelesen, nichts gebaut, kein Zugang.
    @Test func hs16FrischGesperrtesBLiestNichtsUndBautNichts() async throws {
        try await withDebugGate(true) {
            let model = try await lockModel()
            let (locked, override) = gate()
            let script = script()
            let access = SeriesAccessCounter()
            let reader = DirectoryDeckReader()
            provideDirectory(reader, keys: ["a", "b"])
            let hosted = try hostM3U(reader: reader, script: script, model: model, override: override, access: access)
            hosted.probe.recordsOnly = true
            await settleLong { page(hosted)?.phase == .loaded && shownM3U(hosted) == menuID("a") && hosted.probe.acks(.tmdbRun) > 0 }
            #expect(hosted.probe.acks(.tmdbRun) > 0 && access.count > 0, "A hat den TMDB-Zugang abgeschlossen")
            let accessBefore = access.count
            locked.lock("EN | Serien b")
            let pagesBefore = hosted.probe.pages.count
            try pick(hosted, "b")()
            await settleLong { locked.lockedAnswers("EN | Serien b") >= 1 }
            #expect(locked.lockedAnswers("EN | Serien b") >= 1, "das Tor hat B tatsächlich gesperrt")
            #expect(!script.calls.contains("b"), "keine Folgenliste für B")
            #expect(hosted.probe.pages.count == pagesBefore, "keine gebaute Ausgabe für B")
            #expect(access.count == accessBefore, "kein TMDB-Zugang für B")
            await hosted.close()
        }
    }

    enum Access: CaseIterable { case tmdb, episodeTexts }

    /// Je Zugang einzeln: B ist frei, der Zugang wird ausgelöst und angehalten; dann wird B gesperrt und der Zugang
    /// freigegeben. Geprüft: Wechsel, Auslösung, kein weiterer Transport, wirksames Sperrurteil, keine weitere Ausgabe.
    @Test(arguments: Access.allCases)
    func hs17JederZugangEinzelnAngehaltenDannGesperrtDannFreigegeben(access: Access) async throws {
        try await withDebugGate(true) {
            let model = try await lockModel()
            let (locked, override) = gate()
            let fake = TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(name: "Serie b"))
            let hold = RequestHold()
            fake.onRequest { path in await hold.pass(path) }
            let opened = try await open(script(), keys: ["a", "b"], model: model, override: override, tmdb: { fake.access })
            let hosted = await afterFirstSearch(opened, fake)
            // Erst wenn der Lauf von A ganz zu Ende ist, kann am Tor nur noch eine Anfrage von B warten.
            await settleLong { hosted.probe.openRuns(.tmdbRun) == 0 }
            #expect(hosted.probe.openRuns(.tmdbRun) == 0 && hosted.probe.acks(.tmdbRun) == 1, "\(access): A ist zu Ende")
            let startPages = hosted.probe.pages.count
            hold.close { $0.contains("/season/") == (access == .episodeTexts) }
            try pick(hosted, "b")()
            await settleLong { hold.waiting > 0 }
            #expect(hold.waiting > 0 && fake.searchQueries.last == "Serie b", "\(access): der Zugang wurde für das freie B ausgelöst")
            #expect(hosted.probe.pages.count > startPages && hosted.probe.pages.contains { $0.series == dirRef("b") }, "B hat gebaut")
            let transportAtHold = fake.requestCount
            // Der Lauf von B mit der gehaltenen Anfrage (Hauptlauf bzw. Folgentexte) bleibt bis nach der Freigabe offen.
            let openRuns: () -> Int = { hosted.probe.openRuns(access == .tmdb ? .tmdbRun : .plotsRun) }
            locked.lock("EN | Serien b")
            model.noteCatalogChanged()
            await settleLong { locked.lockedAnswers("EN | Serien b") >= 1 }
            #expect(locked.lockedAnswers("EN | Serien b") >= 1, "\(access): die Sperre steht fest, bevor die Anfrage freigegeben wird")
            #expect(hold.waiting > 0 && openRuns() > 0, "\(access): die für B angehaltene Anfrage hängt weiterhin")
            let pagesAtLock = hosted.probe.pages.count
            hold.open()
            await settleLong { openRuns() == 0 }
            #expect(openRuns() == 0, "\(access): die gehaltene Anfrage von B ist vollständig verarbeitet")
            #expect(fake.requestCount == transportAtHold, "\(access): nach der Sperre kein weiterer Transport")
            #expect(hosted.probe.pages.count == pagesAtLock, "\(access): nach der Freigabe baut B nichts mehr")
            await hosted.close()
        }
    }

    // MARK: - HS19: Staffel, Zielfolge, Rückfall, Sperrwechsel

    @Test func hs19StaffelUndZielfolgeBleibenMitEigenemStandVonB() async throws {
        try await withDebugGate(true) {
            let hosted = try await open(script(), seed: { container in
                try progressRow(container, address: "a-2-2")          // A: Folge 2 der Staffel 2 angefangen
                try progressRow(container, address: "b-2-2", position: 900)   // B: dieselbe Folge, eigener Stand
            })
            #expect(page(hosted)?.buttonEpisode == "a-2-2" && page(hosted)?.buttonAction == .resume)
            try await switchTo(hosted, "b")
            #expect(page(hosted)?.buttonEpisode == "b-2-2", "dieselbe Folge (Staffel 2, Nummer 2), Stand von B")
            #expect(page(hosted)?.buttonAction == .resume)
            #expect(page(hosted)?.visibleEpisodes == ["b-2-1", "b-2-2", "b-2-3"], "die Staffel bleibt")
            await hosted.close()
        }
    }

    @Test func hs19FehlendeStaffelFaelltAufDieNormaleRegelZurueck() async throws {
        try await withDebugGate(true) {
            let hosted = try await open(script(), seed: { container in try progressRow(container, address: "a-2-2") })
            try await switchTo(hosted, "c")
            #expect(page(hosted)?.visibleEpisodes == ["c-1-1", "c-1-2"] && page(hosted)?.buttonEpisode == "c-1-1", "C hat nur Staffel 1")
            await hosted.close()
        }
    }

    @Test func hs19OhneStaffelnummernKeineUebernahme() async throws {
        try await withDebugGate(true) {
            let script = script()
            script.set(episodes("a", seasons: [0: 2]), for: dirRef("a"))
            let hosted = try await open(script)
            try await switchTo(hosted, "b")
            #expect(page(hosted)?.buttonEpisode == "b-1-1", "B's normale Regel, kein Übernommenes")
            await hosted.close()
        }
    }

    @Test func hs19SperrwechselVorDemAnwendenVerwirftDieUebernahme() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true)
            await model.load()
            let script = script()
            let hosted = try await open(script, model: model, seed: { container in try progressRow(container, address: "a-2-2") })
            #expect(page(hosted)?.buttonEpisode == "a-2-2")
            script.hold(dirRef("b"), true)
            try pick(hosted, "b")()
            await settleLong { script.calls.contains("b") }
            _ = await model.setUpPINForVersionTests("1234")      // der Sperrzähler steigt vor dem Anwenden
            script.release(dirRef("b"))
            await settleLong { page(hosted)?.phase == .loaded && shownKey(hosted) == "b" }
            #expect(page(hosted)?.buttonEpisode != "b-2-2", "Die Übernahme verfiel: B's normale Regel")
            await hosted.close()
        }
    }

    // MARK: - HS20, A2

    @Test func hs20AlterStartNachWechselOeffnetKeinenPlayer() async throws {
        try await withDebugGate(true) {
            let hosted = try await open(script())
            let oldStart = try #require(hosted.probe.playEpisode)
            try await switchTo(hosted, "b")
            let before = hosted.probe.opened.count
            oldStart("a-1-1", .automatic)
            await settle()
            #expect(hosted.probe.opened.count == before, "S4: kein Player für einen ersetzten Besuch")
            hosted.probe.playButton?()
            #expect(hosted.probe.opened.last?.streamID.hasPrefix("b-") == true, "die neue Seite startet B's Folge")
            await hosted.close()
        }
    }

    /// A2: Der alte und der neue Fortschrittsabruf liefern **unterscheidbare** Stände. Alt (Liste mit Staffel 2): Folge 3 der
    /// Staffel 2 angefangen. Neu (Liste nur Staffel 1): Folge 2 der Staffel 1 angefangen. Würde der alte Stand an der
    /// Schreibstelle angenommen und mit der neuen Liste ausgewertet, zeigte der Knopf Folge 1 zum Abspielen.
    @Test func a2VerspaeteteRueckkehrAusDemPlayerSchreibtNichtInDenNeuenLadelauf() async throws {
        try await withDebugGate(true) {
            let script = script()
            let hosted = try await open(script)
            let dismissed = try #require(hosted.probe.playerDismissed)
            let reload = try #require(hosted.probe.reload)
            try progressRow(hosted.container, address: "a-2-3", position: 600)
            script.holdProgress(true)
            dismissed()
            await settleLong { script.heldProgressCount == 1 }
            #expect(script.heldProgressCount == 1, "die Rückkehr hat den alten Stand gelesen und hängt")
            script.set(episodes("a", seasons: [1: 2]), for: dirRef("a"))
            try progressRow(hosted.container, address: "a-1-2", position: 900)
            script.holdProgress(false)
            reload()
            await settleLong { page(hosted)?.phase == .loaded && page(hosted)?.buttonEpisode == "a-1-2" }
            #expect(page(hosted)?.visibleEpisodes == ["a-1-1", "a-1-2"], "die neue Liste")
            #expect(page(hosted)?.buttonEpisode == "a-1-2" && page(hosted)?.buttonAction == .resume, "der neue Stand")
            let endsBefore = hosted.probe.acks(.returnTask)
            script.releaseProgress()
            await settleLong { hosted.probe.acks(.returnTask) > endsBefore }
            #expect(hosted.probe.acks(.returnTask) > endsBefore, "die verspätete Rückkehr ist übernommen oder verworfen")
            #expect(page(hosted)?.visibleEpisodes == ["a-1-1", "a-1-2"], "der alte Stand wird nicht in die neue Liste geschrieben")
            #expect(
                page(hosted)?.buttonEpisode == "a-1-2" && page(hosted)?.buttonAction == .resume,
                "Knopfziel und Aktion bleiben beim neuen Stand"
            )
            await hosted.close()
        }
    }

    /// **Die Fortschrittsanforderung wird beim Auslöser reserviert, nicht erst im eingeplanten Task.**
    /// Der Task der Rückkehr wird an seinem Anfang angehalten (Prüfnaht), das Neuladen kommt bis zu seinem eigenen
    /// Fortschrittsabruf, dann läuft der alte Task an: Er darf die Anforderung des neuen Laufs nicht entwerten. Der neue
    /// Lauf liest einen anderen Stand (Folge 2 der Staffel 1 angefangen, die Liste hat nur noch Staffel 1). Gilt mit
    /// mehreren Fassungen und mit nur einer.
    @Test(arguments: [["a", "b", "c", "x"], ["a"]])
    func p2aRueckkehrVorDerReservierungEntwertetDenNeuenLadelaufNicht(keys: [String]) async throws {
        try await withDebugGate(true) {
            let script = script()
            let hosted = try await open(script, keys: keys)
            let dismissed = try #require(hosted.probe.playerDismissed)
            let reload = try #require(hosted.probe.reload)
            hosted.probe.holdsReturnTask = true
            dismissed()
            await settleLong { hosted.probe.heldReturnTaskCount == 1 }
            #expect(hosted.probe.heldReturnTaskCount == 1, "der Task der Rückkehr ist angehalten, bevor er etwas tut")
            script.set(episodes("a", seasons: [1: 2]), for: dirRef("a"))
            try progressRow(hosted.container, address: "a-1-2", position: 900)
            script.holdProgress(true)
            reload()
            await settleLong { script.heldProgressCount >= 1 }
            #expect(script.heldProgressCount >= 1, "der neue Lauf hängt nachweislich an seinem Fortschrittsabruf")
            hosted.probe.releaseReturnTasks()
            await settleLong { hosted.probe.acks(.returnTask) >= 1 }
            #expect(hosted.probe.acks(.returnTask) >= 1, "der alte Task ist abgeschlossen, bevor der neue Abruf freigegeben wird")
            script.releaseProgress()
            await settleLong { page(hosted)?.phase == .loaded && page(hosted)?.buttonEpisode == "a-1-2" }
            #expect(page(hosted)?.phase == .loaded, "der Ladezustand endet")
            #expect(page(hosted)?.visibleEpisodes == ["a-1-1", "a-1-2"])
            #expect(page(hosted)?.buttonEpisode == "a-1-2" && page(hosted)?.buttonAction == .resume, "der neue Stand gilt")
            await hosted.close()
        }
    }

    /// **Besuchsprüfung am Rückkehr-Task:** Ein für A eingeplanter Task, der erst nach dem Wechsel auf B
    /// anläuft, liest nicht mehr für A und schreibt nicht in A's alten Zustand.
    @Test func rueckkehrVonANachDemWechselAufBLiestNichtMehr() async throws {
        try await withDebugGate(true) {
            let script = script()
            let hosted = try await open(script)
            let dismissed = try #require(hosted.probe.playerDismissed)
            hosted.probe.holdsReturnTask = true
            dismissed()
            await settleLong { hosted.probe.heldReturnTaskCount == 1 }
            #expect(hosted.probe.heldReturnTaskCount == 1, "der Task von A ist angehalten, bevor er etwas tut")
            try await switchTo(hosted, "b")
            let readsBefore = script.progressCallCount
            let endsBefore = hosted.probe.acks(.returnTask)
            hosted.probe.releaseReturnTasks()
            await settleLong { hosted.probe.acks(.returnTask) > endsBefore }
            #expect(hosted.probe.acks(.returnTask) > endsBefore, "der Task von A ist abgeschlossen")
            #expect(script.progressCallCount == readsBefore, "für A wurde nicht mehr gelesen")
            #expect(shownKey(hosted) == "b" && page(hosted)?.phase == .loaded)
            await hosted.close()
        }
    }

    @Test func p2bZweiRueckkehrenImSelbenLadelaufDieJuengereGewinnt() async throws {
        try await withDebugGate(true) {
            let script = script()
            let hosted = try await open(script)
            let dismissed = try #require(hosted.probe.playerDismissed)
            #expect(page(hosted)?.buttonEpisode == "a-1-1" && page(hosted)?.buttonAction == .play)
            try progressRow(hosted.container, address: "a-1-1", position: 600)
            script.holdNextProgress(1)
            dismissed()
            await settleLong { script.heldProgressCount == 1 }
            try progressRow(hosted.container, address: "a-1-2", position: 900)
            dismissed()
            await settleLong { page(hosted)?.buttonEpisode == "a-1-2" }
            #expect(page(hosted)?.buttonEpisode == "a-1-2" && page(hosted)?.buttonAction == .resume)
            script.releaseProgress(call: 0)
            await settle()
            #expect(page(hosted)?.buttonEpisode == "a-1-2" && page(hosted)?.buttonAction == .resume, "die ältere Rückkehr schreibt nichts")
            await hosted.close()
        }
    }

    // MARK: - A8: Eingang aus Weiterschauen

    @Test func a8BevorzugteFolgeGiltNurVorDemErstenWechsel() async throws {
        try await withDebugGate(true) {
            let hosted = try await open(script(), preferred: "a-2-2")
            #expect(page(hosted)?.buttonEpisode == "a-2-2", "die bevorzugte Folge gilt vor dem ersten Wechsel")
            // C hat nur Staffel 1: Dort gilt die Regel der Fassung (c-1-1); zurück auf A trägt die Übernahme von C.
            try await switchTo(hosted, "c")
            #expect(page(hosted)?.buttonEpisode == "c-1-1")
            try await switchTo(hosted, "a")
            #expect(page(hosted)?.buttonEpisode == "a-1-1", "A→C→A bringt die bevorzugte Kennung nicht zurück, es gilt die Übernahme von C")
            await hosted.close()
        }
    }

    // MARK: - HS21 / A7: Downloads

    @Test func hs21EinzelstartVorbereiteterDialogUndVerspaeteteBestaetigungVerfallen() async throws {
        try await withDebugGate(true) {
            let spy = SeriesDownloadSpy()
            let hosted = try await open(script(), spy: spy)
            let old = try #require(hosted.probe.downloads)
            old.startEpisode("a-1-1")
            await settleLong { old.prompt.isPresented }
            #expect(old.prompt.isPresented, "der Dialog ist auf A vorbereitet")
            try await switchTo(hosted, "b")
            let now = try #require(hosted.probe.downloads)
            #expect(!now.prompt.isPresented && !now.season.isPresented, "kein Dialog auf B")
            old.prompt.confirm(allowsCellular: false)
            await settle()
            #expect(spy.enqueues.isEmpty && !now.prompt.isPresented, "nichts wird eingereiht")
            await hosted.close()
        }
    }

    @Test func hs21EinzelstartAntwortKommtErstNachDemWechselOeffnetKeinenDialog() async throws {
        try await withDebugGate(true) {
            let spy = SeriesDownloadSpy()
            let hosted = try await open(script(), spy: spy)
            let old = try #require(hosted.probe.downloads)
            spy.holdNetwork(true)
            old.startEpisode("a-1-1")
            await settleLong { spy.heldNetworkCount == 1 }
            #expect(spy.heldNetworkCount == 1, "die Netzabfrage für A ist nachweislich eingetreten und hängt")
            try await switchTo(hosted, "b")
            let handledBefore = hosted.probe.acks(.download)
            spy.releaseNetwork()
            await settleLong { hosted.probe.acks(.download) > handledBefore }
            #expect(hosted.probe.acks(.download) > handledBefore, "die späte Antwort ist übernommen oder verworfen")
            #expect(!old.prompt.isPresented, "die späte Antwort öffnet auf A keinen Dialog mehr")
            #expect(!(hosted.probe.downloads?.prompt.isPresented ?? false) && spy.enqueues.isEmpty)
            let now = try #require(hosted.probe.downloads)
            now.startEpisode("b-1-1")
            await settleLong { now.prompt.isPresented }
            #expect(now.prompt.isPresented, "die normale Aktion unter dem aktuellen Besuch öffnet den Dialog")
            await hosted.close()
        }
    }

    @Test func hs21RetryVorbereiteterDialogVerfaelltMitDemWechsel() async throws {
        try await withDebugGate(true) {
            let spy = SeriesDownloadSpy()
            let hosted = try await open(script(), spy: spy, seed: { container in try failedDownload(container, address: "a-1-1") })
            let old = try #require(hosted.probe.downloads)
            old.retryEpisode("a-1-1")
            await settleLong { old.prompt.isPresented }
            #expect(old.prompt.isPresented)
            try await switchTo(hosted, "b")
            old.prompt.confirm(allowsCellular: false)
            await settle()
            #expect(spy.retries.isEmpty, "die verspätete Bestätigung stößt keinen Retry an")
            #expect(!(hosted.probe.downloads?.prompt.isPresented ?? false))
            await hosted.close()
        }
    }

    @Test func hs21StaffelDownloadBestaetigungUndSpaeteAntwortVerfallen() async throws {
        try await withDebugGate(true) {
            let spy = SeriesDownloadSpy()
            let hosted = try await open(script(), spy: spy)
            let old = try #require(hosted.probe.downloads)
            old.seasonStart()
            await settleLong { old.season.isPresented }
            try await switchTo(hosted, "b")
            old.season.confirm()
            await settle()
            #expect(spy.enqueues.isEmpty, "A's Bestätigung reiht nach dem Wechsel nichts ein")
            spy.holdNetwork(true)
            let current = try #require(hosted.probe.downloads)
            current.seasonStart()
            await settleLong { spy.heldNetworkCount == 1 }
            #expect(spy.heldNetworkCount == 1, "die Netzabfrage für B ist nachweislich eingetreten und hängt")
            try await switchTo(hosted, "a")
            let handledBefore = hosted.probe.acks(.download)
            spy.releaseNetwork()
            await settleLong { hosted.probe.acks(.download) > handledBefore }
            #expect(hosted.probe.acks(.download) > handledBefore, "die späte Antwort ist übernommen oder verworfen")
            #expect(!current.season.isPresented, "die späte Antwort öffnet auf der ersetzten Seite nichts")
            #expect(spy.enqueues.isEmpty)
            let now = try #require(hosted.probe.downloads)
            now.seasonStart()
            await settleLong { now.season.isPresented }
            #expect(now.season.isPresented, "die normale Aktion unter dem aktuellen Besuch öffnet den Dialog")
            await hosted.close()
        }
    }

    @Test func hs21StaffelLoeschenBestaetigungspflichtigVerfaelltMitDemWechsel() async throws {
        try await withDebugGate(true) {
            let spy = SeriesDownloadSpy()
            let hosted = try await open(script(), spy: spy, seed: { container in try failedDownload(container, address: "a-1-1") })
            let old = try #require(hosted.probe.downloads)
            old.seasonRemove()
            await settleLong { old.season.isPresented }
            #expect(old.season.isPresented, "Löschen braucht die Bestätigung")
            try await switchTo(hosted, "b")
            old.season.confirm()
            await settle()
            #expect(spy.removals.isEmpty, "die verspätete Bestätigung löscht nichts")
            await hosted.close()
        }
    }

    @Test func hs21EinAngenommenerAuftragFuerALaeuftNachDemWechselWeiter() async throws {
        try await withDebugGate(true) {
            let spy = SeriesDownloadSpy()
            let hosted = try await open(script(), spy: spy)
            let old = try #require(hosted.probe.downloads)
            old.startEpisode("a-1-1")
            await settleLong { old.prompt.isPresented }
            old.prompt.confirm(allowsCellular: false)
            await settleLong { !spy.enqueues.isEmpty }
            try await switchTo(hosted, "b")
            await settle()
            #expect(spy.enqueues.count == 1 && spy.enqueues.first?.streamID == "a-1-1", "der Auftrag behält A's Folge")
            await hosted.close()
        }
    }

    @Test func hm10M3UStartMerktEinmalUndNurUnterIhremBesuch() async throws {
        try await withDebugGate(true) {
            let caught = PlaybackMemoHostedTests.Catch()
            let hosted = try await open(script())
            hosted.probe.remember = caught.seam
            let start = try #require(hosted.probe.playEpisode)
            start("a-1-1", .automatic)
            let began = try #require(hosted.probe.began)
            began(nil); began(nil)
            start("a-1-1", .automatic)
            let stale = try #require(hosted.probe.began)
            try await switchTo(hosted, "b")
            stale(nil); await hosted.close()
            #expect(caught.calls.count == 2 && caught.firstSeriesKey == "a", "Start einmal, danach nur die Wahl")
        }
    }
}

#endif
