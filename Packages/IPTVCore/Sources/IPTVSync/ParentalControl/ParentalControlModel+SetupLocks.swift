import Foundation

// Sperr-Schalter und PIN-Einrichtung (B-922, ADR 0010 Nachtrag 2026-11-22).
extension ParentalControlModel {
    /// **Anzeige der beiden Sperr-Schalter.** Ohne PIN greift keine Sperre, also zeigt die
    /// Oberfläche „aus" — abgeleitet, die gespeicherte Liste bleibt unberührt. Mit PIN gilt die Liste.
    public var displaysLocksRecognizedAdult: Bool { hasPIN && lockList.locksRecognizedAdult }
    public var displaysLocksSettings: Bool { hasPIN && lockList.locksSettings }

    /// Ob die beiden Sperr-Schalter bedienbar sind: nur in offener Sitzung (also mit PIN) und bei
    /// lesbarer Liste. Ohne PIN sind sie ausgegraut; erst das Einrichten der PIN schaltet beide an.
    public var canEditLockSwitches: Bool {
        isOffered && isLoaded && lockListHealth == .ok && session == .unlocked
    }

    /// Was beim erstmaligen Einrichten einer PIN **vor** dem PIN-Commit mit der Liste geschieht:
    /// Die drei Ausgangslagen werden ausdrücklich unterschieden.
    enum SetupLockListPlan: Equatable {
        /// Liste fehlt oder trägt nicht beide Sperren: diese Liste zuerst speichern.
        case write(ContentLockList)
        /// Die gespeicherte Liste trägt schon beide Sperren: nichts zu schreiben.
        case keep
        /// Liste unlesbar oder von einem neueren Build: nie überschreiben, Einrichtung abbrechen.
        case refuse
    }

    /// Beide Sperren an, auch wenn eine ältere Liste (aus der Zeit ohne PIN oder vor einem Entfernen
    /// der PIN) etwas anderes trägt. Gesperrte Kategorien, Freigaben und Sender-Sperren bleiben. Eine
    /// **fehlende** Liste wird tatsächlich angelegt, damit beide Sperren im Schlüsselbund stehen und
    /// nicht nur aus der Voreinstellung des Modells folgen.
    func setupLockListPlan() -> SetupLockListPlan {
        guard lockListHealth == .ok else { return .refuse }
        if lockListIsStored, lockList.locksRecognizedAdult, lockList.locksSettings { return .keep }
        // `ContentLockList()` scheitert nur am Deckel; die Mengen stammen aus einer gültigen Liste.
        guard let enabled = ContentLockList(
            locksRecognizedAdult: true, locksSettings: true, lockedGroups: lockList.lockedGroups,
            exemptGroups: lockList.exemptGroups, lockedChannels: lockList.lockedChannels
        ) else { return .refuse }
        return .write(enabled)
    }

    public func setLocksRecognizedAdult(_ isOn: Bool) async -> Bool {
        guard canEditLockSwitches else { return false }
        return await changeLockList { ContentLockList(
            locksRecognizedAdult: isOn, locksSettings: $0.locksSettings, lockedGroups: $0.lockedGroups,
            exemptGroups: $0.exemptGroups, lockedChannels: $0.lockedChannels
        ) }
    }

    public func setLocksSettings(_ isOn: Bool) async -> Bool {
        guard canEditLockSwitches else { return false }
        return await changeLockList { ContentLockList(
            locksRecognizedAdult: $0.locksRecognizedAdult, locksSettings: isOn, lockedGroups: $0.lockedGroups,
            exemptGroups: $0.exemptGroups, lockedChannels: $0.lockedChannels
        ) }
    }
}
