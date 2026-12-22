import Foundation

// MARK: - Schloss der Übersicht „Inhalt" (B-906, Plan 4.4)

extension ParentalControlModel {
    /// **Schloss schließen:** Eine freigegebene erkannte Kategorie bekommt ihre Erkennung zurück
    /// (Freigabe zurücknehmen); sonst wird ausdrücklich gesperrt. Immer **eine** Listenänderung.
    ///
    /// `isRecognized` stammt aus der Zeile; ein veraltetes Kennzeichen führt höchstens zu einer zu
    /// strengen Sperre. „Liste voll" wird getrennt von „nicht gespeichert" gemeldet
    /// (`lockWriteFailure`). `canOfferLocking` gilt am Schreiben, nicht nur beim Antippen.
    @discardableResult
    public func closeLock(group key: HiddenGroupKey, isRecognized: Bool) async -> Bool {
        await writeOverviewLock { Self.closing($0, key: key, isRecognized: isRecognized) }
    }

    /// **Schloss öffnen:** Die ausdrückliche Sperre fällt weg und, wenn die Kategorie erkannt ist und
    /// die Erkennung greift, wird sie im selben Schritt freigegeben — sonst bliebe sie nach dem
    /// Öffnen „erkannt" gesperrt.
    @discardableResult
    public func openLock(group key: HiddenGroupKey, isRecognized: Bool) async -> Bool {
        await writeOverviewLock { Self.opening($0, key: key, isRecognized: isRecognized) }
    }

    /// Ob das Schloss der Kategorie **geschlossen** ist: ausdrücklich gesperrt, oder erkannt, die
    /// Erkennung greift und die Kategorie ist nicht freigegeben. Dieselbe Bedeutung wie
    /// `ContentOverviewComposer` (Schloss zu = `.locked` oder `.recognized`); die Kontextmenüs der
    /// Tabs fragen hier, damit „Schloss öffnen/schließen" überall dasselbe heißt.
    public func isLockClosed(group key: HiddenGroupKey, isRecognized: Bool) -> Bool {
        let folded = ContentLockRules.folded(key)
        if lockList.lockedGroups.contains(where: { ContentLockRules.folded($0) == folded }) { return true }
        guard isRecognized, lockList.locksRecognizedAdult else { return false }
        return !lockList.exemptGroups.contains(where: { ContentLockRules.folded($0) == folded })
    }

    /// Die neue Liste, oder `nil`, wenn der Deckel verletzt wäre.
    static func closing(_ list: ContentLockList, key: HiddenGroupKey, isRecognized: Bool) -> ContentLockList? {
        let folded = ContentLockRules.folded(key)
        var locked = list.lockedGroups
        var exempt = list.exemptGroups
        if locked.contains(where: { ContentLockRules.folded($0) == folded }) { return list }
        if isRecognized && list.locksRecognizedAdult && exempt.contains(where: { ContentLockRules.folded($0) == folded }) {
            exempt = exempt.filter { ContentLockRules.folded($0) != folded }
        } else {
            locked.insert(folded)
        }
        return rebuilt(list, locked: locked, exempt: exempt)
    }

    static func opening(_ list: ContentLockList, key: HiddenGroupKey, isRecognized: Bool) -> ContentLockList? {
        let folded = ContentLockRules.folded(key)
        let locked = list.lockedGroups.filter { ContentLockRules.folded($0) != folded }
        var exempt = list.exemptGroups
        if isRecognized && list.locksRecognizedAdult { exempt.insert(folded) }
        return rebuilt(list, locked: locked, exempt: exempt)
    }

    private static func rebuilt(
        _ list: ContentLockList, locked: Set<HiddenGroupKey>, exempt: Set<HiddenGroupKey>
    ) -> ContentLockList? {
        ContentLockList(
            locksRecognizedAdult: list.locksRecognizedAdult, locksSettings: list.locksSettings,
            lockedGroups: locked, exemptGroups: exempt, lockedChannels: list.lockedChannels
        )
    }

    private func writeOverviewLock(_ change: @escaping (ContentLockList) -> ContentLockList?) async -> Bool {
        guard canOfferLocking else {
            lockWriteFailure = .notSaved
            return false
        }
        // Deckel vor dem Schreiben prüfen, damit „voll" von „nicht gespeichert" zu trennen ist.
        guard let planned = change(lockList) else {
            lockWriteFailure = .listFull
            return false
        }
        if planned == lockList { return true }
        let saved = await changeLockList(change)
        if !saved { lockWriteFailure = .notSaved }
        return saved
    }
}
