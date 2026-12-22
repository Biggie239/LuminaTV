import Foundation
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import SwiftUI
import IPTVDownloads
import IPTVPlayerSession

/// Der Zugang der Oberfläche zur Download-Funktion (B-624-Neuentwurf, PR 4).
///
/// **Eine Naht mit genau zwei Aufgaben:** Sie hält die Plattform-Weiche an einer einzigen Stelle,
/// und sie macht den Weg für Tests und Vorschauen austauschbar. Downloads gibt es nur auf iOS;
/// ohne diesen Typ stünden `#if os(iOS)` verstreut in den Views, und jede neue Aufrufstelle
/// müsste die Weiche erneut richtig treffen.
///
/// Auf tvOS übersetzt der Typ unverändert und antwortet immer `.unavailable` — kein toter Code,
/// sondern eine ehrliche Antwort: Dort gibt es keine Downloads.
/// **Ein Wert, kein Objekt, und bewusst ohne Actor-Bindung.** Er hält nur zwei Funktionen und
/// keinen Zustand; ihn an den Main-Actor zu binden hieße, den Umgebungs-Standardwert dort
/// erzeugen zu müssen, wo SwiftUI ihn nicht erzeugen darf. Braucht PR 5 beobachtbaren Zustand,
/// bekommt er ihn dann — nicht auf Vorrat.
struct DownloadUIController: Sendable {

    /// Injizierbar, damit Vorschauen und Tests ohne echte Ablage auskommen.
    let acquireLease: @Sendable (UUID) async -> DownloadLeaseOutcome
    let releaseLease: @Sendable (UUID) async -> Void
    /// B-859 PR 2: Wiedergabe-Sperre je Quelle; auf Apple TV ein No-op (keine Downloads).
    let beginHold: @Sendable (UUID, PlaybackStartPermit) async -> Bool
    let endHold: @Sendable (UUID) async -> Void
    /// B-860 PR 2c: Verdrängung der Wiedergabe durch ein anderes Gerät (Strom je Quelle). Ohne
    /// Präsenz-Anbindung ein sofort beendeter Strom.
    let displacements: @Sendable (UUID) async -> AsyncStream<PlaybackDisplacement?>
    /// B-859 Teil 1: Auskunft für den Dialog vor dem Wiedergabestart.
    let assess: @Sendable (UUID) async -> PlaybackStartAssessment
    /// B-860 PR 3a: Die Auskunft für den Wiedergabestart samt fremder Belegung. Ohne eigene Angabe
    /// gilt `assess` (Tests, Vorschauen).
    let assessForPlayback: @Sendable (UUID, PlaybackStartPermit) async -> PlaybackStartAssessment
    /// Das Konto mit Verbindungsgrenze 1 für den einmaligen Kontohinweis — **aus dem gespeicherten
    /// Wert, ohne Anbieterabfrage.** Der Hinweis steht vor dem Einreihen; eine Live-Abfrage hielte
    /// jeden Download-Tap bis zu fünf Sekunden auf, gerade wenn ein laufender Download die einzige
    /// Verbindung belegt. Ohne eigene Angabe gilt das Konto aus `assess` (Tests, Vorschauen).
    let noticeAccount: @Sendable (UUID) async -> String?
    /// B-860 PR 3b: Bitte um Vorfahrt an das Gerät, das die Quelle belegt (lokales Netz).
    let askToYield: @Sendable (UUID, PlaybackStartPermit) async -> PlaybackYieldOutcome
    /// Liefert die angelegte Zeile zurück: Nur mit ihrer Kennung lässt
    /// sich das Vorschaubild schon beim Einreihen sichern — vorher warf diese Naht den Rückgabewert
    /// weg, obwohl der Dienst dahinter ihn längst lieferte.
    let enqueue: @Sendable (DownloadRequest) async -> DownloadSnapshot?
    private(set) var cancelDownload: @Sendable (UUID) async -> DownloadActionOutcome
    let retryDownload: @Sendable (UUID, Bool, UUID?) async -> DownloadActionOutcome
    let beginRetryTrace: @Sendable (DownloadSnapshot) async -> UUID?
    let recordRetryTrace: @Sendable (UUID, DownloadRetryTraceEventKind) async -> Void
    private(set) var removeDownload: @Sendable (UUID) async -> DownloadActionOutcome
    private(set) var removeIdleDownload: @Sendable (UUID) async -> DownloadActionOutcome
    /// Die Netzlage samt Kaltstart-Frist — `nil` heißt **unbekannt**, nicht „offline".
    let networkClass: @Sendable () async -> DownloadNetworkClass?
    /// Fortlaufende Netzänderungen für Oberflächen, die sichtbar bleiben.
    let networkClassUpdates: @Sendable () async -> AsyncStream<DownloadNetworkClass>
    /// B-860: Quelle → Name des anderen eigenen Geräts, das ihren Zugang gerade belegt. Laufzeit-
    /// Auskunft des Koordinators; der Name wird nie gespeichert.
    let remoteBlockUpdates: @Sendable () async -> AsyncStream<[UUID: String]>
    /// Die dauerhaften Wünsche aus den Einstellungen — injizierbar wie alles andere hier.
    let preferences: @Sendable () -> DownloadStartPreferences
    /// B-677 Teil B: Adresse des lokal gespeicherten Vorschaubilds, sonst `nil`.
    let artworkURL: @Sendable (UUID) async -> URL?
    /// B-677 Teil B / B-954: Legt das Vorschaubild ab, sofern `isStillAllowed` weiter gilt.
    private let storeArtworkWithAllowance: @Sendable (UUID, URL, @escaping @Sendable () -> Bool) async -> Void
    /// B-677 Teil B: Entfernt Bilder ohne Zeile. Die Kennungen MÜSSEN aus einem erfolgreichen
    /// Lesen stammen — eine leere Menge aus einem fehlgeschlagenen Lesen löschte alles.
    let sweepArtwork: @Sendable (Set<UUID>) async -> Void
    /// B-907 PR 6 (E1): Vorab-Abruf von Abschnittsmarken beim Anlegen eines Serien-Downloads (`nil` ohne Dienst
    /// oder im Testmodus). Gebunden über `DownloadUIController.attaching(_:)`.
    private(set) var segmentPrefetch: EpisodeSegmentDownloadPrefetch?

