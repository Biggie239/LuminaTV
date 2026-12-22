import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-731: **Nach dem Löschen einer Quelle darf niemand mehr eine Zeile für sie anlegen.**
///
/// **Warum das eine eigene Zusage ist.** Die Löschsequenz räumt die drei synchronisierten
/// Kindtypen und danach die Quelle. Ein Schreiber, der genau dazwischen fährt — der Zeitgeber der
/// Wiedergabe schreibt im Sekundentakt, ein zweites iPad-Fenster kann gleichzeitig einen Favoriten
/// setzen —, legte eine Zeile an, die von Geburt an verwaist ist. Aufgeräumt wird sie nie: Der
/// Nutzerentscheid vom 2026-08-18 verbietet jede Bestandsprüfung, weil sie auf einem frisch
/// eingerichteten Gerät echte Favoriten löschen würde.
///
/// **Zwei Teile, die zusammen tragen.** Die Lebensdauer-Prüfung allein schlösse nur das Fenster
/// NACH der Löschung; das Tor (`SourceWriteGate.syncedUserData`) schließt das Fenster WÄHREND der
/// Löschung. Beides wird hier getrennt belegt — die Prüfung am Ergebnis, das Tor am Warteverhalten.
@Suite struct SourceLifetimeGuardTests {
    /// `ImportError` ist bewusst nicht `Equatable` (er traegt einen `URLError.Code`), deshalb
    /// prueft diese Hilfe den FALL statt den Wert — sonst bestuende der Test auch dann, wenn ein
    /// ganz anderer Importfehler flöge.
    private func erwarteQuelleWeg(
        _ arbeit: () async throws -> Void,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        do {
            try await arbeit()
            Issue.record("erwartet wurde ImportError.sourceRemoved", sourceLocation: sourceLocation)
        } catch ImportError.sourceRemoved {
            // erwartet
        } catch {
            Issue.record("falscher Fehler: \(error)", sourceLocation: sourceLocation)
        }
    }

    // MARK: - Nach der Löschung: refüsiert statt verwaist

    @Test func favoriteForADeletedSourceIsRefused() async throws {
        let container = try makeContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())
        try await sources.delete(id: sourceID)

