import Foundation
import SwiftData
import Testing
@testable import IPTVModels
import IPTVMetadata
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 (Nutzerentscheid 2026-12-12): Der **Abschluss der Titelkennungs-Reparatur** weckt an jeder Fläche der Gruppenlesung einen
/// Nachlauf, und der alte, ungebündelte Wert bleibt nie dauerhaft stehen. Alle Tests nutzen die echte Kette (`TitleKeyRehealHosted.complete`):
/// Reparaturlauf, Stempel, Ankündigung. Rot (für jeden Test in diesem Stapel): `TitleKeyRehealStand.note` leer lassen — dann hebt der
/// Abschluss den Reparaturstand nicht, die Fläche lädt nie nach, und die Notbremse bzw. die Zahlprüfung schlägt an. Der Stand ist die **einzige**
/// Größe dieses Wegs: Katalog-Generation und Katalogzähler bleiben unberührt (`TitleKeyRehealAnnouncementHostedTests`).
@MainActor
@Suite(.serialized) struct TitleKeyRehealCountHostedTests {
    /// A (Vorbereitung): Die Vorbereitung des Quellwechsels las ungebündelt (2); die Reparatur schließt **zwischen Vorbereitung und erster
    /// Übernahme** ab. Die vorbereitete 2 wird nicht übernommen, die Ansicht zählt selbst: 1 (gebündelt).
    @Test func aRehealBetweenPreparationAndFirstAdoptionDiscardsThePreparedCount() async throws {
        var prepared = CountPrepared(true, true)
        prepared.healBetween = true
        let bed = try await Bed(writeGate: true, stars: ["a", "b"], staleStamp: true, prepared: prepared)
        defer { bed.tearDown() }
        await bed.waitShown(1)
        #expect(bed.kept == 0, "die vorbereitete (ungebündelte) Zahl wurde nicht behalten")
        #expect(bed.outcomes.last == .adopted(1) && !bed.shown.contains(2), "nie die ungebündelte 2")
    }

    /// B (nach der Übernahme): Die erste Ladung zählt ungebündelt (2). Schließt die Reparatur danach ab, startet der Ladeschlüssel einen
    /// Nachlauf; die bestätigte 2 steht bis zu dessen Ergebnis (kein Flackern), dann gilt die 1.
    @Test func aRehealAfterTheFirstAdoptionStartsAFollowUpRunAndKeepsTheOldNumberUntilItsResult() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a", "b"], staleStamp: true)
        defer { bed.tearDown() }
        await bed.waitShown(2)
        let starts = bed.started
        let (release, hold) = AsyncStream.makeStream(of: Void.self)
        bed.afterRead = { for await _ in release { break } }
        await TitleKeyRehealHosted.complete(container: bed.container, sourceID: bed.sourceID)
        await bed.wait { bed.started > starts }
        #expect(bed.shown.last == .some(2), "während der blockierten Antwort steht der bestätigte Wert, kein Flackern")
        hold.yield()
        await bed.waitShown(1)
        #expect(bed.outcomes.last == .adopted(1))
    }

    /// Startverlust: Der Lauf ist fertig, **bevor** der Beobachter angemeldet wird. Der Koordinator liefert den gespeicherten
    /// Abschluss bei der Anmeldung nach; die ungebündelte 2 bleibt nicht dauerhaft stehen. Rot: die Nachlieferung in
    /// `observeTitleKeyStamps` entfernen (die Schleife über `stampedSources`) — dann steigt der Stand nie, und die Zahl bleibt 2.
    @Test func aRehealCompletedBeforeTheObserverListensStillReloadsTheCount() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a", "b"], staleStamp: true)
        defer { bed.tearDown() }
        await bed.waitShown(2)
        await TitleKeyRehealHosted.completeBeforeTheObserverListens(container: bed.container, sourceID: bed.sourceID)
        await bed.waitShown(1)
        #expect(bed.outcomes.last == .adopted(1))
    }

    /// Import-Ausgang „scheitert“: Die Fläche ist geöffnet und zählt ungebündelt (2); die Reparatur speichert den Stempel, ein
    /// Import öffnet und schließt ohne Katalogwechsel, die App gibt ihre Reservierung frei, dann wirkt die Zustellung: Die Zahl wird gebündelt (1).
    /// Rot: `isCurrent` gegen die allgemeine Epoche (Reservierung inklusive) statt gegen die Fenster-Epoche — das Signal wird verworfen, die 2 bleibt.
    @Test func aRehealAcrossAFailedImportAndAReleasedReservationStillReloadsTheOpenCount() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a", "b"], staleStamp: true)
        defer { bed.tearDown() }
        await bed.waitShown(2)
        await TitleKeyRehealHosted.completeAcrossAFailedImport(container: bed.container, sourceID: bed.sourceID)
        await bed.waitShown(1)
        #expect(bed.outcomes.last == .adopted(1))
    }

    /// C (Rückfall): Schließt die Reparatur nach der Übernahme ab und scheitern beide Lesungen des Nachlaufs, bleibt die alte 2 nicht dauerhaft
    /// stehen: Der Auftrag der gehaltenen Zahl enthält den Abschluss, sie wird verworfen, es gibt keinen Nachfolger.
    @Test func aRehealWithTwoReadFailuresDoesNotKeepTheUnbundledNumber() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a", "b"], staleStamp: true)
        defer { bed.tearDown() }
        await bed.waitShown(2)
        bed.failures = 2
        await TitleKeyRehealHosted.complete(container: bed.container, sourceID: bed.sourceID)
        await bed.wait { bed.outcomes.last == .discarded(.baseFailed) }
        await bed.waitShown(nil)
        let starts = bed.started
        await bed.redraw()
        #expect(bed.started == starts && bed.shown.last == .some(nil), "keine veraltete 2, kein Nachfolger aus dem Fehler")
    }
}