    init(
        acquireLease: @escaping @Sendable (UUID) async -> DownloadLeaseOutcome,
        releaseLease: @escaping @Sendable (UUID) async -> Void,
        beginHold: @escaping @Sendable (UUID, PlaybackStartPermit) async -> Bool = { _, _ in true },
        endHold: @escaping @Sendable (UUID) async -> Void = { _ in },
        displacements: @escaping @Sendable (UUID) async -> AsyncStream<PlaybackDisplacement?> = { _ in
            AsyncStream { $0.finish() }
        },
        assess: @escaping @Sendable (UUID) async -> PlaybackStartAssessment = { _ in .unrestricted },
        assessForPlayback: (@Sendable (UUID, PlaybackStartPermit) async -> PlaybackStartAssessment)? = nil,
        noticeAccount: (@Sendable (UUID) async -> String?)? = nil,
        askToYield: @escaping @Sendable (UUID, PlaybackStartPermit) async -> PlaybackYieldOutcome = { _, _ in .unreachable },
        enqueue: @escaping @Sendable (DownloadRequest) async -> DownloadSnapshot? = { _ in nil },
        cancelDownload: @escaping @Sendable (UUID) async -> DownloadActionOutcome = { _ in .notApplicable },
        retryDownload: @escaping @Sendable (UUID, Bool, UUID?) async -> DownloadActionOutcome = { _, _, _ in .notApplicable },
        beginRetryTrace: @escaping @Sendable (DownloadSnapshot) async -> UUID? = { _ in nil },
        recordRetryTrace: @escaping @Sendable (UUID, DownloadRetryTraceEventKind) async -> Void = { _, _ in },
        removeDownload: @escaping @Sendable (UUID) async -> DownloadActionOutcome = { _ in .notApplicable },
        removeIdleDownload: @escaping @Sendable (UUID) async -> DownloadActionOutcome = { _ in .notApplicable },
        networkClass: @escaping @Sendable () async -> DownloadNetworkClass? = { nil },
        networkClassUpdates: @escaping @Sendable () async -> AsyncStream<DownloadNetworkClass> = {
            AsyncStream { $0.finish() }
        },
        remoteBlockUpdates: @escaping @Sendable () async -> AsyncStream<[UUID: String]> = {
            AsyncStream { $0.finish() }
        },
        preferences: @escaping @Sendable () -> DownloadStartPreferences = { .askEveryTime },
        artworkURL: @escaping @Sendable (UUID) async -> URL? = { _ in nil },
        storeArtwork: @escaping @Sendable (UUID, URL) async -> Void = { _, _ in },
        storeArtworkIfAllowed: (@Sendable (UUID, URL, @escaping @Sendable () -> Bool) async -> Void)? = nil,
        sweepArtwork: @escaping @Sendable (Set<UUID>) async -> Void = { _ in },
        segmentPrefetch: EpisodeSegmentDownloadPrefetch? = nil
    ) {
        self.acquireLease = acquireLease
        self.releaseLease = releaseLease
        self.beginHold = beginHold
        self.endHold = endHold
        self.displacements = displacements
        self.assess = assess
        self.assessForPlayback = assessForPlayback ?? { sourceID, _ in await assess(sourceID) }
        self.noticeAccount = noticeAccount ?? { await assess($0).limit.singleAccount }
        self.askToYield = askToYield
        self.enqueue = enqueue
        self.cancelDownload = cancelDownload
        self.retryDownload = retryDownload
        self.beginRetryTrace = beginRetryTrace
        self.recordRetryTrace = recordRetryTrace
        self.removeDownload = removeDownload
        self.removeIdleDownload = removeIdleDownload
        self.networkClass = networkClass
        self.networkClassUpdates = networkClassUpdates
        self.remoteBlockUpdates = remoteBlockUpdates
        self.preferences = preferences
        self.artworkURL = artworkURL
        self.storeArtworkWithAllowance = storeArtworkIfAllowed ?? { id, url, isStillAllowed in
            guard !Task.isCancelled, isStillAllowed() else { return }
            await storeArtwork(id, url)
        }
        self.sweepArtwork = sweepArtwork
        self.segmentPrefetch = segmentPrefetch
    }

