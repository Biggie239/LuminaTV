import Foundation

/// **Ein Adresswechsel macht den laufenden Auftrag ungültig** (B-905, Plan §7.2 Punkt 5, R3-3).
///
/// Der einzige öffentliche Eingang, über den sich die Adresse einer bestehenden Quelle ändert. Er
/// verbindet die beiden Akteure, die ein Wechsel berührt: die Auftragskennung liegt lokal
/// (`CachedSourceMeta`, `ChannelCacheRepository`), die Adresse im Schlüsselbund samt `address`-Zeile
/// (`EPGSourceRepository`). Beide Schritte laufen **in einem Bereich unter dem Tor der Quelle**
/// (`ChannelCacheRepository.changeProgrammeAddress`):
///
/// 1. **Zuerst** eine frische Auftragskennung setzen.
/// 2. **Danach** die Adresse schreiben.
///
/// Ein Abruf der alten Adresse scheitert ab Schritt 1 an seiner Prüfung (Erfolg und Fehler). **Eine Handlung ohne
/// Wirkung nimmt Schritt 1 unter demselben Tor zurück** (Klasse S, PR #900): ein abgewiesener Wechsel
/// (`EPGSourceActionError`) oder ein Schreiber, der vor seiner ersten Änderung „nichts zu tun“ meldet. Ein
/// **neuer** Abruf meldet sich unter demselben Tor an und liest dort auch die Adresse — er kommt
/// erst nach Schritt 2 durch und trägt die neue Adresse. Scheitert Schritt 2, bleibt
/// nur ein ungültiger Auftrag zurück — ein harmloser Neuversuch.
///
/// Gilt auf jeder Plattform und ohne Folgeabruf. In `EPGSourceChange` schreibt dieser Weg nichts
/// außer der `address`-Zeile von `setAddress`, wie bisher.
public struct EPGAddressChange: Sendable {
    let sources: EPGSourceRepository
    let cache: ChannelCacheRepository
    /// Test-Naht: läuft genau zwischen den beiden Schritten, noch unter dem Tor. Produktiv `nil`.
    var betweenSteps: (@Sendable () async -> Void)?
    /// Die frische Prüfung der Fassade (B-905 PR 6c, A-1): unter dem Tor, **vor** der frischen Auftragskennung — eine
    /// abgewiesene Handlung macht keinen laufenden Auftrag ungültig — und noch einmal unmittelbar vor dem Schreiben.
    var writeGuard: EPGWriteGuard?
    /// Die Meldung an den Anschluss des Koordinators (§25 T4), vor dem lokalen Schreiben unter dem Tor. Ohne sie gilt die
    /// Beobachtung der umgebenden Task (Nachzug im Abgleich).
    var localChangeNote: (@Sendable (UUID) async -> Void)?

    public init(sources: EPGSourceRepository, cache: ChannelCacheRepository) {
        self.sources = sources
        self.cache = cache
    }

    /// iPhone und iPad: neue Fassung, neue `address`-Zeile.
    public func setAddress(entryID: UUID, address: String) async throws {
        let sources = sources
        let writeGuard = writeGuard
        try await change(entryID: entryID, address: address, isDue: guardIsDue(writeGuard)) {
            if let writeGuard {
                try await sources.guardedSetAddress(entryID: entryID, address: address, writeGuard: writeGuard)
            } else {
                try await sources.setAddress(entryID: entryID, address: address)
            }
            return .written
        }
    }

    /// Apple TV: gerätelokal unter die geltende Fassung (B-905 PR 7a, §25 T5). Mit Fassade (`writeGuard`) prüft der Weg unter
    /// dem Tor vor der frischen Kennung und noch einmal unmittelbar vor dem Schreiben; abgewiesen heißt: Kennung zurück,
    /// nichts geschrieben. Die Ausgänge sind getrennt:
    ///
    /// | Ausgang | Kennung | Konto | Folgeabruf (Aufrufer) |
    /// |---|---|---|---|
    /// | geschrieben | frisch | neu | ja |
    /// | Freigabe verweigert (`EPGSourceActionError`) | zurück | unberührt | nein |
    /// | Quelle lebt ohne Fassung → `noAddressVersion` | zurück | unberührt | nein |
    /// | Schlüsselbundfehler | entwertet (S-4) | unberührt | nein |
    /// | geschrieben, dann ferngelöscht → `unknownSource` | entwertet (AS-5) | leer, sofern das Räumen gelingt | nein |
    public func saveLocalAddress(entryID: UUID, address: String) async throws {
        let sources = sources
        let writeGuard = writeGuard
        let outcome = LocalWriteOutcome()
        let note = localChangeNote ?? EPGLocalChangeObservation.current
        let isDue: @Sendable () async throws -> Bool = {
            try await writeGuard?.require()
            await note?(entryID)
            return true
        }
        try await change(entryID: entryID, address: address, isDue: isDue) {
            let result: EPGLocalWriteResult
            if let writeGuard {
                result = try await sources.guardedSaveLocalAddress(entryID: entryID, address: address, writeGuard: writeGuard)
            } else {
                result = try await sources.saveLocalAddress(entryID: entryID, address: address)
            }
            outcome.value = result
            // Nur „vor dem Schreiben entschieden“ nimmt die Kennung zurück; „geschrieben, dann Fernlöschung“ nicht (AS-5).
            return result == .noVersion ? .untouched : .written
        }
        switch outcome.value {
        case .noVersion: throw EPGSourceError.noAddressVersion
        case .storedThenGone: throw EPGSourceError.unknownSource
        case .stored, nil: return
        }
    }