/// Favoriten-Tab (G2): Nach dem Abschluss der Reparatur zeigt der Tab eine Karte je Titel statt je Zeile.
@MainActor
@Suite(.serialized) struct TitleKeyRehealFavoritesHostedTests {
    private func ids(_ loaded: FavoritesProbe.Loaded?) -> [String] {
        (loaded?.cards ?? []).map { String($0.split(separator: "/").last ?? "") }
    }

    /// Nach der Übernahme: ungebündelt (c, a, b), die Reparatur schließt ab, der Nachlauf übernimmt gebündelt (c, b).
    @Test func aRehealAfterAnUnbundledLoadStartsABundledReload() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        try TitleKeyRehealHosted.makeStale(container: bed.container)
        bed.changeCatalog()
        await bed.waitLoaded(2)
        #expect(ids(bed.loaded.last) == ["c", "a", "b"], "Voraussetzung: ohne Stempel ungebündelt")
        await TitleKeyRehealHosted.complete(container: bed.container, sourceID: bed.sourceID)
        await bed.waitLoaded(3)
        #expect(ids(bed.loaded.last) == ["c", "b"] && bed.loaded.last?.outcome == .adopted, "der Nachlauf übernimmt die gebündelte Liste")
    }

    /// Startverlust: Der Abschluss liegt vor der Anmeldung des Beobachters; der Tab lädt nach der Nachlieferung gebündelt neu.
    @Test func aRehealCompletedBeforeTheObserverListensStillReloadsTheTab() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        try TitleKeyRehealHosted.makeStale(container: bed.container)
        bed.changeCatalog()
        await bed.waitLoaded(2)
        #expect(ids(bed.loaded.last) == ["c", "a", "b"], "Voraussetzung: ohne Stempel ungebündelt")
        await TitleKeyRehealHosted.completeBeforeTheObserverListens(container: bed.container, sourceID: bed.sourceID)
        await bed.waitLoaded(3)
        #expect(ids(bed.loaded.last) == ["c", "b"] && bed.loaded.last?.outcome == .adopted)
    }

    /// Zwischen Lesung und Übernahme: Die ungebündelte Antwort wartet, die Reparatur schließt ab; die Antwort wird nicht übernommen, der Nachlauf
    /// übernimmt gebündelt (Vergleich an der Schreibstelle: der Reparaturstand steht in der Basis des Laufs).
    @Test func aRehealWhileAnUnbundledAnswerWaitsDiscardsItAndReloadsBundled() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        try TitleKeyRehealHosted.makeStale(container: bed.container)
        bed.holdNextRead()
        bed.changeCatalog()
        await bed.waitUntilHeld()
        await TitleKeyRehealHosted.complete(container: bed.container, sourceID: bed.sourceID)
        bed.releaseHeld()
        while !(ids(bed.loaded.last) == ["c", "b"] && bed.loaded.last?.outcome == .adopted), !bed.expired {
            await bed.waitLoaded(bed.loaded.count + 1)
        }
        #expect(!bed.loaded.dropFirst().contains { $0.outcome == .adopted && ids($0) == ["c", "a", "b"] }, "die ungebündelte Antwort wurde nie übernommen")
    }
}

