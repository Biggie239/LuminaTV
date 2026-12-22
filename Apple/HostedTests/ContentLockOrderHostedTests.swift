import Foundation
import SwiftData
import SwiftUI
import Synchronization
import Testing
import UIKit
import IPTVModels
@testable import IPTVSync

/// B-908 P5b-1, SO6 (Plan §29.17.2, §29.17.7, §29.19 B2): **Durchstich der Sperrordnung unter Last.**
///
/// Die Frage: Kann `ContentLockSnapshotBox.store` auf dem Hauptakteur auf einen angemeldeten Abschnitt warten,
/// dessen Speichern selbst (Framework) auf den Hauptfaden wartet? Dann stünde die App. Der Test baut die Lage
/// nach, in der das passieren müsste: ein Hintergrund-`FavoriteRepository` (echte Erzeugung, persistenter
/// Dateispeicher in zwei Konfigurationen wie im Produktivweg) speichert im angemeldeten Abschnitt eine
/// Favoritenzeile, während der Hauptakteur in `store` wartet und eine lebende `@Query` auf `FavoriteChannel` im
/// Fenster hängt.
///
/// **Beleg nur über Quittungen, nie über Wartezeiten:** angemeldet → Wechsel steht an → gespeichert →
/// abgemeldet → veröffentlicht. Die Prüfnaht der Kiste meldet die Schritte innerhalb ihrer Sperre, das Protokoll
/// trägt damit die tatsächliche Reihenfolge. Der Rumpf des Schreibers wartet **auf die Quittung „Wechsel steht
/// an“**, bevor er speichert; das Speichern geschieht also wirklich, während der Hauptfaden in `store` steht.
///
/// **Das Zeitlimit läuft außerhalb des Hauptakteurs:** Ein Wächterfaden wird mit dem Aufbau des Prüfstands scharf
/// (vor dem ersten Schreiber) und läuft bis zum Abschluss des Tests. Hängt der Test, schreibt er das Protokoll und
/// bricht den Prozess hart ab (Absturzbericht mit den Stapeln aller Fäden). Die Warteschleifen auf dem Hauptakteur
/// tragen keine eigene Frist.
///
/// Die Datei ist bewusst eigenständig (kein `@testable import` der App), damit derselbe Quelltext in einem
/// tvOS-Host mitlaufen kann.
@MainActor
@Suite(.serialized) struct ContentLockOrderHostedTests {

    // MARK: - Varianten (SO6 a bis e)

    @Test func a_Grundfall() async throws {
        let rig = try SO6Rig(sourceCount: 1)
        defer { rig.tearDown() }
        await rig.ready()
        let writer = rig.spawnWriter(sourceIndex: 0, tag: "A", repository: await rig.freshRepository())
        await rig.waitRegistered(1)
        rig.box.store(.lockEverything)
        #expect(await writer.value == .saved)
        rig.expectOrdered(sections: 1)
        await rig.expectQueryCount(1)
        #expect(rig.box.reading == .init(snapshot: .lockEverything, revision: 1))
    }

    @Test func b_ZweiQuellenMitJeEinemAngemeldetenSchreiber() async throws {
        let rig = try SO6Rig(sourceCount: 2)
        defer { rig.tearDown() }
        await rig.ready()
        let repoA = await rig.freshRepository()
        let repoB = await rig.freshRepository()
        let writerA = rig.spawnWriter(sourceIndex: 0, tag: "A", repository: repoA)
        await rig.waitRegistered(1)
        let writerB = rig.spawnWriter(sourceIndex: 1, tag: "B", repository: repoB)
        await rig.waitRegistered(2)
        // Das echte Tor (`.syncedUserData`) antwortet, während beide Abschnitte angemeldet sind, und hält beide Quellen.
        let gate = SourceWriteGate.syncedUserData
        let stateA = await gate.state(sourceID: rig.sourceIDs[0])
        let stateB = await gate.state(sourceID: rig.sourceIDs[1])
        #expect(stateA.isBusy && stateA.waiting == 0)
        #expect(stateB.isBusy && stateB.waiting == 0)
        rig.box.store(.lockEverything)
        #expect(await writerA.value == .saved)
        #expect(await writerB.value == .saved)
        rig.expectOrdered(sections: 2)
        await rig.expectQueryCount(2)
    }

