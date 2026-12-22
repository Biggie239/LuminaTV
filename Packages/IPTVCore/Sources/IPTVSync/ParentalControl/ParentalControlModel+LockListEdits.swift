import Foundation

// MARK: - Sperrliste: Einträge entsperren
//
// „Freigeben“ und „Wieder sperren“ einer erkannten Kategorie liegen seit B-906 PR E bei `openLock`/`closeLock`
// (`ParentalControlModel+OverviewLocking`): eine Listenänderung, überall dieselbe Bedeutung.

extension ParentalControlModel {
    /// Hebt die Sperre einer ausdrücklich gesperrten Kategorie auf.
    public func unlock(group key: HiddenGroupKey) async -> Bool {
        await changeLockList { ContentLockList(
            locksRecognizedAdult: $0.locksRecognizedAdult, locksSettings: $0.locksSettings,
            lockedGroups: $0.lockedGroups.subtracting([key, ContentLockRules.folded(key)]),
            exemptGroups: $0.exemptGroups, lockedChannels: $0.lockedChannels
        ) }
    }

    /// Hebt die Einzelsperre eines Senders auf.
    public func unlock(channel key: LockedChannelKey) async -> Bool {
        await changeLockList { ContentLockList(
            locksRecognizedAdult: $0.locksRecognizedAdult, locksSettings: $0.locksSettings,
            lockedGroups: $0.lockedGroups, exemptGroups: $0.exemptGroups,
            lockedChannels: $0.lockedChannels.subtracting([key])
        ) }
    }
}