    /// Bindet den Download-Vorab-Abruf für Abschnittsmarken an denselben Controller (B-907 PR 6, E1): Abbrechen und
    /// Entfernen auf jeder Oberfläche widerrufen laufende oder wartende Vorab-Abrufe **synchron**, noch bevor der
    /// Koordinator angesprochen wird. Kopiert per Wert (`var copy = self`), damit künftige Felder erhalten bleiben.
    func attaching(_ prefetch: EpisodeSegmentDownloadPrefetch?) -> DownloadUIController {
        guard let prefetch else { return self }
        var copy = self
        let baseCancel = cancelDownload
        let baseRemove = removeDownload
        let baseRemoveIdle = removeIdleDownload
        copy.cancelDownload = { id in prefetch.revoke(downloadID: id); return await baseCancel(id) }
        copy.removeDownload = { id in prefetch.revoke(downloadID: id); return await baseRemove(id) }
        copy.removeIdleDownload = { id in prefetch.revoke(downloadID: id); return await baseRemoveIdle(id) }
        copy.segmentPrefetch = prefetch
        return copy
    }

    // MARK: - Absichten

    /// Die Entscheidung vor dem Einreihen — Netzlage holen, dann die reine Regel fragen.
    ///
    /// Die Frist steckt in `networkClass`: Direkt nach dem Start ist die Lage kurz unbekannt, und
    /// ohne kurzes Warten fragte der Dialog im Mobilfunk nicht nach. Unbegrenzt zu warten wäre
    /// die andere Falle — dann hinge der Tap.
    func startPrompt(allowsCellular: Bool, expectedByteCount: Int64?) async -> DownloadStartPrompt {
        DownloadStartPromptPlan.prompt(
            allowsCellular: allowsCellular,
            expectedByteCount: expectedByteCount,
            networkClass: await networkClass(),
            preferences: preferences()
        )
    }

    /// Einmaliger Hinweis je Konto (B-859, B-933): Bereitet ein kontogebundenes Ticket vor, wenn
    /// das Konto der Quelle die Verbindungsgrenze 1 hat und der Hinweis noch nicht bestätigt wurde.
    /// Schreibt den Merker **nicht** beim Nachschlag, sondern erst bei synchroner Bestätigung
    /// (`ticket.acknowledge()`). Lokal je Gerät, nie synchronisiert; Playlist- und Xtream-Fassung
    /// teilen denselben Kontoschlüssel.
    func prepareConnectionNotice(forSource sourceID: UUID) async -> ConnectionNoticeTicket? {
        guard let account = await noticeAccount(sourceID) else { return nil }
        let key = "connectionNoticeShown.\(account)"
        guard !UserDefaults.standard.bool(forKey: key) else { return nil }
        return ConnectionNoticeTicket {
            UserDefaults.standard.set(true, forKey: key)
        }
    }

