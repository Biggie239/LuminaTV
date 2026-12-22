import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Der Folgenstand der M3U-Seite, Teil 2** (B-908 P5d-3b, Plan §29.29.4 und §29.30): Dialoge (ES-D1 bis ES-D7, ES-D4b),
/// Ausblendungen (ES-H24 bis ES-H24c), gesperrter Empfänger (ES-H25), Staffelwahl (ES-S1 bis ES-S4), Herkunft der Übernahme
/// (ES-C1 bis ES-C5) und die Bilder (ES-HS). Alle Antworten laufen über die **echten** Antwort-Wege der Bausteine (Prüfnaht).
@Suite(.serialized) @MainActor struct M3UStandChoiceHostedTests: M3UStandWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private var standard: [StandRow] { [StandRow(number: 1, finished: true), StandRow(number: 2)] }

    private func rowFrame(_ rig: StandRig, _ stream: String) -> StartChoiceProbe.Frame? {
        rig.choices.latest.first { key, _ in
            if case .row(let id) = key { return id.hasSuffix("/\(stream)") }
            return false
        }?.value
    }

    /// Tippt und wartet auf die **neue Darstellung** des geöffneten Dialogs: Erst sie trägt die Kennung ihrer Öffnung.
    private func openRow(_ rig: StandRig, _ stream: String) async throws -> StartChoiceProbe.Frame {
        // Die Seite kann geladen sein, bevor ihre Zeile gezeichnet ist (unter Last belegt): erst auf die Darstellung warten.
        await settleLong { rowFrame(rig, stream) != nil }
        let frame = try #require(rowFrame(rig, stream), "Zeile \(stream) wurde nie gezeichnet")
        let place = try #require(rig.choices.latest.first { $0.value.announcement == frame.announcement }?.key)
        let seen = rig.choices.observations[place] ?? 0
        frame.tap()
        await settleLong { (rig.choices.observations[place] ?? 0) > seen && rig.choices.latest[place]?.isOpen() == true }
        return try #require(rig.choices.latest[place])
    }

    private func openButton(_ rig: StandRig) async throws -> StartChoiceProbe.Frame {
        await settleLong { rig.choices.latest[.playButton] != nil }
        let frame = try #require(rig.choices.latest[.playButton])
        let seen = rig.choices.observations[.playButton] ?? 0
        frame.tap()
        await settleLong { (rig.choices.observations[.playButton] ?? 0) > seen && rig.choices.latest[.playButton]?.isOpen() == true }
        return try #require(rig.choices.latest[.playButton])
    }

    private func pinModel() async -> ParentalControlModel {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
        )
        await model.load()
        _ = await model.setUpPINForVersionTests("1234")
        return model
    }

    private func lock(_ model: ParentalControlModel, _ key: String) async {
        _ = await model.closeLock(
            group: HiddenGroupKey(sourceID: sourceSnapshot.id, kind: .series, groupTitle: group(key)), isRecognized: false
        )
        model.relock()
    }

    // MARK: Dialoge (F2, N1)

    @Test func esD1UndD2ZeileAntwortStartetDieAngeboteneFolge() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            let first = try await openRow(rig, "a-1-2")
            first.answer(.automatic)
            #expect(rig.probe.opened.map(\.streamID) == ["a-1-2"] && rig.probe.opened.last?.policy == .automatic, "Fortsetzen")
            let second = try await openRow(rig, "a-1-2")
            second.answer(.fromStart)
            #expect(rig.probe.opened.count == 2 && rig.probe.opened.last?.policy == .fromStart, "Neu beginnen")
            await rig.hosted.close()
        }
    }

    @Test func esD3ZeileEntwertungSchliesstDenDialogUndFestgehalteneAntwortenStartenNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            let frame = try await openRow(rig, "a-1-2")
            noteCatalogChanged(rig)
            await settleLong { rowFrame(rig, "a-1-2")?.isOpen() == false }
            #expect(rowFrame(rig, "a-1-2")?.isOpen() == false, "der Dialog ist zu")
            frame.answer(.automatic)
            frame.answer(.fromStart)
            #expect(rig.probe.opened.isEmpty, "keine der beiden festgehaltenen Antworten startet")
            await rig.hosted.close()
        }
    }

    @Test func esD4HauptknopfEntwertungStartetWederAlteNochNeueZielfolge() async throws {
        try await withDebugGate(true) {
            let model = await pinModel()
            let rig = try await standRig(rows: standard, model: model)
            #expect(button(rig) == "a-1-2")
            let frame = try await openButton(rig)
            await lock(model, "b") // der Titelstand entfällt dauerhaft: das Ziel wird Folge 1
            await settleLong { rig.choices.latest[.playButton]?.isOpen() == false && button(rig) == "a-1-1" }
            #expect(button(rig) == "a-1-1" && rig.choices.latest[.playButton]?.isOpen() == false, "Dialog zu, Ziel ist jetzt Folge 1")
            frame.answer(.automatic)
            frame.answer(.fromStart)
            #expect(rig.probe.opened.isEmpty, "weder Folge 2 noch Folge 1 startet")
            await rig.hosted.close()
        }
    }

    @Test func esD4bReinerZielwechselOhneUeberlagerungDieAlteAntwortStartetNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [], waitsForRead: true) // keine fremden Stände
            // Eigener Stand: Folge 1 fertig, Folge 2 Teilstand → Ziel Folge 2 mit Startwahl.
            try progressRow(rig.hosted.container, address: "a-1-1", position: 1_700, finished: true)
            try progressRow(rig.hosted.container, address: "a-1-2", position: 600)
            rig.probe.playerDismissed?()
            await settleLong { button(rig) == "a-1-2" }
            let frame = try await openButton(rig)
            // Ohne Überlagerung wechselt das eigene Ziel (2 → 1): beide Zeilen entfallen.
            for id in ["a-1-1", "a-1-2"] {
                let context = rig.hosted.container.mainContext
                for row in try context.fetch(FetchDescriptor<WatchProgress>()) where row.streamID == id { context.delete(row) }
            }
            try rig.hosted.container.mainContext.save()
            rig.probe.playerDismissed?()
            await settleLong { button(rig) == "a-1-1" }
            frame.answer(.automatic)
            frame.answer(.fromStart)
            #expect(rig.probe.opened.isEmpty, "die Antwort startet weder Folge 2 noch Folge 1")
            await rig.hosted.close()
        }
    }

    @Test func esD5HauptknopfGueltigBeideAntwortenStartenDieAngeboteneFolge() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            try await openButton(rig).answer(.automatic)
            #expect(rig.probe.opened.last?.streamID == "a-1-2" && rig.probe.opened.last?.policy == .automatic)
            try await openButton(rig).answer(.fromStart)
            #expect(rig.probe.opened.count == 2 && rig.probe.opened.last?.policy == .fromStart)
            await rig.hosted.close()
        }
    }

    @Test func esD6FestgehalteneAntwortNachFassungswechselStartetNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            let frame = try await openRow(rig, "a-1-2")
            await settleLong { rig.probe.frames.contains { $0.presentation != nil } }
            try pick(rig.hosted, "b")()
            await settleLong { shownKey(rig.hosted) == "b" }
            frame.answer(.automatic)
            frame.answer(.fromStart)
            #expect(rig.probe.opened.isEmpty, "die Antwort einer ersetzten Seite startet nichts")
            await rig.hosted.close()
        }
    }

    @Test func esD7FestgehalteneAntwortNachEinstiegswechselStartetNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            let frame = try await openRow(rig, "a-1-2")
            rig.hosted.navigator.series = dirRow("b")
            await settleLong { shownKey(rig.hosted) == "b" }
            frame.answer(.automatic)
            frame.answer(.fromStart)
            #expect(rig.probe.opened.isEmpty, "die Hülle des alten Einstiegs lebt nicht mehr")
            await rig.hosted.close()
        }
    }

    // MARK: Ausblendungen (F6, N3, N4)

    @Test func esH24AusblendungOhneNeuzeichnenEigenerStandNeuerLaufUndEinblendenKehrtZurueck() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            #expect(finishedShown(rig, "a-1-1") == true)
            try hideGroup(rig, "b")
            await settleLong { finishedShown(rig, "a-1-1") != true && rig.recorder.reads >= 2 }
            #expect(finishedShown(rig, "a-1-1") != true && rig.recorder.reads == 2, "eigener Stand, neuer Lauf ohne die Fassung")
            try hideGroup(rig, "b", hidden: false)
            await settleLong { finishedShown(rig, "a-1-1") == true }
            #expect(finishedShown(rig, "a-1-1") == true, "Einblenden: wieder da")
            await rig.hosted.close()
        }
    }

    @Test func esH24bAngehaltenerLeserDieMarkeWirdLiveGelesenDasErgebnisWirdVerworfen() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            rig.recorder.gate(.afterReader).holds = true
            noteCatalogChanged(rig)
            await settleLong { rig.recorder.gate(.afterReader).heldCount >= 1 }
            try hideGroup(rig, "b")
            await settleLong { rig.probe.hiddenGroups?.keys.isEmpty == false }
            let finishes = rig.recorder.finishes
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishOutcomes.dropFirst(finishes).contains(false) }
            // Ohne Reihenfolge (B-986, wie der Xtream-Zwilling): Ein Lauf unter der neuen Marke kann zuerst enden.
            #expect(rig.recorder.finishOutcomes.dropFirst(finishes).contains(false), "das Ergebnis unter der alten Marke wird verworfen")
            await settleLong { rig.recorder.runEnds >= 3 }
            #expect(finishedShown(rig, "a-1-1") != true, "am Ende gilt der eigene Stand (die Fassung ist ausgeblendet)")
            await rig.hosted.close()
        }
    }

    @Test func esH24cFestgehalteneDialogantwortBeimAusblendenStartetNichts() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            let frame = try await openRow(rig, "a-1-2")
            try hideGroup(rig, "b")
            await settleLong { rowFrame(rig, "a-1-2")?.isOpen() == false }
            frame.answer(.automatic)
            frame.answer(.fromStart)
            #expect(rig.probe.opened.isEmpty, "die Marke der Ausblendungen gehört zur Identität des Angebots")
            await rig.hosted.close()
        }
    }

    // MARK: Gesperrter Empfänger (F9)

    @Test func esH25GesperrteEigeneFolgeBekommtKeineAnreicherungDieFreieSchon() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
            )
            await model.load()
            _ = await model.setUpPINForVersionTests("1234")
            // Die Einzelsperre einer Serienfolge steht in der Sperrliste (das Modell sperrt einzeln nur Live-Sender).
            model.lockList = try #require(ContentLockList(
                locksRecognizedAdult: true, lockedChannels: [LockedChannelKey(sourceID: sourceSnapshot.id, kind: .series, streamID: "a-1-2")]
            ))
            model.relock()
            let rig = try await standRig(rows: [StandRow(number: 1, finished: true), StandRow(number: 2, finished: true)], model: model)
            #expect(finishedShown(rig, "a-1-1") == true, "die freie Folge 1 bekommt die Anreicherung")
            #expect(shown(rig)?.snapshots["a-1-2"] == nil, "die gesperrte Folge 2 trägt nur eigene Werte")
            #expect(shown(rig)?.rowAnnouncements["a-1-2"]?.contains("Gesehen") == false, "auch die Ansage nicht")
            #expect(button(rig) == "a-1-2" && page(rig.hosted)?.buttonAction == .play, "Knopf: eigener Wert (kein Fortsetzen aus Fremdstand)")
            await rig.hosted.close()
        }
    }
}
#endif
