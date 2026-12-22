#if os(tvOS)
import Foundation
import OSLog
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import IPTVTopShelf
import TVServices

/// B-747 PR 2: Schreibt die Bühnen-Datei und stößt das System an — nur tvOS.
///
/// **Warum das hier so dünn ist.** Alles Prüfbare steckt im Paket (`TopShelfStageEntry`,
/// `TopShelfStageFile`) und in `TopShelfStageMapping`; beide laufen im Hosted-Testziel. Was
/// übrig bleibt, ist der Dateizugriff und der Anstoß an `TVServices` — beides nicht sinnvoll
/// testbar und deshalb bewusst ohne Logik.
///
/// **Best effort, nie Zusage.** Fehlt der geteilte Bereich oder scheitert das Schreiben, bleibt
/// der letzte Stand stehen und die Bühne veraltet. Es gibt keinen Bildschirm, der einen Fehler
/// melden könnte, und ein fehlgeschlagener Bühnen-Schreibvorgang darf nichts anderes stören.
///
/// **Best effort heißt aber nicht lautlos (B-757).** Bis zum 2026-09-01 verschwand jeder
/// Schreibfehler in einem `try?`. Die Bühne blieb dadurch wochenlang leer, ohne dass irgendwo
/// etwas davon stand — und die Suche danach kostete einen Abend mit drei falschen Verdächtigen.
/// Der Fehler geht jetzt ins Protokoll. **Nur Domäne und Nummer, kein Klartext:** Apples
/// Fehlertexte können Pfade und Nutzerwerte tragen, und das Geräteprotokoll ist öffentlich
/// (dieselbe Regel wie bei der CloudKit-Diagnose aus B-752).
@MainActor
enum TopShelfStagePublisher {
    /// `nil` auf einem Gerät ohne den geteilten Bereich. Dann wird nichts geschrieben, statt
    /// einen Ersatzort zu erfinden, den die Erweiterung nie fände.
    private static let writer = TopShelfStageWriter()

    private static let logger = Log.topShelf

    /// Schreibt und meldet einen Fehlschlag ins Protokoll. `false` heißt: nicht geschrieben,
    /// der Aufrufer stößt das System dann auch nicht an.
    private static func writeReporting(
        _ vorgang: String, _ arbeit: () async throws -> Void
    ) async -> Bool {
        do {
            try await arbeit()
            return true
        } catch let fehler as NSError {
            logger.error(
                "Buehnen-Datei nicht geschrieben (\(vorgang, privacy: .public)): \(fehler.domain, privacy: .public) \(fehler.code, privacy: .public)"
            )
            return false
        }
    }