    /// Sammelstart und Dialogtext müssen dieselbe Netzaufnahme verwenden.
    func seasonStartPrompt(
        allowsCellular: Bool
    ) async -> (prompt: DownloadStartPrompt, networkClass: DownloadNetworkClass?) {
        let currentNetworkClass = await networkClass()
        let prompt = DownloadStartPromptPlan.prompt(
            allowsCellular: allowsCellular,
            expectedByteCount: nil,
            networkClass: currentNetworkClass,
            preferences: preferences()
        )
        return (prompt, currentNetworkClass)
    }

    /// Wiederholungen speisen den bereits gemessenen Kontext vollständig zurück in die Regel.
    /// Beim ersten Start bleibt die Größe ehrlich unbekannt; eine zweite Anbieteranfrage gibt es
    /// weiterhin nicht.
    func retryPrompt(for download: DownloadSnapshot) async -> DownloadStartPrompt {
        DownloadStartPromptPlan.promptForRetry(
            download: download,
            networkClass: await networkClass(),
            preferences: preferences()
        )
    }

    struct RetryPreparation: Sendable {
        let traceID: UUID?
        let seed: DownloadRequestSeed
        let prompt: DownloadStartPrompt
        let rowID: UUID
    }

    /// Beginnt die Spur direkt am Tap. So bleibt auch ein fehlender Seed sichtbar, statt vor der
    /// eigentlichen Retry-Naht lautlos zu verschwinden.
    func prepareRetry(for download: DownloadSnapshot) async -> RetryPreparation? {
        let traceID = await beginRetryTrace(download)
        guard let seed = DownloadRequestSeed(snapshot: download) else {
            if let traceID { await recordRetryTrace(traceID, .seedUnavailable) }
            return nil
        }
        let prompt = await retryPrompt(for: download)
        if let traceID {
            let kind: DownloadRetryPromptKind = switch prompt {
            case .start: .start
            case .askCellular: .askForCellular
            }
            await recordRetryTrace(traceID, .promptPrepared(kind))
        }
        return RetryPreparation(traceID: traceID, seed: seed, prompt: prompt, rowID: download.id)
    }

    func dismissRetry(_ preparation: RetryPreparation) async {
        guard let traceID = preparation.traceID else { return }
        await recordRetryTrace(traceID, .promptDismissed)
    }

    @discardableResult
    func confirmRetry(
        _ preparation: RetryPreparation, allowsCellular: Bool
    ) async -> DownloadActionOutcome {
        if let traceID = preparation.traceID {
            await recordRetryTrace(traceID, .promptConfirmed)
        }
        let outcome = await retry(
            preparation.seed,
            id: preparation.rowID,
            allowsCellular: allowsCellular,
            traceID: preparation.traceID
        )
        if let traceID = preparation.traceID {
            let diagnosticOutcome: DownloadRetryCoordinatorOutcome = switch outcome {
            case .done: .done
            case .notApplicable: .notApplicable
            case .rejectedPlaybackActive: .rejectedPlaybackActive
            }
            await recordRetryTrace(traceID, .coordinatorReturned(diagnosticOutcome))
        }
        return outcome
    }

