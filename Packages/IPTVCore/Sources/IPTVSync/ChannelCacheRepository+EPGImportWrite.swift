import Foundation
import SwiftData
import IPTVModels

/// **Was ein Import in den eigenen Bestand einer Playlist schreiben darf** (B-905 PR 4, Plan §4.4).
///
/// Der Import fragt vor dem Download einmal die Tabelle und richtet sich danach: Altweg (Altfeld, Kopf,
/// Ableitung), nur die Anbieter-Feeds oder nichts. Die Entscheidung ist nur der Entwurf des Laufs —
/// bindend wird sie erst an der Schreibstelle: Der Auftrag trägt sie als `EPGOrder.expectedWrite`, und
/// die Prüfung verlangt vor dem Marker, dass die Tabelle jetzt noch dasselbe sagt.
extension ChannelCacheRepository {
    /// Der Weg, den die Tabelle für diese Playlist **jetzt** erlaubt. Liest über einen frischen Kontext,
    /// damit auch eben aus iCloud eingetroffene Zeilen zählen. Ohne Änderungszeilen und ohne Übernahme
    /// ist das immer `.legacyPath` — der Import bleibt exakt wie heute.
    ///
    /// Eine unbekannte Playlist (gelöscht) ist `.legacyPath`: Die Schreibwege prüfen den Besitz an der
    /// Schreibstelle selbst und scheitern dort mit `sourceRemoved`, wie bisher.
    ///
    /// **Rückweg (Plan §5.2, §13):** Bei geschlossenem Freigabeschalter ist das ohne jede Lesung
    /// `.legacyPath` — auch wenn Zeilen aus iCloud (Übernahme, „Anbieter aus") vorliegen. Der Import
    /// geht dann genau den Weg von `release/2.0` vor B-905.
    nonisolated func programmeImportWrite(sourceID: UUID) throws -> EPGStorePolicy.ImportWrite {
        guard sourcesGateIsOpen else { return .legacyPath }
        let context = ModelContext(modelContainer)
        let lookup = orderLookup
        let state = try EPGOrderState.read(in: context, lookup: lookup)
        guard state.playlistIDs.contains(sourceID) else { return .legacyPath }
        return EPGStorePolicy.importWrite(try state.facts(playlist: sourceID, in: context, lookup: lookup))
    }

    /// Der Adressspeicher, mit dem Import und Auftragsprüfung „Erst Quelle laden" entscheiden.
    nonisolated var epgAddresses: any EPGAddressStoring { epgAddressStore.withLock { $0 } }

    /// Ersetzt den Adressspeicher (in der App immer `EPGAddressStore.live()`); nur Tests rufen das, mit
    /// dem Speicher ihres Geräts.
    nonisolated func setEPGAddressStoreForTesting(_ store: any EPGAddressStoring) {
        epgAddressStore.withLock { $0 = store }
    }

    /// Lässt jede Lesung der Änderungszeilen durch Auftragsprüfung, Vorentscheidung, Anmelden und Räumen
    /// mit `error` scheitern (`nil` hebt das auf). Nur Tests.
    nonisolated func setChangeRowReadFailureForTesting(_ error: (any Error)?) {
        changeRowReadProbe.withLock { probe in
            probe = error.map { error in { @Sendable in throw error } }
        }
    }

    /// Wie `setChangeRowReadFailureForTesting`, aber mit frei wählbarer Naht (zählt, wirft nur bei einer Lesung). Nur Tests.
    nonisolated func setChangeRowReadProbeForTesting(_ probe: (@Sendable () throws -> Void)?) {
        changeRowReadProbe.withLock { $0 = probe }
    }

    /// Steht der Freigabeschalter der EPG-Quellen offen (`sourcesGate`)?
    nonisolated var sourcesGateIsOpen: Bool { sourcesGate.withLock { $0 } }

    /// Öffnet oder schließt den Freigabeschalter für Import, Räumen und Nachzug dieses Repositories. In
    /// der App gilt immer `EPGSourcesReleaseGate.isOfferedInThisBuild`; nur Tests rufen das.
    nonisolated func setSourcesGateForTesting(_ isOpen: Bool) {
        sourcesGate.withLock { $0 = isOpen }
    }
}

/// Das Ergebnis der Vorentscheidung eines Imports für seine EPG-Stufe.
enum EPGImportDecision: Sendable, Equatable {
    /// Der Lauf schreibt auf diesem Weg.
    case write(EPGStorePolicy.ImportWrite)
    /// Die Tabelle erlaubt nichts: weder Download noch Leerpfad, der Bestand bleibt (C8, C9). Das ist
    /// eine Entscheidung des Nutzers und kein Fehler — es gibt keinen Teilfehler-Hinweis.
    case nothing
    /// Die Tabelle ließ sich nicht lesen. Wie ein gescheiterter Abruf: nichts geschrieben, der alte
    /// Stand bleibt, der Lauf meldet den EPG-Teilfehler.
    case unreadable
}

extension SourceImporter {
    /// Die Vorentscheidung der EPG-Stufe. Wirft nur bei Abbruch.
    func epgImportDecision(sourceID: UUID) async throws -> EPGImportDecision {
        do {
            try Task.checkCancellation()
            switch try cache.programmeImportWrite(sourceID: sourceID) {
            case .nothing: return .nothing
            case let path: return .write(path)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.error("EPG-Tabelle nicht lesbar für Quelle \(sourceID, privacy: .public) — alter Stand bleibt")
            return .unreadable
        }
    }
}