/// Raster-Sterne: Nach dem Abschluss der Reparatur leuchtet die Schwesterfassung (titelweiter Stern) statt nur der eigenen Zeile.
@MainActor
@Suite(.serialized) struct TitleKeyRehealGridHostedTests {
    private func lit(_ shown: [String: Bool]) -> Set<String> { Set(shown.filter(\.value).keys) }

    @Test(arguments: [GridBed.Screen.movies, .m3uSeries])
    func aRehealAfterAnUnbundledRunLightsTheSisterVersion(screen: GridBed.Screen) async throws {
        let (own, sister) = screen == .m3uSeries ? ("d1", "d2") : ("a", "b")
        let bed = try await TitleKeyRehealHosted.grid(screen: screen, own: own) { grid in
            await grid.waitShown { $0[sister] == true }
        }
        defer { bed.abandonIfOpen() }
        try TitleKeyRehealHosted.makeStale(container: bed.container, directory: screen == .m3uSeries)
        DetailCatalogGeneration.shared.bump(sourceID: bed.sourceID)
        bed.parental.noteCatalogChanged()
        await bed.waitShown { $0[sister] == false }
        #expect(lit(bed.shown) == [own], "Voraussetzung: ohne Stempel leuchtet nur die eigene Zeile")
        await TitleKeyRehealHosted.complete(container: bed.container, sourceID: bed.sourceID)
        await bed.waitShown { $0[sister] == true }
        #expect(lit(bed.shown) == [own, sister])
        await bed.close()
    }
}

/// Kartenmenü (#963): Nach dem Abschluss der Reparatur entscheidet das Menü der Schwesterkarte titelweit („entfernen“) statt über ihre eigene Zeile.
@MainActor
@Suite(.serialized) struct TitleKeyRehealGridMenuHostedTests {
    @Test(arguments: [GridBed.Screen.movies, .m3uSeries])
    func aRehealAfterAnUnbundledRunTurnsTheSisterMenuTitleWide(screen: GridBed.Screen) async throws {
        let (own, sister) = screen == .m3uSeries ? ("d1", "d2") : ("a", "b")
        let bed = try await TitleKeyRehealHosted.grid(screen: screen, own: own) { grid in
            await grid.waitTitleWide(sister)
        }
        defer { bed.abandonIfOpen() }
        try TitleKeyRehealHosted.makeStale(container: bed.container, directory: screen == .m3uSeries)
        DetailCatalogGeneration.shared.bump(sourceID: bed.sourceID)
        bed.parental.noteCatalogChanged()
        await bed.waitShown { $0[sister] == false }
        #expect(bed.menu[sister] == false, "Voraussetzung: ohne Stempel bietet die Schwester „hinzufügen“")
        await TitleKeyRehealHosted.complete(container: bed.container, sourceID: bed.sourceID)
        await bed.waitTitleWide(sister)
        #expect(bed.menu[sister] == true && bed.menu[own] == true, "titelweit: beide Karten bieten „entfernen“")
        await bed.close()
    }
}

/// Startseite (#954): Nach dem Abschluss der Reparatur baut die Favoriten-Reihe neu und faltet gebündelt.
@MainActor
@Suite(.serialized) struct TitleKeyRehealHomeHostedTests {
    private func ids(_ rebuild: HomeTitleListProbe.Rebuild?) -> [String] {
        (rebuild?.favoriteCards ?? []).map { String($0.split(separator: "|").last ?? "") }
    }