    /// Ein **konkreter** `replaceChannels`-Durchlauf ist vor dem Wechsel quittiert („importHeld“: Stapel 1 ist
    /// geschrieben, der Durchlauf steht zwischen zwei Stapeln) und endet erst **nach** der Veröffentlichung.
    @Test func c_LaufenderKatalogImportUeberlapptDenWechsel() async throws {
        let rig = try SO6Rig(sourceCount: 2)
        defer { rig.tearDown() }
        await rig.ready()
        let importer = rig.startHeldImport(sourceIndex: 1)
        await rig.waitLog("importHeld", count: 1)
        let writer = rig.spawnWriter(sourceIndex: 0, tag: "A", repository: await rig.freshRepository())
        await rig.waitRegistered(1)
        rig.box.store(.lockEverything)
        #expect(await writer.value == .saved)
        rig.expectOrdered(sections: 1)
        await rig.expectQueryCount(1)
        #expect(await importer.value, "der Import lief ohne Fehler zu Ende")
        rig.expectImportOverlap(run: 0)
    }

    @Test func d_ResetBeginntWaehrendDerAnmeldung() async throws {
        let rig = try SO6Rig(sourceCount: 1)
        defer { rig.tearDown() }
        await rig.ready()
        // Der Reset-Aktor hält den Schreibblock der Reset-Sperre (B4): Die Anmeldung der Kiste liegt darin.
        let writer = rig.spawnWriter(sourceIndex: 0, tag: "A", guardedByReset: true, repository: await rig.freshRepository())
        await rig.waitRegistered(1)
        let reset = rig.startEngage()
        await rig.waitUntil { rig.resetGate.isEngaged }
        rig.box.store(.lockEverything)
        #expect(await writer.value == .refusedByReset)
        #expect(await reset.finished(), "engage kehrte nach dem Ende des Schreibers zurück")
        rig.expectOrdered(sections: 1, saved: false)
        await rig.expectQueryCount(0)
        let order = rig.log.all
        let unregistered = try #require(order.firstIndex(of: "unregistered"))
        let engageReturned = try #require(order.firstIndex(of: "engage-returned"))
        #expect(unregistered < engageReturned, "der Reset wartete auf den angemeldeten Schreiber")
        rig.resetGate.release()
    }