    /// Apple TV Kopplungs-Empfang (B-905 PR 8, A30/B12, §7.2 Punkt 5): wie `saveLocalAddress`, prüft
    /// jedoch zusätzlich vor und während des Schreibens, dass die Quelle noch lebt, noch `expectedVersion`
    /// trägt und lokal weiterhin keine Adresse vorliegt. Wird vor dem Schreiben abgelehnt oder übersprungen,
    /// bleibt ein laufender Auftrag unberührt (Klasse S).
    public func savePairedLocalAddress(
        entryID: UUID, expectedVersion: UUID, address: String
    ) async throws -> EPGPairedWriteOutcome {
        let sources = sources
        let writeGuard = writeGuard
        let outcome = PairedWriteOutcomeBox()
        let note = localChangeNote ?? EPGLocalChangeObservation.current
        let isDue: @Sendable () async throws -> Bool = {
            try await writeGuard?.require()
            if let early = try await sources.pairedWriteSkipReason(entryID: entryID, expectedVersion: expectedVersion) {
                outcome.value = early
                return false
            }
            await note?(entryID)
            return true
        }
        do {
            try await change(entryID: entryID, address: address, isDue: isDue) {
                let result: EPGPairedWriteResult
                if let writeGuard {
                    result = try await sources.guardedSavePairedLocalAddress(
                        entryID: entryID, expectedVersion: expectedVersion, address: address, writeGuard: writeGuard
                    )
                } else {
                    result = try await sources.savePairedLocalAddress(
                        entryID: entryID, expectedVersion: expectedVersion, address: address
                    )
                }
                outcome.value = result
                return (result == .stored || result == .storedThenGone) ? .written : .untouched
            }
        } catch EPGSourceError.unknownSource {
            return .undeliverable
        }
        switch outcome.value {
        case .stored: return .stored
        case .alreadyPresent: return .alreadyPresent
        case .gone, .versionChanged, .storedThenGone, nil: return .undeliverable
        }
    }

    /// Eine ungültige Adresse macht keinen Auftrag ungültig. Lebt der Bestand nicht mehr, gibt es
    /// nichts ungültig zu machen: unbekannte Quelle.
    private func change(
        entryID: UUID, address: String, isDue: (@Sendable () async throws -> Bool)?,
        write: @Sendable () async throws -> EPGAddressWriteEffect
    ) async throws {
        guard EPGFeedAddress.validated(address) != nil else { throw EPGSourceError.invalidAddress }
        do {
            try await cache.changeProgrammeAddress(
                storeID: entryID, betweenSteps: betweenSteps, isDue: isDue, write: write
            )
        } catch ImportError.sourceRemoved {
            throw EPGSourceError.unknownSource
        }
    }

    /// Die Prüfung der Fassade unter dem Tor, vor der frischen Auftragskennung; ohne Fassade keine.
    private func guardIsDue(_ writeGuard: EPGWriteGuard?) -> (@Sendable () async throws -> Bool)? {
        guard let writeGuard else { return nil }
        return {
            try await writeGuard.require()
            return true
        }
    }
}

/// Trägt den Ausgang des lokalen Schreibens aus dem `@Sendable`-Bereich von `changeProgrammeAddress`; er wird nur dort
/// geschrieben und danach gelesen.
private final class LocalWriteOutcome: @unchecked Sendable {
    var value: EPGLocalWriteResult?
}

private final class PairedWriteOutcomeBox: @unchecked Sendable {
    var value: EPGPairedWriteResult?
}