    /// Reiht ein. **Die Mobilfunk-Freigabe wird nie stillschweigend entzogen** — die Registry
    /// hebt sie an einer bestehenden Zeile an, nimmt sie aber nicht zurück.
    /// Reiht ein und sichert das Vorschaubild.
    ///
    /// `seriesPosterURL` liefert den angereicherten Treffer zu einem Serientitel — **derselbe
    /// Weg und dasselbe Opt-in-Gate, die auch die Downloads-Liste benutzt**. Die Aufrufstellen
    /// reichen ihn herein, weil der geteilte Loader in der Umgebung hängt; Filme brauchen ihn
    /// nicht und lassen ihn weg.
    @discardableResult
    func start(
        _ seed: DownloadRequestSeed,
        allowsCellular: Bool,
        seriesIMDbID: String? = nil,
        seriesPosterURL: @MainActor @Sendable (String) async -> String? = { _ in nil }
    ) async -> DownloadSnapshot? {
        let prefetchEpoch = segmentPrefetch?.currentEpoch()
        guard let snapshot = await enqueue(
            seed.request(allowsCellular: allowsCellular)
        ) else { return nil }
        prefetchSegmentsIfEligible(for: snapshot, seed: seed, seriesIMDbID: seriesIMDbID, epoch: prefetchEpoch)
        var resolvedPosterURL: String?
        if let seriesTitle = seed.episodeSeriesTitle {
            resolvedPosterURL = await seriesPosterURL(seriesTitle)
        }
        await storeResolvedArtwork(
            for: snapshot, seed: seed, seriesPosterURL: resolvedPosterURL
        )
        return snapshot
    }

    /// Reiht ein Sammelstart-Ziel ohne Artwork-Nachschlag ein.
    ///
    /// Sammelstarts müssen ihre sichtbaren Ziele zuerst an den Coordinator übergeben. Das
    /// gemeinsame Serienposter wird erst danach aufgelöst, damit ein langsamer optionaler
    /// Nachschlag keine bestätigte Einreihung blockiert.
    @discardableResult
    func enqueueForSeason(
        _ seed: DownloadRequestSeed, allowsCellular: Bool,
        seriesIMDbID: String? = nil, prefetchEpoch: UInt64? = nil
    ) async -> DownloadSnapshot? {
        let epoch = prefetchEpoch ?? segmentPrefetch?.currentEpoch()
        guard let snapshot = await enqueue(seed.request(allowsCellular: allowsCellular)) else { return nil }
        prefetchSegmentsIfEligible(for: snapshot, seed: seed, seriesIMDbID: seriesIMDbID, epoch: epoch)
        return snapshot
    }

    /// Sichert das bereits aufgelöste Serienposter für die neuen Zeilen eines Sammelstarts.
    ///
    /// Die Liste enthält ausschließlich Snapshots, deren Einreihung bereits angenommen wurde.
    /// Dadurch gibt es hier weder einen zweiten Enqueue-Versuch noch einen Rückrollpfad.
    func storeArtworkForSeason(
        _ downloads: [(snapshot: DownloadSnapshot, seed: DownloadRequestSeed)],
        resolvedSeriesPosterURL: String?
    ) async {
        for download in downloads {
            await storeResolvedArtwork(
                for: download.snapshot,
                seed: download.seed,
                seriesPosterURL: resolvedSeriesPosterURL
            )
        }
    }

    private func storeResolvedArtwork(
        for snapshot: DownloadSnapshot,
        seed: DownloadRequestSeed,
        seriesPosterURL: String?
    ) async {
        let entschieden = DownloadArtworkPlan.posterURL(
            hasSeriesTitle: seed.episodeSeriesTitle != nil,
            seriesPosterURL: seriesPosterURL,
            channelPosterURL: nil,
            channelLogoURL: seed.providerArtworkURL
        )
        if let entschieden, let url = URL(string: entschieden) {
            await storeArtwork(snapshot.id, url)
        }
    }

    /// Wiederholen samt optionaler Mobilfunk-Beförderung als ein atomarer Auftrag (B-933).
    @discardableResult
    func retry(
        _ seed: DownloadRequestSeed, id: UUID, allowsCellular: Bool, traceID: UUID? = nil
    ) async -> DownloadActionOutcome {
        await retryDownload(id, allowsCellular, traceID)
    }

}