        await erwarteQuelleWeg {
            try await favorites.toggle(channelStreamID: "1", sourceID: sourceID, kind: .live)
        }
        await erwarteQuelleWeg {
            try await favorites.toggleSeries(sourceID: sourceID, groupTitle: "G", seriesKey: "dark")
        }
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<FavoriteChannel>()) == 0)
    }

    @Test func watchProgressForADeletedSourceIsRefused() async throws {
        let container = try makeContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let progress = WatchProgressRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())
        try await sources.delete(id: sourceID)

        await erwarteQuelleWeg {
            try await progress.record(
                streamID: "10", sourceID: sourceID, kind: .vod, position: 30, duration: 3600
            )
        }
        // Zweiter Anlage-Zweig in `record`: Serie ohne Zeile über der 95-Prozent-Schwelle.
        // Der Block darüber trifft nur den normalen Upsert. Fehlt nur die Schwellen-Prüfung,
        // legte ein Tick am Folgenende nach der Löschung eine Waise an.
        await erwarteQuelleWeg {
            try await progress.record(
                streamID: "e1", sourceID: sourceID, kind: .series,
                position: 1_140, duration: 1_200
            )
        }
        await erwarteQuelleWeg {
            try await progress.markFinished(streamID: "kurz", sourceID: sourceID, kind: .series)
        }
        // Ein Film ohne Zeile würde nur löschen — ohne Treffer ist das ein No-op, kein Anlegen.
        try await progress.markFinished(streamID: "film", sourceID: sourceID, kind: .vod)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<WatchProgress>()) == 0)
    }

    @Test func hiddenGroupForADeletedSourceIsRefused() async throws {
        let container = try makeContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let hidden = HiddenGroupRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())
        try await sources.delete(id: sourceID)

        await erwarteQuelleWeg {
            try await hidden.hide(sourceID: sourceID, kind: .live, groupTitle: "Shopping")
        }
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<HiddenGroup>()) == 0)
    }

    @Test func favoriteGroupForADeletedSourceIsRefused() async throws {
        let container = try makeContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let favoriteGroups = FavoriteGroupRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())
        try await sources.delete(id: sourceID)

        await erwarteQuelleWeg {
            try await favoriteGroups.favorite(sourceID: sourceID, kind: .live, groupTitle: "Sport")
        }
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<FavoriteGroup>()) == 0)
    }

    /// Die Gegenprobe: Solange die Quelle steht, ändert sich nichts am gewohnten Verhalten.
    /// Ohne sie bewiese die Suite nur, dass die Prüfung existiert — nicht, dass sie richtig sitzt.
    @Test func writesForALivingSourceStillWork() async throws {
        let container = try makeContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let progress = WatchProgressRepository.make(modelContainer: container)
        let hidden = HiddenGroupRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())

        #expect(try await favorites.toggle(channelStreamID: "1", sourceID: sourceID, kind: .live))
        try await progress.record(
            streamID: "10", sourceID: sourceID, kind: .vod, position: 30, duration: 3600
        )
        try await progress.markFinished(streamID: "e1", sourceID: sourceID, kind: .series)
        try await hidden.hide(sourceID: sourceID, kind: .live, groupTitle: "Shopping")

        let context = ModelContext(container)
        #expect(try context.fetchCount(FetchDescriptor<FavoriteChannel>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<WatchProgress>()) == 2)
        #expect(try context.fetchCount(FetchDescriptor<HiddenGroup>()) == 1)
    }

    /// Das Entfernen bleibt erlaubt, auch wenn die Quelle weg ist: Wer eine vorhandene Zeile
    /// wegräumt, kann nichts verwaisen lassen. Eine Prüfung, die auch das ablehnte, hinterließe
    /// im Gegenteil Zeilen, die niemand mehr loswird.
    @Test func removingStaysAllowedAfterTheSourceIsGone() async throws {
        let container = try makeContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let hidden = HiddenGroupRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())
        let progress = WatchProgressRepository.make(modelContainer: container)
        try await hidden.insertForTest(sourceID: sourceID, kind: .live, groupTitle: "Shopping")
        try await favorites.insertForTest(
            FavoriteChannel(channelStreamID: "1", sourceID: sourceID, kind: .live)
        )
        try await progress.insertForTest(
            WatchProgress(streamID: "film", sourceID: sourceID, kind: .vod, positionSeconds: 30)
        )
        try await progress.insertForTest(
            WatchProgress(streamID: "serie", sourceID: sourceID, kind: .series, positionSeconds: 40)
        )
        // Am Repository vorbei geloescht, damit die Zeile die Loeschsequenz ueberlebt und der
        // Aufraeum-Weg ueberhaupt etwas zu tun hat.
        let context = ModelContext(container)
        for row in try context.fetch(FetchDescriptor<Source>()) { context.delete(row) }
        try context.save()

        try await hidden.unhide(sourceID: sourceID, kind: .live, groupTitle: "Shopping")
        #expect(try await favorites.toggle(channelStreamID: "1", sourceID: sourceID, kind: .live) == false)
        // Film am Ende: nur wegräumen. Serie mit vorhandener Zeile: nur den Marker setzen.
        try await progress.markFinished(streamID: "film", sourceID: sourceID, kind: .vod)
        try await progress.record(
            streamID: "serie", sourceID: sourceID, kind: .series, position: 50, duration: nil
        )

        let danach = ModelContext(container)
        #expect(try danach.fetchCount(FetchDescriptor<HiddenGroup>()) == 0)
        #expect(try danach.fetchCount(FetchDescriptor<FavoriteChannel>()) == 0)
        let fortschritte = try danach.fetch(FetchDescriptor<WatchProgress>())
        #expect(fortschritte.count == 1)
        #expect(fortschritte.first?.streamID == "serie")
        #expect(fortschritte.first?.positionSeconds == 50)
    }

    // MARK: - Während der Löschung: das Tor

    /// Belegt für jeden Anlage-Weg, dass er sich in die Schlange stellt, solange jemand das
    /// Nutzerdaten-Tor dieser Quelle hält — und bis dahin **nichts** anlegt. Genau daraus folgt,
    /// dass er nie MITTEN in die Löschsequenz fährt; das Verschränken selbst lässt sich nicht
    /// deterministisch erzwingen (Muster `SourceWriteGateCoverageTests`).
    @Test(arguments: AnlageWeg.allCases)
    func everyUserDataWriteWaitsForTheGate(weg: AnlageWeg) async throws {
        let container = try makeContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())

        let holderMayFinish = TestSignal()
        let holderHasEntered = TestSignal()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(
                sourceID: sourceID, on: .syncedUserData
            ) {
                await holderHasEntered.open()
                await holderMayFinish.wait()
            }
        }
        await holderHasEntered.wait()

        let schreiber = schreiber(in: container)
        let write = Task { try await legeAn(weg, sourceID: sourceID, über: schreiber) }
        await waitUntil("der Schreibweg stellt sich in die Schlange") {
            await SourceWriteGate.syncedUserData.state(sourceID: sourceID).waiting == 1
        }

        let context = ModelContext(container)
        #expect(try context.fetchCount(FetchDescriptor<FavoriteChannel>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<WatchProgress>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<HiddenGroup>()) == 0)

        await holderMayFinish.open()
        try await holder.value
        try await write.value

        // Und nach der Freigabe tut er seine Arbeit vollständig.
        let danach = ModelContext(container)
        let angelegt = try danach.fetchCount(FetchDescriptor<FavoriteChannel>())
            + danach.fetchCount(FetchDescriptor<WatchProgress>())
            + danach.fetchCount(FetchDescriptor<HiddenGroup>())
        #expect(angelegt == 1)
    }

    /// Die Zusammensetzung, um die es geht: Löschung zuerst in der Schlange, danach der
    /// Schreiber. Nach der Freigabe räumt die Löschung, und der Schreiber findet keine Quelle
    /// mehr — statt einen Rest anzulegen, der nie wieder verschwindet.
    @Test(arguments: AnlageWeg.allCases)
    func aWriteQueuedBehindDeletionIsRefused(weg: AnlageWeg) async throws {
        let container = try makeContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())

        let holderMayFinish = TestSignal()
        let holderHasEntered = TestSignal()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(
                sourceID: sourceID, on: .syncedUserData
            ) {
                await holderHasEntered.open()
                await holderMayFinish.wait()
            }
        }
        await holderHasEntered.wait()

        let deletion = Task { try await sources.delete(id: sourceID) }
        await waitUntil("die Löschung stellt sich in die Schlange") {
            await SourceWriteGate.syncedUserData.state(sourceID: sourceID).waiting == 1
        }

        let schreiber = schreiber(in: container)
        let write = Task { try await legeAn(weg, sourceID: sourceID, über: schreiber) }
        await waitUntil("der Schreibweg stellt sich hinter die Löschung") {
            await SourceWriteGate.syncedUserData.state(sourceID: sourceID).waiting == 2
        }

        await holderMayFinish.open()
        try await holder.value
        try await deletion.value
        await erwarteQuelleWeg { try await write.value }

        let danach = ModelContext(container)
        #expect(try danach.fetchCount(FetchDescriptor<FavoriteChannel>()) == 0)
        #expect(try danach.fetchCount(FetchDescriptor<WatchProgress>()) == 0)
        #expect(try danach.fetchCount(FetchDescriptor<HiddenGroup>()) == 0)
        #expect(try danach.fetchCount(FetchDescriptor<Source>()) == 0)
    }

    /// Die Quelle wird VOR dem Warten nicht festgehalten. Verschwindet sie, während die
    /// Löschung in der Schlange steht, ist die Arbeit erledigt — ein veralteter Stand darf
    /// die Kinder nicht nachträglich wegräumen. Sonst wäre genau das die Bestandsprüfung
    /// an der fehlenden Quelle, die der Nutzerentscheid vom 2026-08-18 verbietet.
    @Test func deleteDoesNotSweepChildrenIfTheSourceVanishedWhileItWaited() async throws {
        let container = try makeContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())
        try await favorites.toggle(channelStreamID: "1", sourceID: sourceID, kind: .live)

        let holderMayFinish = TestSignal()
        let holderHasEntered = TestSignal()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(
                sourceID: sourceID, on: .syncedUserData
            ) {
                await holderHasEntered.open()
                await holderMayFinish.wait()
            }
        }
        await holderHasEntered.wait()

        let deletion = Task { try await sources.delete(id: sourceID) }
        await waitUntil("die Löschung stellt sich in die Schlange") {
            await SourceWriteGate.syncedUserData.state(sourceID: sourceID).waiting == 1
        }

        let context = ModelContext(container)
        for row in try context.fetch(FetchDescriptor<Source>()) { context.delete(row) }
        try context.save()

        await holderMayFinish.open()
        try await holder.value
        try await deletion.value

        let danach = ModelContext(container)
        #expect(try danach.fetchCount(FetchDescriptor<Source>()) == 0)
        #expect(
            try danach.fetchCount(FetchDescriptor<FavoriteChannel>()) == 1,
            "ohne Quellenzeile darf die Löschung die Kinder nicht an der fehlenden Quelle erkennen"
        )
    }

    /// Dieselbe Zusage von der anderen Seite: Die Löschsequenz wartet ebenfalls. Ohne sie stünde
    /// das Tor zwar für die Schreiber, aber die Löschung liefe daran vorbei — und das Fenster
    /// wäre wieder offen.
    @Test func theDeletionWaitsForTheGateToo() async throws {
        let container = try makeContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())
        try await favorites.toggle(channelStreamID: "1", sourceID: sourceID, kind: .live)

        let holderMayFinish = TestSignal()
        let holderHasEntered = TestSignal()
        let holder = Task {
            try await SourceWriteGate.withExclusiveAccess(
                sourceID: sourceID, on: .syncedUserData
            ) {
                await holderHasEntered.open()
                await holderMayFinish.wait()
            }
        }
        await holderHasEntered.wait()

        let deletion = Task { try await sources.delete(id: sourceID) }
        await waitUntil("die Löschung stellt sich in die Schlange") {
            await SourceWriteGate.syncedUserData.state(sourceID: sourceID).waiting == 1
        }

        #expect(
            try ModelContext(container).fetchCount(FetchDescriptor<FavoriteChannel>()) == 1,
            "die Löschung darf nichts räumen, solange ein Schreiber das Tor hält"
        )

        await holderMayFinish.open()
        try await holder.value
        try await deletion.value

        let danach = ModelContext(container)
        #expect(try danach.fetchCount(FetchDescriptor<FavoriteChannel>()) == 0)
        #expect(try danach.fetchCount(FetchDescriptor<Source>()) == 0)
    }

}

