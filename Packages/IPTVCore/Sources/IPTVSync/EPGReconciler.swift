import Foundation
import SwiftData
import IPTVModels

/// Die Schritte eines Abgleich-Durchlaufs, in ihrer Reihenfolge (Plan §23.5). Vor jedem läuft die Prüfung auf
/// Abbruch und auf einen Reset (`ActivityQuiesce`).
public enum EPGReconcileStep: Int, CaseIterable, Sendable {
    /// (1) Aufräumlauf mit erweitertem Besitz (`removeCachesForDeletedSources`).
    case removeCaches
    /// (2) Adressfassungen als gelöscht bekannter Quellen: höchstens **eine** Konten-Aufzählung (A3).
    case purge
    /// (3) Apple-TV-Nachzug der Altadresse (B13).
    case catchUp
    /// (4) Räumregeln R1/R2 je Playlist, nur über `clearOwnStoreIfDue` (A6).
    case clear
    /// (5) Ein laufender Lauf, den der Plan nicht mehr will, wird abgebrochen (E-2 (b)).
    case cancelUnwanted
    /// (6) Ereignis „Lesereihenfolge geändert“, nur bei Änderung gegenüber dem letzten Durchlauf.
    case publishEvent
}

/// **Der leserelevante Zustand der Änderungszeilen und Playlist-Zeilen** (B-905 PR 5c, Plan §23.5/§23.11): die
/// Menge der `changeID` (Anzahl und reihenfolgeunabhängiger Abdruck), die Playlists und, je Playlist, ob die
/// **maßgebliche** Zeile ein Marker-Altfeld trägt (`Source.epgOverrideSetAt`, Regel 3 der Lesereihenfolge). Ein
/// Wechsel dieses Marker-Zustands ändert die Lesereihenfolge, ohne dass eine Änderungszeile entsteht.
///
/// Gleiche Eingaben ergeben dieselbe Kennung, gleich in welcher Reihenfolge sie vorliegen; doppelt eintreffende
/// Zeilen (gleiche `changeID`) zählen einmal wie in `EPGSettings.fold`. Der Abgleich bildet sie aus einem frischen
/// Kontext, der App-Auslöser aus `@Query`-Ergebnissen — beide über denselben Initialisierer.
public struct EPGReadStateID: Equatable, Hashable, Sendable {
    public let rowCount: Int
    public let rowDigest: UInt64
    public let playlistIDs: [UUID]
    public let playlistsWithLegacyField: [UUID]

    public init(changeIDs: some Sequence<UUID>, sources: [Source]) {
        let unique = Set(changeIDs)
        rowCount = unique.count
        rowDigest = unique.reduce(UInt64(0)) { $0 &+ Self.mix($1) }
        playlistIDs = Set(sources.map(\.id)).sorted(by: epgUUIDPrecedes)
        playlistsWithLegacyField = ProgrammeStore.legacyFieldPlaylists(sources).sorted(by: epgUUIDPrecedes)
    }