extension DownloadUIController {
    /// Der Produktionsweg. (In einer Erweiterung, damit der Strukturkörper unter dem Längengrenzwert bleibt.)
    static func live(lockBox: ContentLockSnapshotBox) -> DownloadUIController {
        #if os(iOS)
        DownloadUIController(
            acquireLease: { await DownloadService.shared.acquirePlaybackLease(id: $0) },
            releaseLease: { await DownloadService.shared.releasePlaybackLease(id: $0) },
            // B-860 PR 2c: Die Präsenz lebt genau so lange wie die Sperre. Gemeldet wird **nach** dem
            // Erfolg (`holdDidBegin` ist ein bloßes Einreihen, der Start wartet nie darauf) und beim
            // Ende **vor** dem Koordinator, damit ein sofortiger Neustart nie vor dem Ende einsortiert wird.
            beginHold: {
                let granted = await DownloadService.shared.beginPlaybackHold(sourceID: $0, permit: $1)
                if granted { PlaybackPresencePublisher.shared.holdDidBegin(sourceID: $0, permit: $1) }
                return granted
            },
            endHold: {
                PlaybackPresencePublisher.shared.holdDidEnd(sourceID: $0)
                await DownloadService.shared.endPlaybackHold(sourceID: $0)
            },
            displacements: { await PlaybackPresencePublisher.shared.displacementUpdates(sourceID: $0) },
            // B-860 PR 3a: Für den Wiedergabestart zusätzlich die fremde Belegung laut iCloud-Stand.
            assessForPlayback: { await playbackAssessmentWithForeignOccupant(sourceID: $0, permit: $1) },
            // Der Kontohinweis beim Download-Start liest nur den gespeicherten Wert: Er wartet weder auf
            // iCloud noch auf den Anbieter, sonst hinge das Einreihen (iPad-Befund 2026-11-06).
            noticeAccount: { await DownloadService.shared.playbackAccount(forSource: $0) },
            askToYield: { await PlaybackPresencePublisher.shared.requestYield(forSource: $0, permit: $1) },
            enqueue: { await DownloadService.shared.enqueue($0, lockBox: lockBox) },
            cancelDownload: { await DownloadService.shared.cancelDownload(id: $0) },
            retryDownload: { await DownloadService.shared.retryDownload(id: $0, allowsCellular: $1, traceID: $2, lockBox: lockBox) },
            beginRetryTrace: { await DownloadService.shared.beginRetryTrace(for: $0) },
            recordRetryTrace: { await DownloadService.shared.recordRetryTrace(id: $0, kind: $1) },
            removeDownload: { await DownloadService.shared.removeDownload(id: $0) },
            removeIdleDownload: { await DownloadService.shared.removeIdleDownload(id: $0) },
            // Zwei Sekunden Frist: lang genug fuer die erste Pfadmeldung nach einem Kaltstart,
            // kurz genug, dass ein Tap nicht spuerbar haengt.
            networkClass: { await DownloadService.shared.awaitInitialNetworkClass(graceMilliseconds: 2_000) },
            networkClassUpdates: { await DownloadService.shared.networkClassUpdates() },
            remoteBlockUpdates: { await DownloadService.shared.remoteBlockUpdates() },
            preferences: { .stored() },
            artworkURL: { await DownloadService.shared.artworkStore.imageURL(rowID: $0) },
            storeArtworkIfAllowed: { await DownloadService.shared.artworkStore.storeIfMissing(rowID: $0, from: $1, isStillAllowed: $2) },
            sweepArtwork: { await DownloadService.shared.artworkStore.sweep(keepingRowIDs: $0) }
        )
        #else
        // Apple TV kennt keine Downloads (Produktentscheidung B-624). Die Wiedergabe-Sperre ist dort ein reiner
        // Ereignisgeber für die Präsenz (B-860 PR 2c): kein Download, der pausieren könnte, aber der Apple TV
        // meldet seine Wiedergabe und kann weichen.
        .presenceOnly(publisher: .shared)
        #endif
    }
}

extension DownloadUIController {
    /// Die Verdrahtung **ohne Downloads**: Lease nie verfügbar, Sperre nur als Ereignisgeber für die Präsenz,
    /// Auskunft vom Publisher. Plattformneutral, damit das iOS-Testbündel dieselbe Verdrahtung
    /// prüft, die Apple TV benutzt; der tvOS-Zweig von `live()` ruft sie nur noch auf.
    static func presenceOnly(publisher: PlaybackPresencePublisher) -> DownloadUIController {
        DownloadUIController(
            acquireLease: { _ in .unavailable },
            releaseLease: { _ in },
            beginHold: {
                publisher.holdDidBegin(sourceID: $0, permit: $1)
                return true
            },
            endHold: { publisher.holdDidEnd(sourceID: $0) },
            displacements: { await publisher.displacementUpdates(sourceID: $0) },
            assessForPlayback: { await publisher.assessmentWithoutCoordinator(forSource: $0, permit: $1) },
            askToYield: { await publisher.requestYield(forSource: $0, permit: $1) }
        )
    }
}