private func makeContainer() throws -> ModelContainer {
    try ModelContainerFactory.makeInMemoryContainer()
}

private struct Schreiber {
    let favorites: FavoriteRepository
    let progress: WatchProgressRepository
    let hidden: HiddenGroupRepository
}

private func schreiber(in container: ModelContainer) -> Schreiber {
    Schreiber(
        favorites: FavoriteRepository.make(modelContainer: container),
        progress: WatchProgressRepository.make(modelContainer: container),
        hidden: HiddenGroupRepository.make(modelContainer: container)
    )
}

/// Die öffentlichen Anlage-Wege. Ein neuer Weg muss hier einen Fall bekommen —
/// `legeAn` hat keinen `default`, sonst baut die Suite nicht.
/// Nicht `private`: `@Test`-Methoden am Suite-Typ dürfen keinen privaten Parametertyp tragen.
enum AnlageWeg: CaseIterable {
    case favorit
    case serienfavorit
    case fortschritt
    case fortschrittSchwelle
    case abschluss
    case ausblenden
}

private func legeAn(_ weg: AnlageWeg, sourceID: UUID, über schreiber: Schreiber) async throws {
    switch weg {
    case .favorit:
        try await schreiber.favorites.toggle(
            channelStreamID: "1", sourceID: sourceID, kind: .live
        )
    case .serienfavorit:
        try await schreiber.favorites.toggleSeries(
            sourceID: sourceID, groupTitle: "G", seriesKey: "d"
        )
    case .fortschritt:
        try await schreiber.progress.record(
            streamID: "10", sourceID: sourceID, kind: .vod, position: 30, duration: 3600
        )
    case .fortschrittSchwelle:
        try await schreiber.progress.record(
            streamID: "e1", sourceID: sourceID, kind: .series,
            position: 1_140, duration: 1_200
        )
    case .abschluss:
        try await schreiber.progress.markFinished(
            streamID: "kurz", sourceID: sourceID, kind: .series
        )
    case .ausblenden:
        try await schreiber.hidden.hide(
            sourceID: sourceID, kind: .live, groupTitle: "Shopping"
        )
    }
}