    /// Ein UUID-Wert → 64 Bit, gut gemischt (SplitMix64-Abschluss); die Summe über alle ist reihenfolgeunabhängig.
    private static func mix(_ id: UUID) -> UInt64 {
        let bytes = id.uuid
        var high: UInt64 = 0
        var low: UInt64 = 0
        withUnsafeBytes(of: bytes) { raw in
            for index in 0..<8 {
                high = high << 8 | UInt64(raw[index])
                low = low << 8 | UInt64(raw[index + 8])
            }
        }
        var value = high ^ (low &* 0x9E37_79B9_7F4A_7C15)
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    /// Liest die Kennung über einen frischen Kontext.
    static func read(from container: ModelContainer) throws -> EPGReadStateID {
        let context = ModelContext(container)
        let ids = try context.fetch(FetchDescriptor<EPGSourceChange>()).map(\.changeID)
        return EPGReadStateID(changeIDs: ids, sources: try context.fetch(FetchDescriptor<Source>()))
    }
}

/// Was ein Durchlauf erreicht hat — für den Koordinator (Vergleichsbasis des Ereignisses) und die Tests.
struct EPGReconcileResult: Equatable, Sendable {
    /// Die Schritte, die bis zum Ende oder bis zum Abbruch gelaufen sind (auch ein gescheiterter, der übersprungen wurde).
    var steps: [EPGReconcileStep] = []
    /// Der Lesezustand dieses Durchlaufs; `nil`, wenn Schritt 6 nicht erreicht wurde oder die Lesung scheiterte.
    var readState: EPGReadStateID?
    /// Ob der Durchlauf alle Schritte durchlaufen hat (nicht abgebrochen).
    var finished: Bool { steps.last == .publishEvent }
}

/// **Der Abgleich-Durchlauf** (B-905 PR 5c, Plan §7.3, §23.5): wiederholbar, jeder Schritt prüft an seiner
/// Schreibstelle unter dem Tor neu (A2). Der Abgleich **fügt nie eine Änderungszeile ein und übernimmt nie** (A5);
/// geräumt wird nur über `clearOwnStoreIfDue` (A6); Fassungen werden nur für als gelöscht bekannte Quellen entfernt
/// (A3, A24). Er läuft nur über den Koordinator (`EPGRefreshCoordinator.requestReconcile`) und nur bei offenem
/// Freigabeschalter (A1).
struct EPGReconciler: Sendable {
    let cache: ChannelCacheRepository
    let container: ModelContainer
    /// Der Apple-TV-Nachzug (`EPGLegacyAdoption.catchUpLocalAddresses`); auf iPhone und iPad ein Nichts.
    let catchUp: @Sendable ([SourceSnapshot]) async throws -> Int
    /// Test-Naht: läuft vor jedem Schritt, nach der Abbruchprüfung.
    var beforeStep: (@Sendable (EPGReconcileStep) async -> Void)?
    /// Die **eine** Sendestelle des Ereignisses „Lesereihenfolge geändert“ (Plan §23.5 Strukturbeleg 6). Tests
    /// zählen hier statt am prozessweiten Sender.
    var postEvent: @Sendable () -> Void = { ProgrammeGenerationEvents.post(sourceID: nil) }

    /// - Parameters:
    ///   - playlists: die Playlists dieses Geräts (Nachzug und Räumen).
    ///   - cancelUnwanted: Schritt 5; liegt beim Koordinator, der die Läufe hält.
    ///   - previousState: der Lesezustand des letzten Durchlaufs; `nil` im ersten Lauf (dann nie ein Ereignis).
    ///   - ownerIsCurrent: Besitz — ist der Koordinator, der diesen Durchlauf hält, noch der aktuelle seines Containers
    ///     (nicht ersetzt, nicht freigegeben)?
    func run(
        playlists: [SourceSnapshot],
        cancelUnwanted: @Sendable () async -> Void,
        previousState: EPGReadStateID?,
        ownerIsCurrent: @escaping @Sendable () -> Bool = { true }
    ) async -> EPGReconcileResult {
        var result = EPGReconcileResult()
        let quiesce = ActivityQuiesce.current
        let epoch = quiesce.epoch
        // **Die eine Prüfung an jeder Schreib- und Löschstelle**: Abbruch, Reset-Sperre samt
        // Epoche (auch ein schon wieder freigegebener Reset) und Besitz. Sie steht vor jedem Schritt, vor jeder
        // Playlist beim Räumen und unmittelbar vor jedem Löschen des Purge.
        let allowed: @Sendable () -> Bool = {
            !Task.isCancelled && quiesce.mayStart() && quiesce.epoch == epoch && ownerIsCurrent()
        }
        for step in EPGReconcileStep.allCases {
            guard allowed() else { return result }
            await beforeStep?(step)
            guard allowed() else { return result }
            switch step {
            case .removeCaches: await removeCaches()
            case .purge: await purgeDeletedSources(epoch: epoch, allowed: allowed)
            case .catchUp: await catchUpAddresses(playlists)
            case .clear: await clearPlaylists(playlists, allowed: allowed)
            case .cancelUnwanted: await cancelUnwanted()
            case .publishEvent:
                result.readState = publish(previousState: previousState)
            }
            result.steps.append(step)
        }
        return result
    }