/// Die Auskunft für den Wiedergabestart samt fremder Belegung (B-860 PR 3a).
///
/// **iOS:** die Auskunft des Koordinators (frischt die Grenze budgetiert auf) plus, bei Grenze 1, der Fremde laut
/// iCloud-Stand. Der Publisher wartet dafür höchstens 2 s und nur dort; ein eigener Download hat im Gate Vorrang und
/// eine gehaltene Sperre fragt nie — dann wäre jede Wartezeit vergeudet.
///
/// **Apple TV:** Ohne Koordinator baut der Publisher die Auskunft selbst — Konto aus dem Resolver des Dienstes (eine
/// budgetierte Abfrage, die der folgende `beginHold` wiederverwendet), eigene Sperren aus dem Buch, Fremder aus iCloud.
private func playbackAssessmentWithForeignOccupant(
    sourceID: UUID, permit: PlaybackStartPermit
) async -> PlaybackStartAssessment {
    #if os(iOS)
    let base = await DownloadService.shared.playbackStartAssessment(sourceID: sourceID)
    guard let account = base.limit.singleAccount else { return base }
    let lookup = await PlaybackPresencePublisher.shared.startLookup(
        forSource: sourceID, knownAccount: account,
        skipForeign: base.transfer != nil || base.ownHoldCount > 0,
        permit: permit
    )
    return base.withForeign(lookup.foreign)
    #else
    return await PlaybackPresencePublisher.shared.assessmentWithoutCoordinator(forSource: sourceID, permit: permit)
    #endif
}

extension DownloadUIController: PlaybackFileLeasing {
    func acquirePlaybackLease(_ downloadID: UUID) async -> DownloadLeaseOutcome {
        await acquireLease(downloadID)
    }

    func releasePlaybackLease(_ downloadID: UUID) async {
        await releaseLease(downloadID)
    }
}

extension DownloadUIController: PlaybackSourceHolding {
    func beginPlaybackHold(sourceID: UUID, permit: PlaybackStartPermit) async -> Bool {
        await beginHold(sourceID, permit)
    }
    func endPlaybackHold(sourceID: UUID) async { await endHold(sourceID) }
    func displacementUpdates(sourceID: UUID) async -> AsyncStream<PlaybackDisplacement?> {
        await displacements(sourceID)
    }
    func playbackStartAssessment(sourceID: UUID, permit: PlaybackStartPermit) async -> PlaybackStartAssessment {
        await assessForPlayback(sourceID, permit)
    }
    func requestYield(sourceID: UUID, permit: PlaybackStartPermit) async -> PlaybackYieldOutcome {
        await askToYield(sourceID, permit)
    }
}

extension EnvironmentValues {
    /// Fail-closed Standardwert vor der Injektion durch `AppBootstrapView` (B-933): startet keine
    /// Downloads ohne die an `ParentalControlModel` gebundene Sperrkiste.
    @Entry var downloadUIController: DownloadUIController = .live(lockBox: ContentLockSnapshotBox(.lockEverything))
}

extension View {
    /// Hält sichtbare Download-Oberflächen am einzigen Netzstrom des Coordinators.
    func downloadNetworkClassUpdates(
        _ controller: DownloadUIController, networkClass: Binding<DownloadNetworkClass?>
    ) -> some View {
        task {
            for await updatedNetworkClass in await controller.networkClassUpdates() {
                networkClass.wrappedValue = updatedNetworkClass
            }
        }
    }
}

extension View {
    /// Hält die Downloads-Liste am Beobachterstrom „welches Gerät blockiert welche Quelle" (B-860).
    func downloadRemoteBlockUpdates(
        _ controller: DownloadUIController, blocks: Binding<[UUID: String]>
    ) -> some View {
        task {
            for await updated in await controller.remoteBlockUpdates() {
                blocks.wrappedValue = updated
            }
        }
    }
}