    @Test func e_HintergrundwechselDesEchtenModells() async throws {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: SO6Authenticator(), isOffered: true
        )
        await model.load()
        let setup = await model.so6SetUpPIN("1234")
        #expect(setup != .notAllowed)
        #expect(model.snapshotBox.reading.snapshot == .unlocked, "offene Sitzung vor dem Hintergrund")
        let rig = try SO6Rig(sourceCount: 1, box: model.snapshotBox)
        defer { rig.tearDown() }
        await rig.ready()
        let revisionBefore = model.snapshotBox.reading.revision
        let writer = rig.spawnWriter(sourceIndex: 0, tag: "A", repository: await rig.freshRepository())
        await rig.waitRegistered(1)
        // Der echte Weg: `appEnteredBackground` → `publishChange` → `store`, synchron auf dem Hauptakteur.
        model.appEnteredBackground()
        #expect(await writer.value == .saved)
        rig.expectOrdered(sections: 1)
        await rig.expectQueryCount(1)
        let after = model.snapshotBox.reading
        #expect(after.revision == revisionBefore + 1)
        #expect(after.snapshot != .unlocked, "der Wechsel wurde nach dem Speichern veröffentlicht")
    }

    // MARK: - Quellenlöschung (Grenzliste, beide Reihenfolgen mit einem Schreiber)

    /// Löschung zuerst: Sie hält das Tor der Quelle und wechselt (wie `SourceRepository` mit `await proceed()`) auf den
    /// Hauptakteur. Der Schreiber derselben Quelle steht vor dem Tor und ist **nicht angemeldet**: `store` wartet
    /// nicht, der Hauptakteur bleibt frei.
    @Test func f1_LoeschungHaeltDasTorUndWechseltAufDenHauptakteur() async throws {
        let rig = try SO6Rig(sourceCount: 1)
        defer { rig.tearDown() }
        await rig.ready()
        let hold = SO6Flag()
        let deleter = Task { await FavoriteRepository.make(modelContainer: rig.container)
            .so6DeleteLike(sourceID: rig.sourceIDs[0], log: rig.log, hold: hold) }
        await rig.waitLog("proceedOnMain", count: 1)
        let writer = rig.spawnWriter(
            sourceIndex: 0, tag: "W", waitsForPending: false, repository: await rig.freshRepository()
        )
        await rig.waitGateWaiting(sourceIndex: 0, count: 1)
        rig.box.store(.lockEverything)
        #expect(rig.log.count("registered") == 0, "der Schreiber vor dem Tor ist nicht angemeldet")
        hold.set()
        #expect(await writer.value == .saved)
        await deleter.value
        let order = rig.log.all
        let proceed = try #require(order.firstIndex(of: "proceedOnMain"))
        let published = try #require(order.firstIndex(of: "published"))
        let registered = try #require(order.firstIndex(of: "registered"))
        #expect(proceed < published && published < registered, "\(order)")
        await rig.expectQueryCount(1)
    }

    /// Schreiber zuerst: Er ist angemeldet und hält das Tor; die Löschung wartet vor dem Tor, ohne den Hauptakteur zu
    /// brauchen. Erst nach der Veröffentlichung wechselt sie (nach Abmeldung und Tor-Freigabe) auf den Hauptakteur.
    @Test func f2_AngemeldeterSchreiberHaeltDasTorDieLoeschungWartet() async throws {
        let rig = try SO6Rig(sourceCount: 1)
        defer { rig.tearDown() }
        await rig.ready()
        let writer = rig.spawnWriter(sourceIndex: 0, tag: "W", repository: await rig.freshRepository())
        await rig.waitRegistered(1)
        let hold = SO6Flag()
        hold.set()
        let deleter = Task { await FavoriteRepository.make(modelContainer: rig.container)
            .so6DeleteLike(sourceID: rig.sourceIDs[0], log: rig.log, hold: hold) }
        await rig.waitGateWaiting(sourceIndex: 0, count: 1)
        rig.box.store(.lockEverything)
        #expect(await writer.value == .saved)
        await deleter.value
        let order = rig.log.all
        let unregistered = try #require(order.firstIndex(of: "unregistered"))
        let published = try #require(order.firstIndex(of: "published"))
        let proceed = try #require(order.firstIndex(of: "proceedOnMain"))
        #expect(unregistered < proceed && published < proceed, "\(order)")
    }

    // MARK: - Messung (Auftrag Phase A, Punkt 3)

    @Test func messungOhneImport() async throws {
        try await measure(mode: .ohneImport)
    }

    /// Jeder der 20 Läufe belegt seinen eigenen Importdurchlauf: importHeld → Wechsel steht an → veröffentlicht →
    /// importFinished.
    @Test func messungMitImport() async throws {
        try await measure(mode: .mitHaltendemImport)
    }

    /// Nur zur Last: ein dauernd laufender Import (Schreibwettbewerb am Koordinator). **Keine** Überlappungsbehauptung
    /// je Lauf; geprüft wird nur die Grenze.
    @Test func messungMitDauerimport() async throws {
        try await measure(mode: .mitDauerimport)
    }

    private enum MeasureMode: String {
        case ohneImport = "ohne"
        case mitHaltendemImport = "import"
        case mitDauerimport = "dauerimport"
    }

    private func measure(mode: MeasureMode) async throws {
        let rig = try SO6Rig(sourceCount: 2)
        defer { rig.tearDown() }
        await rig.ready()
        let continuous = mode == .mitDauerimport ? rig.startImport(sourceIndex: 1) : nil
        if continuous != nil { await rig.waitImportBatches(2) }
        var durations: [Double] = []
        let targets: [ContentLockSnapshot] = [.lockEverything, .off]
        for run in 0..<20 {
            let held = mode == .mitHaltendemImport ? rig.startHeldImport(sourceIndex: 1) : nil
            if held != nil { await rig.waitLog("importHeld", count: run + 1) }
            let writer = rig.spawnWriter(
                sourceIndex: 0, tag: "R\(run)", streamID: "run-\(run)", repository: await rig.freshRepository()
            )
            await rig.waitRegistered(run + 1)
            let started = ContinuousClock.now
            rig.box.store(targets[run % 2])
            let elapsed = ContinuousClock.now - started
            durations.append(Double(elapsed.components.seconds) * 1000
                + Double(elapsed.components.attoseconds) / 1e15)
            #expect(await writer.value == .saved)
            await rig.expectQueryCount(run + 1)
            if let held {
                #expect(await held.value, "der Importdurchlauf \(run) endete ohne Fehler")
                rig.expectImportOverlap(run: run)
            }
        }
        if let continuous { #expect(await continuous.stopAndFinish()) }
        let sorted = durations.sorted()
        let median = (sorted[9] + sorted[10]) / 2
        let maximum = sorted[19]
        let limit = mode == .ohneImport ? 100.0 : 500.0
        let line = "SO6-MESSUNG plattform=\(so6Platform) modus=\(mode.rawValue) läufe=20 "
            + "median_ms=\(String(format: "%.1f", median)) max_ms=\(String(format: "%.1f", maximum)) "
            + "grenze_ms=\(Int(limit)) alle_ms=\(durations.map { String(format: "%.1f", $0) }.joined(separator: ","))"
        print(line)
        so6WriteResult(line, name: "messung-\(so6Platform)-\(mode.rawValue)")
        #expect(maximum <= limit, "Grenze \(Int(limit)) ms eingehalten")
    }
}