    // MARK: - Die Schritte

    /// (1) Ein Fehler lässt nur diesen Schritt entfallen; der Aufräumlauf ist selbst wiederholbar.
    private func removeCaches() async {
        do { try await cache.removeCachesForDeletedSources() } catch {
            logQuietFailure(error, "epg-reconcile-remove-caches")
        }
    }

    /// (2) **Eine** Aufzählung der Konten, nur wenn es etwas zu löschen gibt: Gelöscht werden die Fassungen der
    /// Quellen, die die Änderungszeilen als gelöscht kennen. Fassungen unbekannter Quellen bleiben (A22), lebende
    /// Quellen verlieren nie eine Fassung (A24), die Löschung gewinnt immer. Scheitert die Lesung der Zeilen oder
    /// die Aufzählung, entfällt nur dieser Schritt (A9); ein Fehler mitten im Löschen lässt den Rest für den
    /// nächsten Durchlauf stehen (A10).
    private func purgeDeletedSources(epoch: UInt64, allowed: @escaping @Sendable () -> Bool) async {
        do {
            let rows = try ModelContext(container).fetch(FetchDescriptor<EPGSourceChange>()).map(EPGChangeRow.init)
            let deleted = Set(EPGSettings.fold(rows).entries.filter(\.isDeleted).map(\.entryID))
            guard !deleted.isEmpty else { return }
            // Jede Löschung ist ein angemeldeter Schreibblock: Prüfung (Abbruch, Besitz) und Löschung im selben synchronen
            // Abschnitt, und ein Reset wartet auf die laufende Löschung, statt an ihr vorbeizusperren.
            let quiesce = ActivityQuiesce.current
            try cache.epgAddresses.purgeVersions(ofEntries: deleted) { removal in
                var ran = false
                let admitted = try quiesce.performGuardedWrite(sinceEpoch: epoch) {
                    guard allowed() else { throw CancellationError() }
                    try removal()
                    ran = true
                }
                guard admitted, ran else { throw CancellationError() }
            }
        } catch {
            logQuietFailure(error, "epg-reconcile-purge")
        }
    }

    /// (3) Ein Fehler lässt den Durchlauf weiterlaufen (A13).
    private func catchUpAddresses(_ playlists: [SourceSnapshot]) async {
        do { _ = try await catchUp(playlists) } catch is CancellationError {
            return
        } catch {
            logQuietFailure(error, "epg-reconcile-catch-up")
        }
    }

    /// (4) Je Playlist einmal; eine Wiederholung schreibt nichts (`clearOwnStoreIfDue` liefert `.notDue`). Ein Fehler
    /// bei einer Playlist hält die übrigen nicht auf.
    private func clearPlaylists(_ playlists: [SourceSnapshot], allowed: @Sendable () -> Bool) async {
        for playlist in playlists {
            guard allowed() else { return }
            do { _ = try await cache.clearOwnStoreIfDue(playlist: playlist.id) } catch is CancellationError {
                return
            } catch {
                logQuietFailure(error, "epg-reconcile-clear")
            }
        }
    }

    /// (6) Das Ereignis nur bei Änderung gegenüber dem letzten Durchlauf, im ersten nie (Plan §23.11: Die
    /// Vergleichsbasis steht damit, bevor ein Verbraucher einen zweiten Stand sieht). Die Lesung scheitert → kein
    /// Ereignis und keine neue Basis (ein Fehler setzt keinen Zustand).
    private func publish(previousState: EPGReadStateID?) -> EPGReadStateID? {
        guard let state = try? EPGReadStateID.read(from: container) else { return nil }
        if let previousState, previousState != state { postEvent() }
        return state
    }
}