    /// Gefaltet (c, b), ohne Stempel ungebündelt (c, a, b), nach dem Abschluss der Reparatur wieder gefaltet. Der Aufbau trägt die Erfassung
    /// (samt Reparaturstand) und vergleicht sie vor jeder Veröffentlichung; der Änderungs-Fingerabdruck der Startseite startet den Nachlauf.
    @Test func aRehealAfterAnUnbundledRebuildPublishesTheFoldedRail() async throws {
        let bed = try await HomeBed(gateOpen: true)
        defer { bed.tearDown() }
        let first = await bed.waitPublished()
        #expect(ids(first) == ["c", "b"])
        await bed.waitQuiet()
        // Entdecken plant die Wartung unabhängig vom Reihenbau. Den Auftrag dieser Quelle
        // abwarten und bis zur ungebündelten Veröffentlichung keine automatische Reparatur zulassen.
        let maintenance = SeriesDirectoryHealCoordinator.shared
        await maintenance.beginImport(sourceID: bed.sourceID)
        do {
            try TitleKeyRehealHosted.makeStale(container: bed.container)
        } catch {
            await maintenance.endImport(sourceID: bed.sourceID)
            throw error
        }
        let beforeChange = bed.rebuilds.count
        DetailCatalogGeneration.shared.bump(sourceID: bed.sourceID)
        bed.parental.noteCatalogChanged()
        let stale = await bed.waitPublished(after: beforeChange)
        #expect(ids(stale) == ["c", "a", "b"], "Voraussetzung: ohne Stempel ungebündelt")
        await bed.waitQuiet()
        // Beide Wege benutzen denselben Koordinator. Auch ein verspäteter Entdecken-Auftrag
        // darf die Reparatur gewinnen: Beide Ausgangsstände stehen vor der Freigabe fest.
        let beforeRepair = bed.rebuilds.count
        let stand = TitleKeyRehealStand.shared.stand(for: bed.sourceID)
        #expect(!(await maintenance.stampedSourcesForTest.contains(bed.sourceID)))
        await maintenance.endImport(sourceID: bed.sourceID)
        maintenance.schedule(container: bed.container, sourceIDs: [bed.sourceID])
        await maintenance.ensureHealed(container: bed.container, sourceID: bed.sourceID)
        await TitleKeyRehealHosted.waitForStand(above: stand, sourceID: bed.sourceID)
        #expect(await maintenance.stampedSourcesForTest.contains(bed.sourceID))
        // Nicht die erste Veröffentlichung nach `beforeRepair` nehmen: Ein Aufbau, der vor dem Heben des Reparaturstands quittiert,
        // zeigt zu Recht noch ungebündelt (einmal in der Startseiten-Reihe von B-984 beobachtet).
        // Zugesagt ist der Stand danach: Ist die Seite ruhig, trägt die letzte Veröffentlichung die gefaltete Reihe.
        _ = await bed.waitPublished(after: beforeRepair)
        await bed.waitQuiet()
        let healed = bed.rebuilds.dropFirst(beforeRepair).last(where: \.published)
        #expect(ids(healed) == ["c", "b"], "der Nachlauf veröffentlicht die gefaltete Reihe")
    }
}

