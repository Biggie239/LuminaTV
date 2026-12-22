import Foundation

// MARK: - Sperrstand für Listen und Lese-Epoche

extension ParentalControlModel {
    /// Der Sperrstand für **Kategorielisten** (B-876, Schicht B): wie `lockSnapshot`, in offener
    /// Sitzung zusätzlich mit der Liste, nach der gesperrte Kategorien markiert werden. Eine
    /// unlesbare Liste markiert nichts (verborgen wird dann ohnehin „alles", solange gesperrt).
    public var lockScope: ContentLockScope {
        let snapshot = lockSnapshot
        guard case .unlocked = snapshot, lockListHealth == .ok, lockList.canLockAnything else {
            return ContentLockScope(snapshot: snapshot)
        }
        return ContentLockScope(snapshot: snapshot, marking: lockList)
    }

    /// Wird von der App aufgerufen, wenn ein Katalog-Commit (Import) durch ist.
    public func noteCatalogChanged() {
        catalogEpoch += 1
    }

    /// **Die Lese-Epoche** für Schicht B: Sperrstand plus Katalog-Zähler. Der Zähler steht nur
    /// unter greifender Sperre im Wert, sonst ist er fest 0 — ohne PIN und in offener Sitzung ändert
    /// ein Import die Epoche also nicht, und keine Ansicht lädt deshalb neu (unverändertes Verhalten).
    public var lockEpoch: ContentLockEpoch {
        let scope = lockScope
        return ContentLockEpoch(scope: scope, catalog: scope.snapshot.isEnforcing ? catalogEpoch : 0)
    }
}

// MARK: - Sperrstand der Top-Shelf-Bühne

extension ParentalControlModel {
    /// **Der Sperrstand der Top-Shelf-Bühne** (B-876 PR 7b). Die Bühne ist auf dem Apple-TV-Home
    /// ohne App und ohne Sitzung sichtbar und kennt deshalb **keinen offenen Zustand**: Mit einer PIN
    /// ist der Stand immer `.enforced`, auch bei offener Sitzung — eine einmal entsperrte Sitzung darf
    /// nie Titel auf die Bühne bringen, die danach dort stehen blieben. Unlesbar oder noch nicht
    /// geladen gilt „alles gesperrt". Ohne PIN (und ohne Build-Schalter) `.off`: unverändertes Verhalten.
    public var topShelfLocks: ContentLockSnapshot {
        guard isOffered else { return .off }
        guard isLoaded else { return .lockEverything }
        switch session {
        case .noPIN: return .off
        case .unavailable: return .lockEverything
        case .locked, .unlocked: return lockListHealth == .ok ? .enforced(lockList) : .lockEverything
        }
    }
}
