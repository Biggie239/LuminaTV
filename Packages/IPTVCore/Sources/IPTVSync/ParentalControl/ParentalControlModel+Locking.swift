import Foundation

/// Warum ein Sperren oder Entsperren aus einem Kontextmenü nicht geklappt hat (B-876 PR 8). Die
/// Oberfläche zeigt es als Text — ein stilles Scheitern ließe den Erwachsenen glauben, es sei
/// gesperrt.
public enum ParentalLockWriteFailure: Sendable, Equatable {
    /// Die Liste hat den Deckel (`ContentLockList.maxEntries`) erreicht.
    case listFull
    /// Der Schlüsselbund hat die Änderung nicht angenommen, oder sie ist gerade nicht erlaubt.
    case notSaved
}

// MARK: - Einzelsperren aus den Kontextmenüs

extension ParentalControlModel {
    /// Ob die Kontextmenüs „Kategorie sperren" und „Sender sperren" angeboten werden: **nur in einer
    /// offenen Sitzung** (Plan Abschnitt 5). Ohne PIN gibt es nichts zu sperren — die Seite
    /// „Jugendschutz" führt dort zur Einrichtung. Eine unlesbare Liste wird nie überschrieben.
    public var canOfferLocking: Bool {
        isOffered && isLoaded && lockListHealth == .ok && session == .unlocked
    }

    /// Ob die Kategorie ausdrücklich gesperrt ist (nicht: nur erkannt). Der Schlüssel wird wie in den
    /// Regeln gefaltet — ein leerer Gruppentitel ist derselbe Eimer wie `nil`.
    public func isLocked(group key: HiddenGroupKey) -> Bool {
        lockList.lockedGroups.contains(ContentLockRules.folded(key))
    }

    public func isLocked(channel key: LockedChannelKey) -> Bool {
        lockList.lockedChannels.contains(key)
    }

    /// Sperrt einen **Live-Sender** einzeln (Nutzerentscheid 2: Filme und Serien nicht). Die Grenze
    /// gilt hier im Modell und nicht nur in der Oberfläche.
    @discardableResult
    public func lock(channel key: LockedChannelKey) async -> Bool {
        guard key.kind == .live else {
            lockWriteFailure = .notSaved
            return false
        }
        return await writeReportingFailure(adds: !lockList.lockedChannels.contains(key)) {
            ContentLockList(
                locksRecognizedAdult: $0.locksRecognizedAdult, locksSettings: $0.locksSettings,
                lockedGroups: $0.lockedGroups, exemptGroups: $0.exemptGroups,
                lockedChannels: $0.lockedChannels.union([key])
            )
        }
    }

    @discardableResult
    public func unlockReportingFailure(channel key: LockedChannelKey) async -> Bool {
        guard canOfferLocking else { return fail(.notSaved) }
        let saved = await unlock(channel: key)
        return saved || fail(.notSaved)
    }

    public func dismissLockWriteFailure() {
        lockWriteFailure = nil
    }

    /// `adds == false` heißt: Der Eintrag steht schon in der Liste — nichts zu schreiben, nichts zu
    /// melden. Sonst zählt der Deckel vor dem Schreiben, damit „voll" von „nicht gespeichert" zu
    /// unterscheiden ist.
    private func writeReportingFailure(
        adds: Bool, _ change: (ContentLockList) -> ContentLockList?
    ) async -> Bool {
        guard canOfferLocking else { return fail(.notSaved) }
        guard adds else { return true }
        guard lockList.entryCount < ContentLockList.maxEntries else { return fail(.listFull) }
        let saved = await changeLockList(change)
        return saved || fail(.notSaved)
    }

    /// Setzt den Fehler und gibt `false` zurück (kurze Schreibweise für die Rückgaben oben).
    private func fail(_ failure: ParentalLockWriteFailure) -> Bool {
        lockWriteFailure = failure
        return false
    }
}

// MARK: - Verwaltungsflächen

extension ParentalControlModel {
    /// Ob eine Verwaltungsfläche (Jugendschutz-Seite und ihre Unterseiten) Kategorie- und Sendernamen
    /// zeigen darf: ohne PIN ja; mit PIN nur in einer **offenen** Sitzung **und** mit frischer
    /// Seitenbestätigung (`pageConfirmed` — PIN für diesen Aufenthalt). Die Frage liest die Sitzung
    /// unmittelbar, damit eine Fläche beim Wieder-Sperren im selben Durchlauf neutral wird, auch wenn
    /// ihr eigener Bestätigungszustand erst einen Tick später zurückgesetzt wird.
    public func mayShowManagement(pageConfirmed: Bool) -> Bool {
        switch session {
        case .noPIN: return true
        case .unlocked: return pageConfirmed
        case .locked, .unavailable: return false
        }
    }
}

// MARK: - Suchverlauf

extension ParentalControlModel {
    /// Ob ein getippter Suchbegriff in den „Zuletzt gesucht"-Verlauf darf (Plan Abschnitt 3, Zeile
    /// „Suche"): **nie aus einer offenen Sitzung.** Dort tippt ein Erwachsener, und der Begriff
    /// stünde sonst auch dann im Verlauf, wenn die Sitzung wieder gesperrt ist. Ohne PIN, bei
    /// gesperrter Sitzung und ohne Jugendschutz im Build bleibt alles wie bisher. Bestehende
    /// Einträge bleiben stehen.
    public var recordsSearchHistory: Bool { !isSessionOpen }
}

// MARK: - Sortierung der Verwaltungsliste

extension ContentLockList {
    /// Gesperrte Sender in fester Reihenfolge für die Unterseite „Gesperrte Sender".
    public var sortedLockedChannels: [LockedChannelKey] {
        lockedChannels.sorted {
            ($0.sourceID.uuidString, $0.streamID) < ($1.sourceID.uuidString, $1.streamID)
        }
    }
}

// MARK: - Schlüssel für die Kontextmenüs

extension LockedChannelKey {
    /// Der Schlüssel, unter dem ein Sender einzeln gesperrt würde — **nur für Live-Sender mit Quelle**
    /// (Nutzerentscheid 2: Filme und Serien bekommen keine Einzelsperre). `nil` heißt: Das Menü bietet
    /// nichts an.
    public init?(offering channel: CachedChannelSnapshot) {
        guard channel.kind == .live, let sourceID = channel.sourceID else { return nil }
        self.init(sourceID: sourceID, kind: .live, streamID: channel.streamID)
    }
}