/// Die Ankündigung selbst: eine Quelle, ein Reparaturstand, nichts sonst; Gültigkeit an der Schreibstelle.
@MainActor
@Suite(.serialized) struct TitleKeyRehealAnnouncementHostedTests {
    /// Fängt die Signale des Koordinators ab (statt sie an den Stand zu geben), damit der Test sie an der Schreibstelle selbst anwenden kann.
    private final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [TitleKeyStampSignal] = []
        var signals: [TitleKeyStampSignal] { lock.withLock { list } }
        func add(_ signal: TitleKeyStampSignal) { lock.withLock { list.append(signal) } }
    }

    private func sourceInContainer() throws -> (ModelContainer, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let source = Source(kind: .xtream, displayName: "Test", credentialRef: UUID())
        container.mainContext.insert(source)
        try container.mainContext.save()
        return (container, source.id)
    }

    private func waitFor(_ what: String, _ condition: () async -> Bool) async {
        var rounds = 0
        while !(await condition()), rounds < 3_000 {
            try? await Task.sleep(for: .milliseconds(2))
            rounds += 1
        }
        #expect(await condition(), "\(what)")
    }

    /// (3) Der Abschluss hebt **nur** den Reparaturstand der Quelle: Katalog-Generation, Katalogzähler, Sperr-Revision und Sperr-Epoche bleiben
    /// (Wiedergabe-Freigabe, Fortsetzen-Angebot und Download-Vorababrufe hängen an ihnen). Rot: `note` hebt zusätzlich
    /// `DetailCatalogGeneration.shared.bump` bzw. `parentalControl.noteCatalogChanged()` — dann schlägt jede Zeile der Gleichheiten an.
    @Test func theCompletionRaisesOnlyTheRehealStandOfTheSource() async throws {
        let parental = ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false)
        await parental.load()
        let (container, sourceID) = try sourceInContainer()
        let other = UUID()
        let before = (
            DetailCatalogGeneration.shared.current(for: sourceID), parental.catalogEpoch, parental.revision, parental.lockEpoch
        )
        let stand = TitleKeyRehealStand.shared.stand(for: sourceID)
        let otherStand = TitleKeyRehealStand.shared.stand(for: other)
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, onStamped in onStamped() })
        await TitleKeyRehealAnnouncement.install(on: coordinator, stand: .shared)
        await coordinator.ensureHealed(container: container, sourceID: sourceID)
        await waitFor("der Stand steigt") { TitleKeyRehealStand.shared.stand(for: sourceID) > stand }
        await coordinator.cancelInFlightWork()
        #expect(TitleKeyRehealStand.shared.stand(for: sourceID) == stand + 1)
        #expect(TitleKeyRehealStand.shared.stand(for: other) == otherStand, "eine fremde Quelle bleibt unberührt")
        #expect(DetailCatalogGeneration.shared.current(for: sourceID) == before.0, "Katalog-Generation unverändert")
        #expect(parental.catalogEpoch == before.1, "Katalogzähler unverändert (Player-Fortsetzen)")
        #expect(parental.revision == before.2, "Sperr-Revision unverändert (Player-Fortsetzen)")
        #expect(parental.lockEpoch == before.3, "Sperr-Epoche unverändert (Player-Abdeckung, Download-Vorababrufe)")
    }

    /// Der Beobachter des Koordinators hebt den Stand einmal je gemeldetem Abschluss (echter Koordinator, Quittung statt Frist).
    @Test func theCoordinatorObserverRaisesTheStandOncePerReportedCompletion() async throws {
        let (container, sourceID) = try sourceInContainer()
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, onStamped in onStamped() })
        await TitleKeyRehealAnnouncement.install(on: coordinator, stand: .shared)
        let stand = TitleKeyRehealStand.shared.stand(for: sourceID)
        await coordinator.ensureHealed(container: container, sourceID: sourceID)
        await waitFor("der Stand steigt") { TitleKeyRehealStand.shared.stand(for: sourceID) > stand }
        await coordinator.cancelInFlightWork()
        #expect(TitleKeyRehealStand.shared.stand(for: sourceID) == stand + 1)
    }

    /// (2) Schreibstelle: Ein Signal wirkt nur, solange kein Reset und kein Import seit seiner Entstehung lag. Rot: `isCurrent` immer `true` —
    /// dann hebt `note` in beiden Fällen den Stand.
    @Test func aSignalOverheardByAnImportOrAResetChangesNothingAtTheWritePlace() async throws {
        let (container, sourceID) = try sourceInContainer()
        let inbox = Inbox()
        let quiesce = ActivityQuiesce()
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, onStamped in onStamped() })
        await coordinator.observeTitleKeyStamps { inbox.add($0) }
        await ActivityQuiesce.$current.withValue(quiesce) {
            await coordinator.ensureHealed(container: container, sourceID: sourceID)
        }
        await waitFor("ein Signal liegt vor") { inbox.signals.count == 1 }
        let stand = TitleKeyRehealStand.shared.stand(for: sourceID)
        let signal = try #require(inbox.signals.first)

        // Import dazwischen (begann und endete): das Signal von vorher wirkt nicht.
        ImportActivityRegistry.shared.begin(sourceID: sourceID)
        #expect(TitleKeyRehealStand.shared.note(signal) == false, "während eines Imports")
        ImportActivityRegistry.shared.end(sourceID: sourceID)
        #expect(TitleKeyRehealStand.shared.note(signal) == false, "nach einem Import, der seit der Entstehung lag")
        #expect(TitleKeyRehealStand.shared.stand(for: sourceID) == stand)

        // Reset dazwischen: gesperrt oder freigegeben, das alte Signal wirkt nicht.
        let fresh = ActivityQuiesce()
        let (resetSignals, reset) = (Inbox(), SeriesDirectoryHealCoordinator(titleHeal: { _, _, onStamped in onStamped() }))
        await reset.observeTitleKeyStamps { resetSignals.add($0) }
        await ActivityQuiesce.$current.withValue(fresh) {
            await reset.ensureHealed(container: container, sourceID: sourceID)
        }
        await waitFor("ein Signal liegt vor") { resetSignals.signals.count == 1 }
        let resetSignal = try #require(resetSignals.signals.first)
        fresh.engage()
        #expect(TitleKeyRehealStand.shared.note(resetSignal) == false, "unter dem Reset")
        fresh.release()
        #expect(TitleKeyRehealStand.shared.note(resetSignal) == false, "nach dem Reset")
        #expect(TitleKeyRehealStand.shared.stand(for: sourceID) == stand)
        await coordinator.cancelInFlightWork()
        await reset.cancelInFlightWork()
    }
}
#endif
