import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Der Folgenstand der M3U-Seite, Teil 1** (B-908 P5d-3b, Plan §29.29.4): ES-H1 bis ES-H11, ES-H13 bis ES-H19, ES-H21 und
/// ES-O1 bis ES-O3 an der echten Hülle, der echten Seite und dem echten Leser. Gestempelte Zeilen entstehen unter dem
/// Test-Gate des Schreibwegs. Ordnung nur über Halter, Quittungen und Zähler.
@Suite(.serialized) @MainActor struct M3UStandHostedTests: M3UStandWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    /// Folge 1 fertig, Folge 2 mit Teilstand (die Standardwelt der fremden Fassung).
    private var standard: [StandRow] { [StandRow(number: 1, finished: true), StandRow(number: 2)] }

    // MARK: Anzeige (ES-H1 bis ES-H3, ES-H18, ES-H21)

    @Test func esH1FolgeInAndererFassungFertigZeigtGesehen() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            #expect(finishedShown(rig, "a-1-1") == true, "Zeile 1: fertig aus der anderen Fassung")
            #expect(shown(rig)?.rowAnnouncements["a-1-1"]?.contains("Gesehen") == true, "die Ansage der Zeile sagt „Gesehen“")
            #expect(rig.recorder.reads == 1 && rig.recorder.overlayBuilds >= 1, "ein Leseraufruf, eine Überlagerung")
            await rig.hosted.close()
        }
    }

    @Test func esH2KnopfzielUndStartstaffelFolgenDemTitelstand() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard + [StandRow(season: 2, number: 1, finished: true)], seasons: [1: 3, 2: 2])
            #expect(button(rig) == "a-1-2", "Folge 1 ist fertig, Folge 2 hat einen Teilstand: Der Knopf zielt auf Folge 2")
            #expect(page(rig.hosted)?.buttonAction == .resume)
            #expect(page(rig.hosted)?.selectedSeason == "Staffel 1")
            await rig.hosted.close()
        }
    }

    @Test func esH3FremderTeilstandZeigtBalkenRestzeitUndStartwahl() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            #expect(positionShown(rig, "a-1-2") == 600, "der fremde Teilstand steht unter der eigenen Kennung")
            #expect(shown(rig)?.rowAnnouncements["a-1-2"]?.contains("Noch") == true, "Restzeit in der Ansage")
            await settleLong { rowDialogFrame(rig, "a-1-2")?.requiresChoice == true }
            #expect(rowDialogFrame(rig, "a-1-2")?.requiresChoice == true, "die Zeile von Folge 2 verlangt die Startwahl")
            await rig.hosted.close()
        }
    }

    @Test func esH18LeereLesungBleibtBitgleichZurBasis() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: [])
            #expect(rig.recorder.overlayBuilds == 0, "keine Überlagerung gebaut")
            #expect(shown(rig)?.snapshots.isEmpty == true && button(rig) == "a-1-1", "eigene Werte")
            await rig.hosted.close()
        }
    }

    @Test func esH21EineFassungKeineUeberlagerungEigeneMarkenPositiv() async throws {
        try await withDebugGate(true) {
            let reader = DirectoryDeckReader()
            provideDirectory(reader, keys: ["a"])
            let script = M3ULoadScript()
            script.set(episodes("a", seasons: [1: 3]), for: dirRef("a"))
            let hosted = try hostM3U(reader: reader, script: script, seed: { container in
                try seedStand(container, versions: ["a"], rows: [])
                try progressRow(container, address: "a-1-1", position: 300)
            })
            hosted.probe.recordsOnly = true
            await settleLong { page(hosted)?.phase == .loaded && hosted.probe.stand.finishes >= 1 }
            #expect(hosted.probe.stand.overlayBuilds == 0)
            #expect(hosted.probe.stand.images.last?.snapshots["a-1-1"]?.positionSeconds == 300, "der eigene Stand steht (positiv)")
            await hosted.close()
        }
    }

    @Test func esH4RueckkehrAusDemPlayerMitJuengeremEigenenStandEigeneWerteOhneNeuenLeseraufruf() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            #expect(positionShown(rig, "a-1-2") == 600)
            let reads = rig.recorder.reads
            // Der eigene Stand ist jünger als der fremde (Folge 2: 100 s, Sekunde 500 gegen 100).
            rig.hosted.container.mainContext.insert(stamped(StandRow(version: "a", number: 2, position: 100, updated: 500)))
            try rig.hosted.container.mainContext.save()
            rig.probe.playerDismissed?()
            await settleLong { positionShown(rig, "a-1-2") == 100 }
            #expect(positionShown(rig, "a-1-2") == 100, "eigene Werte")
            #expect(rig.recorder.reads == reads, "kein neuer Leseraufruf")
            #expect(finishedShown(rig, "a-1-1") == true, "die Überlagerung wurde im selben Zug neu gebildet")
            await rig.hosted.close()
        }
    }

    // MARK: Sperren, Katalog, Tor, Schalter (ES-H5 bis ES-H8)

    @Test func esH5SperreEntwertetImSelbenZeichnenUndLiestOhneDieGesperrteFassungNeu() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
            )
            await model.load()
            _ = await model.setUpPINForVersionTests("1234")
            let rig = try await standRig(rows: standard, model: model)
            #expect(finishedShown(rig, "a-1-1") == true)
            let before = rig.recorder.images.count
            _ = await model.closeLock(
                group: HiddenGroupKey(sourceID: sourceSnapshot.id, kind: .series, groupTitle: group("b")), isRecognized: false
            )
            model.relock()
            await settleLong { rig.recorder.reads >= 2 && rig.recorder.runEnds >= 2 }
            let after = rig.recorder.images.dropFirst(before)
            #expect(after.allSatisfy { $0.snapshots["a-1-1"]?.finished != true }, "nie ein Bild mit dem alten Fremdstand nach der Sperre")
            #expect(shown(rig)?.snapshots["a-1-1"]?.finished != true && shown(rig)?.rowAnnouncements["a-1-1"]?.contains("Gesehen") == false)
            #expect(button(rig) == "a-1-1" && page(rig.hosted)?.buttonAction == .play, "Knopf: eigener Rückfall (positiv)")
            await rig.hosted.close()
        }
    }

    @Test func esH6KatalogzaehlerEntwertetUndNachNeuemLaufIstDerStandWiederDa() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            let before = rig.recorder.images.count
            noteCatalogChanged(rig)
            await settleLong { rig.recorder.reads >= 2 && finishedShown(rig, "a-1-1") == true }
            let after = rig.recorder.images.dropFirst(before)
            #expect(after.contains { $0.snapshots["a-1-1"]?.finished != true }, "zwischendurch eigener Stand")
            #expect(finishedShown(rig, "a-1-1") == true && rig.recorder.reads == 2, "danach wieder da, ein weiterer Lauf")
            await rig.hosted.close()
        }
    }

    @Test func esH7ToorZuBasisseiteNullAufrufeUndSchliessenBeiOffenerSeite() async throws {
        try await withDebugGate(false) {
            let rig = try await standRig(rows: standard, waitsForRead: false)
            await settleLong { page(rig.hosted)?.phase == .loaded }
            #expect(rig.recorder.reads == 0 && rig.recorder.begins == 0, "Tor zu: null Leseraufrufe")
            #expect(button(rig) == "a-1-1", "eigene Marken stehen (positiv)")
            await rig.hosted.close()
        }
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            #expect(finishedShown(rig, "a-1-1") == true)
            TitleGroupingReadGate.setDebugOverride(false)
            await settleLong { finishedShown(rig, "a-1-1") != true }
            let reads = rig.recorder.reads
            await settle()
            #expect(finishedShown(rig, "a-1-1") != true && rig.recorder.reads == reads, "Tor zu bei offener Seite: eigener Stand, kein Aufruf")
            #expect(rig.probe.hiddenGroups?.owners == 0, "N4: der Besitzer der Abfrage verschwindet mit dem Tor")
            await rig.hosted.close()
        }
    }

    @Test func esH8NutzerschalterAusBasisseiteNullAufrufe() async throws {
        try await withDebugGate(true) {
            let off = DetailDirectoryVisit(gateOpen: true, userEnabled: false, isM3U: true, platformAllows: true)
            let latch = StandReaderLatch(readings: [:])
            let rig = try await standRig(rows: standard, waitsForRead: false, mode: off, reader: latch.read)
            await settle()
            #expect(latch.callCount == 0 && rig.recorder.begins == 0, "Schalter aus: Basisseite, null Leseraufrufe")
            #expect(rig.probe.pages.isEmpty && rig.probe.hiddenGroups == nil, "Die Seite hat weder Prüfnaht noch Zelle der Hülle (wörtlich die heutige Seite)")
            await rig.hosted.close()
        }
    }

    @Test func n4TorZuBeimEinstiegHatKeinenBesitzerDerAbfrage() async throws {
        try await withDebugGate(false) {
            let rig = try await standRig(rows: standard, waitsForRead: false)
            await settle()
            #expect(rig.probe.hiddenGroups?.owners == 0, "Tor zu bei offener Hülle: kein Besitzer der Abfrage")
            await rig.hosted.close()
        }
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            #expect(rig.probe.hiddenGroups?.owners == 1, "Tor offen: genau ein Besitzer")
            await rig.hosted.close()
        }
    }

    // MARK: Ladelauf, Fehler, Rechnung (ES-H13, ES-H15 bis ES-H17, ES-H19)

    @Test func esH13NeuladenDerListeLiestNeuUndDieAlteUeberlagerungLiegtNieAufDerNeuen() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            let oldIDs = Set(shown(rig)?.snapshots.keys.map { $0 } ?? [])
            #expect(finishedShown(rig, "a-1-1") == true && !oldIDs.isEmpty)
            // Die zweite Liste hat andere Folgenkennungen; ihre Antwort wird angehalten.
            rig.script.set(episodes("n", seasons: [1: 3]), for: dirRef("a"))
            rig.script.hold(dirRef("a"), true)
            let before = rig.recorder.images.count
            rig.probe.reload?()
            await settleLong { page(rig.hosted)?.phase == .loading }
            await settle()
            let during = rig.recorder.images.dropFirst(before)
            #expect(!during.isEmpty, "der neue Lauf hat Bilder gezeichnet")
            #expect(during.allSatisfy { Set($0.snapshots.keys).isDisjoint(with: oldIDs) }, "kein Bild des neuen Laufs trägt Stände der alten Liste")
            rig.script.release(dirRef("a"))
            await settleLong { rig.recorder.reads >= 2 && finishedShown(rig, "n-1-1") == true }
            #expect(rig.recorder.reads == 2, "ein Neuladen liest immer neu")
            // Auch **nach** der Freigabe: Jedes Bild bis zur bestätigten neuen Überlagerung (und danach) trägt nur Kennungen der neuen Liste.
            let after = rig.recorder.images.dropFirst(before)
            #expect(after.allSatisfy { Set($0.snapshots.keys).isDisjoint(with: oldIDs) }, "auch nach der Freigabe nie ein Stand der alten Liste")
            let firstNew = after.first { !$0.snapshots.isEmpty }
            #expect(firstNew.map { Set($0.snapshots.keys).isSubset(of: ["n-1-1", "n-1-2", "n-1-3"]) } == true, "erstes Bild mit neuer Liste")
            await rig.hosted.close()
        }
    }

    @Test func esH15LesefehlErledigtOhneWertEigenerStandSeiteBedienbar() async throws {
        try await withDebugGate(true) {
            let latch = StandReaderLatch(readings: [:], fallback: nil)
            let rig = try await standRig(rows: standard, waitsForRead: false, reader: latch.read)
            await settleLong { latch.callCount >= 1 }
            latch.release(1)
            await settleLong { page(rig.hosted)?.phase == .loaded && rig.recorder.finishes >= 1 }
            #expect(rig.recorder.finishOutcomes == [true], "erledigt ohne Wert unter gültigem Lauf")
            #expect(rig.recorder.overlayBuilds == 0 && button(rig) == "a-1-1", "eigener Stand, Seite bedienbar")
            await rig.hosted.close()
        }
    }

    @Test func esH16AngehaltenerLeserHaeltDieSeiteImLadezustandUndDasErsteBildHatDieUeberlagerung() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard, waitsForRead: false, holds: [.afterReader])
            await settleLong { rig.recorder.gate(.afterReader).heldCount >= 1 }
            #expect(page(rig.hosted)?.phase == .loading, "Leser angehalten: Ladezustand")
            rig.recorder.gate(.afterReader).release()
            await settleLong { page(rig.hosted)?.phase == .loaded }
            let firstLoaded = rig.probe.pages.first { $0.phase == .loaded }
            #expect(firstLoaded?.buttonEpisode == "a-1-2" && firstLoaded?.buttonAction == .resume, "erstes Bild mit Phase geladen: Knopf aus dem Titelstand")
            await rig.hosted.close()
        }
    }

    @Test func esH17WeiterschauenVorauswahlBehaeltIhrKnopfzielUnterDerUeberlagerung() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard, preferred: "a-1-3")
            #expect(button(rig) == "a-1-3", "Pin .preferred: das Ziel springt nicht auf Folge 2")
            #expect(finishedShown(rig, "a-1-1") == true, "die Überlagerung gilt trotzdem")
            await rig.hosted.close()
        }
    }

    @Test func esH19FuenfzigNeuzeichnungenBauenKeineUeberlagerungNeu() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard + [StandRow(season: 2, number: 1)], seasons: [1: 3, 2: 2])
            let builds = rig.recorder.overlayBuilds
            // Echte Neuzeichnungen: Der Wechsel der Staffel ändert den Zustand der Seite, ihr Rumpf wird neu ausgewertet.
            for index in 0..<50 {
                rig.probe.selectSeason?(index.isMultiple(of: 2) ? "Staffel 1" : "Staffel 2")
                await Task.yield()
            }
            await settle()
            #expect(rig.recorder.overlayBuilds == builds, "die Lese-Eigenschaften rechnen nicht")
            await rig.hosted.close()
        }
    }

    // MARK: Zusätze (ES-H22, ES-H23, ES-H25)

    @Test func esH22SperrwechselZwischenErfassungUndLeserErgebnisVerworfenWiederholungMitNeuemSperrstand() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
            )
            await model.load()
            _ = await model.setUpPINForVersionTests("1234")
            let rig = try await standRig(rows: standard, model: model, waitsForRead: false, holds: [.afterReader])
            await settleLong { rig.recorder.gate(.afterReader).heldCount >= 1 }
            model.relock() // Revision steigt, während der Leser angehalten ist
            rig.recorder.gate(.afterReader).release()
            await settleLong { rig.recorder.finishOutcomes.contains(false) && rig.recorder.finishOutcomes.contains(true) }
            #expect(rig.recorder.finishOutcomes.first == false, "das Ergebnis unter dem alten Stempel wird verworfen")
            #expect(rig.recorder.reads == 2, "genau eine Wiederholung, mit dem neuen Sperrstand")
            await rig.hosted.close()
        }
    }

    @Test func esH23TaskAbbruchAlleinKeinAngenommenesFinish() async throws {
        try await withDebugGate(true) {
            let rig = try await standRig(rows: standard)
            rig.recorder.gate(.afterReader).holds = true
            noteCatalogChanged(rig)
            await settleLong { rig.recorder.gate(.afterReader).heldCount >= 1 }
            let finishes = rig.recorder.finishes
            await rig.hosted.close() // der Host verschwindet bei angehaltenem Leser
            await settle()
            rig.recorder.gate(.afterReader).release()
            await settle()
            #expect(rig.recorder.finishOutcomes.dropFirst(finishes).allSatisfy { !$0 }, "kein angenommenes finish nach dem Abbruch")
        }
    }
}
#endif
