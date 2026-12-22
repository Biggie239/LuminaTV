import Foundation
import SwiftData
import IPTVModels

extension EPGStorePolicy {
    /// **Welche Räumregel jetzt etwas zu tun hat** (B-905 PR 4, Plan §4.4) — rein und wiederholbar.
    ///
    /// Die Regel allein (`clearRule`) sagt, ob das Programm von P **gehen darf**; ob es **noch da ist**,
    /// sagt `ownStoreHoldsProgrammes`. Erst beides zusammen ist ein Auftrag. Das ist der Grund, warum
    /// ein wiederholter Abgleich-Durchlauf (PR 5) nicht bei jedem Lauf eine neue leere Generation
    /// schreibt: Nach dem Räumen sind keine Sendungen des Bestands mehr da, die Funktion liefert `nil`.
    ///
    /// Die Wahl ist bewusst **datengetrieben** statt zustandsgetrieben (kein Vermerk „schon geräumt",
    /// keine Sonderherkunft): Ein Vermerk ist ein weiteres Feld, das mit dem Bestand auseinanderlaufen
    /// kann — etwa nach einem Fehlschlag mitten im Räumen oder wenn der Nutzer den Anbieter wieder
    /// einschaltet und ein Import neue Daten schreibt. Die Frage „liegen noch Sendungen?" kann nicht
    /// veralten, weil sie am Bestand selbst gestellt wird.
    static func pendingClear(_ facts: Facts, ownStoreHoldsProgrammes: Bool) -> ClearRule? {
        guard ownStoreHoldsProgrammes else { return nil }
        return clearRule(facts)
    }
}

/// Der Ausgang eines Räumversuchs (`ChannelCacheRepository.clearOwnStoreIfDue`).
enum EPGClearOutcome: Sendable, Equatable {
    /// Keine Regel gilt, oder es gibt nichts mehr zu räumen. Es wurde nichts geschrieben.
    case notDue
    /// Das Programm von P wurde über einen Umschwenk auf eine leere Generation geräumt.
    case cleared(EPGStorePolicy.ClearRule)
    /// Die Regel galt beim Entwurf, aber nicht mehr beim Anmelden oder unmittelbar vor dem Marker
    /// (der Nutzer hat den Anbieter wieder eingeschaltet, E wurde sichtbar, der Reset lief). Nichts
    /// wurde geräumt; der nächste Durchlauf entscheidet neu.
    case superseded
}

extension ChannelCacheRepository {
    /// **Räumt das Programm einer Playlist, wenn eine Räumregel es verlangt** (R1/R2).
    ///
    /// Immer über den Leerpfad (`clearProgrammes`): ein Umschwenk auf eine leere Generation mit „Altpool
    /// behalten", **nie** `removeAll` — Sender, Gruppen und Serien der Playlist bleiben, und der Leser
    /// wiederholt über die Lesefassung, falls er mitten im Räumen liest (C25). Der Auftrag trägt den
    /// Zweck `clear(Regel)`; seine Prüfung verlangt die Regel beim Anmelden **und** unmittelbar vor dem
    /// Marker (R3-4).
    ///
    /// **Herkunft nach dem Räumen: `nil`.** Räumen heißt „diese Playlist hat im eigenen Bestand keine
    /// Daten mehr". Bliebe `custom` stehen, träfe R1 beim nächsten Durchlauf erneut zu und die Playlist
    /// gälte weiter als Stellvertreter einer Quelle (`servesAsProxy`), obwohl sie nichts mehr trägt.
    /// Mit `nil` verschwinden beide Aussagen zusammen mit den Daten; ein späterer Anbieter-Import
    /// schreibt seine eigene Herkunft.
    ///
    /// Wer das aufruft, entscheidet der Abgleich-Durchlauf (PR 5). Hier gibt es keinen Aufrufer außer
    /// den Tests.
    ///
    /// Bei geschlossenem Freigabeschalter räumt nichts (Plan §5.2 „Rückweg"): `.notDue`.
    func clearOwnStoreIfDue(playlist: UUID, at date: Date = Date()) async throws -> EPGClearOutcome {
        guard sourcesGateIsOpen else { return .notDue }
        let rule: EPGStorePolicy.ClearRule
        do {
            let context = ModelContext(modelContainer)
            let state = try EPGOrderState.read(in: context, lookup: orderLookup)
            guard state.playlistIDs.contains(playlist) else { return .notDue }
            let facts = try state.facts(playlist: playlist, in: context, lookup: orderLookup)
            let holds = try ownStoreHoldsProgrammes(playlist, in: context)
            guard let due = EPGStorePolicy.pendingClear(facts, ownStoreHoldsProgrammes: holds) else { return .notDue }
            rule = due
        }
        guard let order = try await beginProgrammeAttempt(
            storeID: playlist, purpose: .clear(rule), at: date, orderGuard: orderCheck
        ) else { return .superseded }
        do {
            try await clearProgrammes(order: order, epgOrigin: .set(nil), orderGuard: orderCheck)
        } catch is EPGOrderSuperseded {
            return .superseded
        }
        return .cleared(rule)
    }

    /// Liegt irgendeine Sendungszeile unter der Kennung dieser Playlist — in jeder Generation, auch
    /// ohne? Der Altpool (`sourceID == nil`) zählt **nicht**: Er gehört keiner Playlist und wird nie
    /// geräumt. Eine Abfrage, Deckel 1.
    private func ownStoreHoldsProgrammes(_ playlist: UUID, in context: ModelContext) throws -> Bool {
        let owner: UUID? = playlist
        var descriptor = FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == owner })
        descriptor.fetchLimit = 1
        return try !context.fetch(descriptor).isEmpty
    }
}