/// Der Wert-Eingang für einen Download-Wunsch aus der Oberfläche.
///
/// **Die UI reicht nie mehr weiter als das.** Kein Snapshot der Quelle, keine Adresse, kein Pfad
/// — nur die Identität des Titels. Alles Weitere weiß der Downloader selbst.
struct DownloadRequestSeed: Sendable, Equatable {
    let streamID: String
    let sourceID: UUID
    let kind: ChannelKind
    let displayTitle: String
    let episodeSeriesTitle: String?
    let containerExtension: String?
    let normalizedStreamKey: String?
    /// B-695: das Anbieterbild, das die aufrufende Ansicht kennt — **ausdrücklich als eigener
    /// Parameter** und nicht aus `PlayableItem.logoURL` gezogen. Dessen Vertrag ist „Sender-
    /// Metadaten fürs Live-Overlay"; ihn hier stillschweigend umzuwidmen wäre eine Änderung, die
    /// niemand an seiner Aufrufstelle sähe.
    let providerArtworkURL: String?
    /// B-876 PR 8: Gruppentitel des Katalogeintrags beim Einreihen — damit der Download der Sperre
    /// seiner Kategorie folgt, auch wenn die Katalogzeile später fehlt. `nil`, wenn die aufrufende
    /// Ansicht keinen kennt (dann gilt Nutzerentscheid 5: sichtbar).
    let groupTitle: String?
    /// Elternserie einer Xtream-Folge (B-876 PR 8): Die Sperr-Prüfung urteilt mit ihrer heutigen Kategorie.
    let parentSeriesStreamID: String?
    /// Staffel und Folge für den Vorab-Abruf beim Anlegen eines Serien-Downloads (B-907 PR 6); `nil` bei Filmen und
    /// Wiederholungen bestehender Zeilen.
    let episodeNumbering: EpisodeNumbering?

    /// `nil` ohne Quelle oder bei Live: Beides ist nicht herunterladbar, und ein Download-Knopf
    /// darf dort gar nicht erst erscheinen.
    init?(item: PlayableItem, providerArtworkURL: String? = nil, groupTitle: String? = nil,
          parentSeriesStreamID: String? = nil) {
        guard let sourceID = item.sourceID, item.kind != .live else { return nil }
        self.providerArtworkURL = providerArtworkURL
        self.groupTitle = groupTitle ?? item.groupTitle
        self.parentSeriesStreamID = parentSeriesStreamID ?? item.parentSeriesStreamID
        self.episodeNumbering = item.episodeNumbering
        self.streamID = item.streamID
        self.sourceID = sourceID
        self.kind = item.kind
        self.displayTitle = item.title
        self.episodeSeriesTitle = item.seriesTitle
        self.containerExtension = item.containerExtension
        self.normalizedStreamKey = item.normalizedStreamKey
    }

    /// Aus einer bestehenden Zeile — für Wiederholen samt Mobilfunk-Beförderung.
    init?(snapshot: DownloadSnapshot) {
        guard let sourceID = snapshot.sourceID else { return nil }
        // Der Wiederhol-Weg trägt das Bild mit. Verlöre er es, bekäme eine Zeile, die zwischen
        // Schnappschuss und Wiederholung entfernt und neu angelegt wird, keins mehr.
        self.providerArtworkURL = snapshot.providerArtworkURL
        self.groupTitle = snapshot.groupTitle
        self.parentSeriesStreamID = snapshot.parentSeriesStreamID
        self.episodeNumbering = nil
        self.streamID = snapshot.streamID
        self.sourceID = sourceID
        self.kind = snapshot.kind
        self.displayTitle = snapshot.displayTitle
        self.episodeSeriesTitle = snapshot.episodeSeriesTitle
        self.containerExtension = snapshot.containerExtension
        self.normalizedStreamKey = snapshot.normalizedStreamKey
    }

    func request(allowsCellular: Bool) -> DownloadRequest {
        DownloadRequest(
            streamID: streamID,
            sourceID: sourceID,
            kind: kind,
            displayTitle: displayTitle,
            episodeSeriesTitle: episodeSeriesTitle,
            containerExtension: containerExtension,
            normalizedStreamKey: normalizedStreamKey,
            allowsCellular: allowsCellular,
            providerArtworkURL: providerArtworkURL,
            groupTitle: groupTitle,
            parentSeriesStreamID: parentSeriesStreamID
        )
    }
}

extension DownloadUIController {
    func storeArtwork(_ id: UUID, _ url: URL, isStillAllowed: @escaping @Sendable () -> Bool = { true }) async {
        await storeArtworkWithAllowance(id, url, isStillAllowed)
    }
}
