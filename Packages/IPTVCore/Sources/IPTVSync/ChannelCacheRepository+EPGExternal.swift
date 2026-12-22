import Foundation
import SwiftData
import IPTVModels

/// **Die Auftrags- und Statuswege eines EPG-Bestands im lokalen Cache** (B-905, Plan §3.4, §7.2).
///
/// Der Bestand einer externen Quelle liegt in denselben Programmtabellen wie der einer Playlist, mit
/// `sourceID = entryID`. Alles hier läuft unter dem Quellen-Tor und prüft den Besitz an der
/// Schreibstelle (`requireEPGOwnerRow`); die Auftragsprüfung hängt über `EPGOrderGuard` an genau drei
/// Stellen: Anmelden, vor dem Marker, vor dem Fehlerwort.
///
/// Jeder Speichervorgang läuft über `saveUnlessResetting` (Plan §7.2 Punkt 6); scheitert er, rollt
/// dieser die Feldänderungen zurück — keine abgelehnte Kennung bleibt für einen späteren Speichervorgang
/// liegen.
extension ChannelCacheRepository {
    /// **Anmelden** (Plan §7.2 Punkt 1): unter dem Tor prüfen, dann Versuchszeit und eine neue
    /// Auftragskennung schreiben. Die Adresse wird erst **danach** gelesen. Liefert den Auftrag —
    /// samt der Adressfassung, die jetzt gilt — oder `nil`, wenn die Prüfung ihn nicht zulässt; dann
    /// wird nichts geschrieben.
    ///
    /// Wirft `ImportError.sourceRemoved`, wenn der Bestand keinen lebenden Besitzer mehr hat.
    ///
    /// `expectedWrite` (B-905 PR 4): der Importweg, für den sich der Lauf entschieden hat; die Prüfung
    /// verlangt ihn bei jedem Ansatzpunkt wieder (`EPGOrder.expectedWrite`).
    func beginProgrammeAttempt(
        storeID: UUID, purpose: EPGOrderPurpose, at date: Date, orderGuard: any EPGOrderGuard,
        expectedWrite: EPGStorePolicy.ImportWrite? = nil
    ) async throws -> EPGOrder? {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: storeID, on: sourceWriteGate) {
                try registerOrderLocked(
                    storeID: storeID, purpose: purpose, at: date, orderGuard: orderGuard,
                    expectedWrite: expectedWrite
                )
            }
        }
    }

    /// Die Grundform des Anmeldens mit einer frei gewählten Prüfung (Phase-1-Naht der Tests). Der
    /// Produktionsweg ist `beginProgrammeAttempt(storeID:purpose:at:orderGuard:)`.
    func beginProgrammeAttempt(
        sourceID: UUID, at date: Date, admit: @Sendable () throws -> Bool
    ) async throws -> UUID? {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                try registerAttemptLocked(sourceID: sourceID, at: date) { _ in try admit() }
            }
        }
    }

    /// **Anmelden eines externen Abrufs samt Adresse — in EINEM Bereich unter dem Tor** (Plan §7.2
    /// Punkt 1): prüfen, Kennung schreiben, Adressfassung festhalten und
    /// **danach, noch unter demselben Tor**, die Adresse lesen. Ein Adresswechsel
    /// (`changeProgrammeAddress`) nimmt dasselbe Tor; kein Wechsel kann deshalb zwischen Anmeldung und
    /// Adresslesen liegen — Kennung, Fassung und Adresse stammen aus einem Stand. Der lange Download
    /// läuft danach, außerhalb des Tors.
    ///
    /// `nil`, wenn der Auftrag nicht zugelassen ist (dann wird die Adresse nicht gelesen). Ein Fehler
    /// beim Lesen der Adresse kommt als `.failure` zurück, ein Abbruch wird geworfen.
    ///
    /// `onAdmitted` (B-905 PR 5c): läuft **unter dem Tor**, unmittelbar nach dem Schreiben der Kennung. So kennt der
    /// Koordinator die Datenbank-Auftragskennung seines Laufs, sobald das Tor frei ist — ein Widerruf
    /// (`revokeProgrammeOrder`) sieht sie entweder ganz oder die Anmeldung noch gar nicht.
    func beginExternalProgrammeAttempt(
        entryID: UUID, at date: Date, orderGuard: any EPGOrderGuard,
        onAdmitted: (@Sendable (EPGOrder) -> Void)? = nil,
        loadAddress: @Sendable (UUID) async throws -> String?
    ) async throws -> EPGExternalAdmission? {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: entryID, on: sourceWriteGate) {
                guard let order = try registerOrderLocked(
                    storeID: entryID, purpose: .import, at: date, orderGuard: orderGuard
                ) else { return nil }
                onAdmitted?(order)
                do {
                    return EPGExternalAdmission(order: order, address: .success(try await loadAddress(entryID)))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    return EPGExternalAdmission(order: order, address: .failure(error))
                }
            }
        }
    }

    /// **Ein Adresswechsel macht den laufenden Auftrag ungültig** (Plan §7.2 Punkt 5 in der
    /// Reihenfolge von R3-3): Entwerten **und** Adressschreiben laufen in
    /// einem Bereich unter dem Tor der Quelle — demselben, unter dem ein Abruf sich anmeldet und seine
    /// Adresse liest. Erst die frische Kennung, dann `write`. Ein alter Abschluss scheitert an der
    /// Kennung; ein neuer Abruf kann sich erst danach anmelden und liest die neue Adresse.
    ///
    /// Scheitert `write` (auch durch einen Reset, Plan §8 Nr. 13), bleibt nur ein ungültiger Auftrag —
    /// ein harmloser Neuversuch. `betweenSteps` ist eine Test-Naht genau zwischen beiden Schritten.
    ///
    /// **Klasse S (PR #900, §24.17/§24.18 AS-5): eine Handlung ohne Wirkung hinterlässt keine Spur.** Meldet
    /// `write` `.untouched` (es hat vor seiner ersten Änderung entschieden, nichts zu tun) oder wirft es
    /// `EPGSourceActionError` (die frische Prüfung der Fassade wies die Handlung ab — Vertrag: das geschieht nur
    /// in `EPGWriteGuard.require()` vor der ersten Änderung), nimmt dieser Bereich die frische Kennung **noch
    /// unter demselben Tor** zurück, damit der laufende Abruf der alten Adresse gültig bleibt. Hat der Aufruf
    /// die Statuszeile erst angelegt, wird auch sie wieder entfernt. Die Rücknahme gilt nur, solange die
    /// gespeicherte Kennung noch die frische ist; scheitert sie (Reset), bleibt die Kennung entwertet — still
    /// protokolliert, ohne Adresse. **Jeder andere Fehler** nach der Entwertung (S-4) bleibt entwertet.
    ///
    /// Wirft `ImportError.sourceRemoved`, wenn der Bestand keinen lebenden Besitzer mehr hat.
    ///
    /// `isDue`: läuft unter demselben Tor unmittelbar vor dem Kennungswechsel. `false` — es
    /// gibt nichts zu tun — lässt Kennung und Adresse unberührt.
    func changeProgrammeAddress(
        storeID: UUID, betweenSteps: (@Sendable () async -> Void)? = nil,
        isDue: (@Sendable () async throws -> Bool)? = nil,
        write: @Sendable () async throws -> EPGAddressWriteEffect
    ) async throws {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: storeID, on: sourceWriteGate) {
                try requireEPGOwnerRow(storeID)
                if let isDue, try await !isDue() { return }
                let before = try existingProgrammeMetaRow(sourceID: storeID)
                let previousAttemptID = before?.lastProgrammeAttemptID
                let hadRow = before != nil
                let attemptID = UUID()
                try statusMetaRow(sourceID: storeID).lastProgrammeAttemptID = attemptID
                try modelContext.saveUnlessResetting()
                await betweenSteps?()
                do {
                    let effect = try await write()
                    if effect == .untouched {
                        withdrawFreshAttempt(
                            storeID: storeID, fresh: attemptID, previous: previousAttemptID, hadRow: hadRow
                        )
                    }
                } catch let refusal as EPGSourceActionError {
                    withdrawFreshAttempt(
                        storeID: storeID, fresh: attemptID, previous: previousAttemptID, hadRow: hadRow
                    )
                    throw refusal
                }
            }
        }
    }

    /// Die Form für Schreiber, die immer schreiben (Tests und der Weg ohne Entscheidung des Schreibers).
    func changeProgrammeAddress(
        storeID: UUID, betweenSteps: (@Sendable () async -> Void)? = nil,
        isDue: (@Sendable () async throws -> Bool)? = nil,
        write: @Sendable () async throws -> Void
    ) async throws {
        try await changeProgrammeAddress(storeID: storeID, betweenSteps: betweenSteps, isDue: isDue) {
            try await write()
            return .written
        }
    }

    /// Nimmt die frische Kennung zurück — unter dem Tor des Aufrufers, nur wenn sie noch die gespeicherte ist
    /// (jeder spätere Schreiber hätte sie überschrieben). Scheitert das, bleibt die Kennung entwertet.
    private func withdrawFreshAttempt(storeID: UUID, fresh: UUID, previous: UUID?, hadRow: Bool) {
        do {
            guard let row = try existingProgrammeMetaRow(sourceID: storeID),
                  row.lastProgrammeAttemptID == fresh else { return }
            if hadRow { row.lastProgrammeAttemptID = previous } else { modelContext.delete(row) }
            try modelContext.saveUnlessResetting()
        } catch {
            logQuietFailure(error, "epg-withdraw-attempt")
        }
    }

    /// **Fehlerwort schreiben** (Plan §7.2 Punkt 4): nur nach bestandener Prüfung — derselben wie
    /// vor dem Marker —, unter dem Tor. Liefert `false`, wenn der Auftrag nicht mehr gilt. Wirft
    /// `ImportError.sourceRemoved`, wenn der Besitzer nicht mehr lebt. Ein Abbruch der Task schreibt
    /// nie ein Wort — der Aufrufer ruft diese Funktion nicht aus dem Abbruchpfad.
    func recordProgrammeFailure(
        order: EPGOrder, word: EPGProgrammeFailureWord, orderGuard: any EPGOrderGuard
    ) async throws -> Bool {
        try await recordProgrammeFailure(
            sourceID: order.storeID, word: word, admit: { try orderGuard.admitFailureWord(order) }
        )
    }

    /// Die Grundform mit einer frei gewählten Prüfung (Phase-1-Naht der Tests).
    func recordProgrammeFailure(
        sourceID: UUID, word: EPGProgrammeFailureWord, admit: @Sendable () throws -> Bool
    ) async throws -> Bool {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                try requireEPGOwnerRow(sourceID)
                guard try admit() else { return false }
                try statusMetaRow(sourceID: sourceID).programmeFailureWord = word
                try modelContext.saveUnlessResetting()
                return true
            }
        }
    }

    /// Der Stand des letzten Abrufversuchs (Lesung, ohne Konsolidieren).
    func programmeAttemptStatus(sourceID: UUID) throws -> EPGProgrammeAttemptStatus {
        guard let meta = try existingProgrammeMetaRow(sourceID: sourceID) else { return EPGProgrammeAttemptStatus() }
        return EPGProgrammeAttemptStatus(
            attemptAt: meta.lastProgrammeAttemptAt, attemptID: meta.lastProgrammeAttemptID,
            failureWord: meta.programmeFailureWord, refreshedAt: meta.lastProgrammeRefreshAt
        )
    }

    /// Schreibt den entpackten XMLTV-Feed einer externen Quelle in eine **neue Generation** und
    /// schwenkt um — mit den Deckeln aus Plan §4.6 und der Angabe „Altpool behalten" (C13).
    ///
    /// Unmittelbar vor dem Marker prüft der Umschwenk den Auftrag ein zweites Mal
    /// (`orderGuard.admitMarker`, Plan §7.2 Punkt 2). Verneint er, wird die Generation verworfen und
    /// `EPGOrderSuperseded` geworfen.
    ///
    /// Bei Erfolg schreibt derselbe Speichervorgang Marker, Zeitstempel und das Statuswort: kein
    /// Wort, oder `truncated`, wenn auf die Sendungsgrenze gekürzt wurde.
    func replaceExternalProgrammes(
        order: EPGOrder, feedURL: URL, limits: EPGExternalLimits, now: Date,
        batchSize: Int = 2000, onBatch: (@Sendable (Int) -> Void)? = nil,
        orderGuard: any EPGOrderGuard
    ) async throws -> (count: Int, truncated: Bool) {
        var options = StreamingWriteOptions(
            dedupChannelIDLimit: Self.dedupChannelIDLimit, epgOrigin: .unchanged,
            retainingFrom: EPGRetention.cutoff(now: now),
            external: ExternalStreamingOptions(rules: EPGExternalStreamRules(limits: limits, now: now))
        )
        options.admitMarker = { try orderGuard.admitMarker(order) }
        let result = try await replaceProgrammesStreaming(
            sourceID: order.storeID, streamingFromFeeds: [feedURL], batchSize: batchSize,
            onBatch: onBatch, options: options
        )
        return (result.written, result.truncated)
    }

    // MARK: - Intern

    /// **Entwertet den laufenden Auftrag einer Playlist** (frische Kennung, ohne Versuchszeit), unter dem
    /// Tor des Aufrufers. Der fachliche Schreibvorgang für Abgleiche, die selbst keinen Auftrag anmelden
    /// (B-905 PR 5a): Die Statuszeile bleibt in dieser Datei.
    func invalidateProgrammeOrderLocked(storeID: UUID) throws {
        try statusMetaRow(sourceID: storeID).lastProgrammeAttemptID = UUID()
        try modelContext.saveUnlessResetting()
    }

    /// Auftrag bilden (mit der jetzt geltenden Adressfassung), prüfen, Kennung schreiben — unter dem
    /// Tor des Aufrufers.
    func registerOrderLocked(
        storeID: UUID, purpose: EPGOrderPurpose, at date: Date, orderGuard: any EPGOrderGuard,
        expectedWrite: EPGStorePolicy.ImportWrite? = nil, headerGeneration: UInt64? = nil
    ) throws -> EPGOrder? {
        var admitted: EPGOrder?
        _ = try registerAttemptLocked(sourceID: storeID, at: date) { attemptID in
            // Eine Playlist hat keine Adressfassung — für sie werden die Änderungszeilen hier
            // gar nicht gelesen (bei geschlossenem Schalter liest der Altimport keine einzige).
            let context = ModelContext(modelContainer)
            let version = try EPGOrder.isPlaylist(storeID, in: context)
                ? nil : try EPGOrder.currentAddressVersion(of: storeID, in: context, lookup: orderLookup)
            let order = EPGOrder(
                storeID: storeID, attemptID: attemptID, purpose: purpose, addressVersionID: version,
                sourcesGateIsOpen: sourcesGateIsOpen, expectedWrite: expectedWrite,
                headerGeneration: headerGeneration
            )
            guard try orderGuard.admitAttempt(order) else { return false }
            admitted = order
            return true
        }
        // Gespeichert und noch unter dem Tor des Aufrufers: Ein Beobachter (Anbieter-Lauf des Koordinators) kennt
        // die Kennung, sobald das Tor frei ist.
        if let admitted { EPGOrderObservation.current?(admitted) }
        return admitted
    }

    /// Prüfen, dann Versuchszeit und Kennung schreiben — unter dem Tor des Aufrufers.
    private func registerAttemptLocked(
        sourceID: UUID, at date: Date, admit: (UUID) throws -> Bool
    ) throws -> UUID? {
        try requireEPGOwnerRow(sourceID)
        let attemptID = UUID()
        guard try admit(attemptID) else { return nil }
        let meta = try statusMetaRow(sourceID: sourceID)
        meta.lastProgrammeAttemptAt = date
        meta.lastProgrammeAttemptID = attemptID
        try modelContext.saveUnlessResetting()
        return attemptID
    }

    /// **Die Zeile, auf die Statusschreiber schreiben** (B-905, B-939): genau die, die der Leser
    /// wählt (`SourceMetaSelection`, Art Programmführer). Eine einzige Zeile genügt, weil die Wahl
    /// eindeutig und reihenfolgeunabhängig ist — Lesung und Auftragsprüfung nehmen dieselbe.
    ///
    /// **Bewusst ohne Konsolidieren:** Anmelden, Entwerten und Fehlerwort sind Statusschreiber. Gibt es
    /// keine Zeile, wird eine ohne Marker angelegt; die Auswahl bleibt „kein Marker" wie zuvor. Der
    /// Zeitstempel wird nie angefasst.
    private func statusMetaRow(sourceID: UUID) throws -> CachedSourceMeta {
        if let row = try existingProgrammeMetaRow(sourceID: sourceID) { return row }
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: CachedSourceMeta.neverRefreshed)
        modelContext.insert(meta)
        return meta
    }
}

/// Was ein Adress-Schreiber getan hat (B-905 PR 6c, Klasse S): `untouched` heißt, er hat **vor seiner ersten Änderung**
/// entschieden, nichts zu schreiben; nur dann nimmt `changeProgrammeAddress` die frische Kennung zurück.
enum EPGAddressWriteEffect: Sendable, Equatable {
    case written
    case untouched
}

/// Ein zugelassener externer Abruf: der Auftrag und die Adresse, die im selben Bereich gelesen wurde.
struct EPGExternalAdmission: Sendable {
    let order: EPGOrder
    /// `nil` heißt „fehlt auf diesem Gerät".
    let address: Result<String?, any Error>
}
