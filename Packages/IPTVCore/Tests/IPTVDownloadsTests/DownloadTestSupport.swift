import Foundation
import IPTVModels
import SwiftData
import Testing
@testable import IPTVDownloads

/// Eigener Container nur für die Download-Registry (B-624-Neuentwurf).
///
/// Seit PR 2 ist `DownloadedMedia` im App-Schema angemeldet; dieser Container bleibt trotzdem
/// eigenständig, weil die Download-Suiten dadurch weder die übrigen Modelle noch deren Fixtures
/// mitschleppen. Der Nachweis, dass der Typ tatsächlich lokal registriert ist und ein
/// Bestands-Store danach weiter öffnet, liegt in `DownloadSchemaTests` — bewusst dort und nicht
/// hier, damit dieser Helfer nicht selbst zur Behauptung wird.
func makeDownloadContainer() throws -> ModelContainer {
    let schema = Schema([
        DownloadedMedia.self, DownloadAttemptAlias.self,
        OfflineDownload.self, DownloadAttempt.self, DownloadStorageMigrationState.self
    ])
    return try ModelContainer(
        for: schema,
        configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
    )
}

/// Derselbe Container, aber **auf der Platte** — für Zusicherungen über einen echten Kaltstart.
///
/// Der speicherbasierte Container oben kann eine Frage nicht beantworten: ob ein Zustand das Ende
/// des Prozesses überlebt. Wer denselben Kontext weiterbenutzt, sieht auch eine Änderung, die nie
/// gespeichert wurde. Für Tests, die „auch über einen Neustart hinweg" behaupten, ist das zu
/// schwach; sie öffnen diese Datei danach mit einem frischen Container erneut.
func makeDownloadContainer(at url: URL) throws -> ModelContainer {
    let schema = Schema([
        DownloadedMedia.self, DownloadAttemptAlias.self,
        OfflineDownload.self, DownloadAttempt.self, DownloadStorageMigrationState.self
    ])
    return try ModelContainer(
        for: schema,
        configurations: ModelConfiguration(schema: schema, url: url)
    )
}

/// Erzeugt eine reguläre neue Downloadzeile direkt im Testkontext. Das ist nur für Fälle gedacht,
/// die persistierte Metadaten wie Erstellzeit oder eine nachträglich verlorene Quelle präparieren
/// müssen und deshalb nicht über `enqueue` gehen können.
@discardableResult
func insertOfflineDownload(
    in context: ModelContext,
    streamID: String,
    sourceID: UUID? = UUID(),
    displayTitle: String = "Film",
    createdAt: Date = .now
) -> OfflineDownload {
    let download = OfflineDownload(
        streamID: streamID,
        sourceID: sourceID ?? UUID(),
        kind: .vod,
        displayTitle: displayTitle
    )
    download.sourceID = sourceID
    download.createdAt = createdAt
    let attempt = DownloadAttempt(
        downloadID: download.id,
        status: .queued,
        isPlaceholder: true
    )
    attempt.download = download
    download.attempts.append(attempt)
    download.currentAttemptID = attempt.attemptID
    context.insert(download)
    return download
}

extension DownloadCoordinator {
    /// Die ungebundene Form der Wiedergabe-Sperre — die Aufrufform der Tests vor B-907 PR 3b.
    ///
    /// Es gibt sie nur im Testziel: In Produktionscode steht die Freigabe immer ausdrücklich da,
    /// ohne Vorgabewert. Wer den Code der Basis prüft, ruft so; Tests der gebundenen Wege rufen
    /// `beginPlaybackHold(sourceID:permit:)` mit einer Freigabe aus `PlaybackStartPermitSource`.
    @discardableResult
    func beginPlaybackHold(sourceID: UUID) async -> Bool {
        await beginPlaybackHold(sourceID: sourceID, permit: .unconditional)
    }
}

extension DownloadCoordinator {
    /// Spritzt eine **bedingte** Sperre in den Zustand, ohne sie über `beginPlaybackHold` zu
    /// erwerben — für Tests, die den Zustand „nur gebundene Sperren halten das Konto" an einer
    /// Stelle brauchen, an der ein echter Erwerb ihn nicht herstellen könnte (zum Beispiel mitten im
    /// Fortsetz-Start). Gibt die Kennung für `removeInjectedConditionalHold` zurück.
    func injectConditionalHold(
        sourceID: UUID, account: String, permit: PlaybackStartPermit
    ) -> UUID {
        let id = UUID()
        playbackHolds[account, default: 0] += 1
        holdAccountStacks[sourceID, default: []].append(HoldSlot(id: id, account: account))
        conditionalHolds[id] = ConditionalHold(account: account, permit: permit)
        return id
    }

    /// Lässt eine eingespritzte Sperre einrasten: Der bedingte Eintrag verschwindet, die Sperre bleibt gezählt.
    func latchInjectedConditionalHold(id: UUID) {
        conditionalHolds.removeValue(forKey: id)
    }

    /// Nimmt eine eingespritzte Sperre auf dem Weg der Rücknahme zurück.
    func removeInjectedConditionalHold(id: UUID, sourceID: UUID) async {
        conditionalHolds.removeValue(forKey: id)
        await endPlaybackHold(sourceID: sourceID)
    }
}

extension DownloadCoordinator {
    /// Legt eine **bereits beendete** Pause in den Platz des Kontos — das Fenster, in dem der Task
    /// fertig ist, sein Aufrufer den Platz aber noch nicht geräumt hat (B-931, Restgrenze 3).
    func injectFinishedPause(account: String, outcome: Bool = true) async {
        let finished = Task { outcome }
        _ = await finished.value
        inFlightPauses[account] = InFlightPause(task: finished, token: UUID(), readingStarted: true)
    }
}