    /// Die Bühnenbilder im geteilten Bereich (B-868). `nil` ohne den geteilten Bereich — dann
    /// gibt es auch keinen Schreiber, und `publish` kehrt vorher zurück.
    ///
    /// **Das Bild kommt aus der App, nie aus der Datei:** Erst die Bytes, die die Startseite ohnehin
    /// vorgewärmt hat (`PosterDiskStore`), sonst ein Abruf wie beim Vorwärmen selbst
    /// (`URLSession.shared`, dieselbe 8-Sekunden-Frist). So entsteht beim Anbieter kein neuer
    /// Fingerabdruck, und der Anbieter-Host verlässt die App nie Richtung Systemprozess.
    private static let imageStore: TopShelfImageStore? = {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: TopShelfStage.appGroupID
        ) else { return nil }
        return TopShelfImageStore(
            directoryURL: TopShelfStage.imageDirectoryURL(inContainer: container),
            loadBytes: loadBytes
        )
    }()

    /// Höchstens so viele Bildabrufe gleichzeitig (Plan §4.6). Das Gesamtbudget ist der Deckel der
    /// Datei (10 + 8); ein eigenes Dateibudget gibt es bewusst nicht.
    private static let maxParallelImageLoads = 4

    nonisolated private static func loadBytes(_ url: URL) async -> Data? {
        if let data = await PosterDiskStore.shared.data(for: url) { return data }
        return try? await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { try await URLSession.shared.data(from: url).0 }
            group.addTask {
                try await Task.sleep(for: PosterImagePreheater.defaultByteLoadTimeout)
                throw CancellationError()
            }
            defer { group.cancelAll() }
            guard let data = try await group.next() else { throw CancellationError() }
            return data
        }
    }

    /// Veröffentlicht den Auftrag der Startseite (`HomeContent.topShelfOrder()`).
    ///
    /// **Ablauf (B-868, B-908 P6-5-2b):** Der ganze Lauf steht in `TopShelfStageMapping.settle` und ist ohne tvOS prüfbar:
    /// Bilder besorgen → Abbruch → Datei abbilden → Erfassung und Marke gegen den Stand von jetzt → der unveränderte Nachweis
    /// (`proven`) unter dem Sperrstand von jetzt → Abbruch → erneut Erfassung und Marke. Hier bleibt nur das Schreiben der Datei,
    /// das Zurückschneiden des Bildverzeichnisses und der Anstoß an `TVServices`; ein `.skip` heißt: nichts schreiben, die
    /// alte Bühne bleibt.
    ///
    /// **Die Abbildung laeuft hier, nicht im Schreiber.** `HomeCard` traegt `CachedChannel`, also ein SwiftData-Modell — nicht
    /// `Sendable`. Ueber die Actor-Grenze zum Schreiber geht nur `TopShelfStageFile`, ein reiner Werttyp.
    ///
    /// **Zum Sweep:** Ein Leser mit der alten Datei kann ein eben gelöschtes Bild vermissen — eine Kachel fehlt kurz,
    /// `topShelfContentDidChange` löst sofort eine neue Abfrage aus.
    static func publish(
        order: TopShelfStageMapping.Order,
        captureNow: @escaping @MainActor @Sendable () -> TitleListCapture?,
        markNow: @escaping @MainActor @Sendable () -> Set<HiddenGroupKey>?,
        locks: @escaping @MainActor @Sendable () -> ContentLockSnapshot,
        prove: @escaping TopShelfStageMapping.LockProof
    ) async {
        await queue.enqueue {
            await publishNow(order: order, captureNow: captureNow, markNow: markNow, locks: locks, prove: prove)
        }
    }

    /// Ein Lauf nach dem anderen: Sonst löscht der Sweep eines älteren Laufs
    /// die eben besorgten Bilder eines neueren. Auch `publishEmpty` reiht sich hier ein.
    private static let queue = TopShelfPublishQueue()

    private static func publishNow(
        order: TopShelfStageMapping.Order,
        captureNow: @escaping @MainActor @Sendable () -> TitleListCapture?,
        markNow: @escaping @MainActor @Sendable () -> Set<HiddenGroupKey>?,
        locks: @escaping @MainActor @Sendable () -> ContentLockSnapshot,
        prove: @escaping TopShelfStageMapping.LockProof
    ) async {
        guard let writer, let imageStore else { return }
        // Der Zeitstempel der Datei (`now`) wird beim Aufruf von `settle` genommen, vor den Bildern.
        let hands = TopShelfStageMapping.Hands(
            ensureImages: { await ensureImages($0, in: imageStore) },
            captureNow: captureNow, markNow: markNow, locksNow: locks, prove: prove
        )
        // **Grenze (B-984, Nutzerentscheid 2026-12-18):** `settle` prüft Abbruch und Laufmarke zuletzt auf dem MainActor; die
        // Mutation selbst läuft im Actor `writer`. Wird der Reihenaufbau genau während dieser Übergabe ersetzt, schreibt oder leert
        // dieser Lauf noch den Stand, der bei seiner letzten Prüfung galt. Das heilt sich: Der Nachfolger reiht sich in dieselbe
        // serielle `queue` ein und schreibt erst nach dem Ende dieses Laufs (`TopShelfPublishQueueTests.runsDoNotOverlap`). Ein
        // Freigabezähler im Schreiber würde das Fenster schließen, ist aber bewusst nicht gebaut.
        let nachweis: TopShelfStageFile
        switch await TopShelfStageMapping.settle(order: order, policy: .standard, now: .now, hands: hands) {
        case .skip:
            return
        case .clear:
            await publishEmptyNow()
            return
        case .write(let file):
            nachweis = file
        }
        guard await writeReporting("publish", { try await writer.write(nachweis) }) else { return }
        await imageStore.sweep(keeping: Set(nachweis.entries.map(\.imageFile)))
        // Der Anstoß gehört ZUM Tausch: Ohne ihn liest das System die neue Datei erst irgendwann.
        // Deshalb steht er hier und nicht bei den Aufrufern — sonst gäbe es Schreibwege ohne ihn.
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    /// Holt fehlende Bilder, höchstens `maxParallelImageLoads` gleichzeitig. Existiert die Datei
    /// schon, ist `ensureImage` nur eine Existenzprüfung — kein Netz bei gleichbleibenden Titeln.
    /// Nach jeder Wartegrenze wird der Abbruch geprüft; ein überholter Lauf startet nichts Neues.
    private static func ensureImages(
        _ anfragen: [TopShelfStageMapping.ImageRequest], in store: TopShelfImageStore
    ) async -> [TopShelfDeepLink: TopShelfImageFile] {
        await withTaskGroup(of: (TopShelfDeepLink, TopShelfImageFile?).self) { group in
            var offen = anfragen.makeIterator()
            var ergebnis: [TopShelfDeepLink: TopShelfImageFile] = [:]
            func starteNaechste() {
                guard !Task.isCancelled, let anfrage = offen.next() else { return }
                group.addTask { (anfrage.link, await store.ensureImage(for: anfrage.source)) }
            }
            for _ in 0..<maxParallelImageLoads { starteNaechste() }
            while let (link, datei) = await group.next() {
                if let datei { ergebnis[link] = datei }
                starteNaechste()
            }
            return ergebnis
        }
    }

    /// Invariante N4: Quelle weg, App zurückgesetzt. Eine geschriebene leere Datei ist eine
    /// Aussage; ein stehengelassener Altbestand behauptet Titel, die es nicht mehr gibt.
    static func publishEmpty() async {
        await queue.enqueue { await publishEmptyNow() }
    }

    private static func publishEmptyNow() async {
        guard let writer else { return }
        guard await writeReporting(
            "publishEmpty", { try await writer.writeEmpty(generatedAt: .now) }
        ) else { return }
        // Erst die leere Datei, dann die Bilder: Ein Leser sieht nie eine Datei mit Verweisen
        // auf schon gelöschte Bilder, die er für gültig hielte.
        await imageStore?.removeAll()
        TVTopShelfContentProvider.topShelfContentDidChange()
    }
}
#endif
