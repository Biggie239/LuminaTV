import Foundation

/// **Was der Koordinator erneuern kann** (B-905 PR 5b, Plan §23.4): das Anbieter-EPG einer Playlist oder
/// eine externe Quelle. Beides sind Bestände mit eigenem Marker; die Unterscheidung trägt, wer lädt.
public enum EPGRefreshTarget: Hashable, Sendable {
    case provider(playlist: UUID)
    case external(entryID: UUID)
}

/// **Der Ausgang eines Laufs** (E-7). Offen: `nothingToWrite` (Tabellenentscheidung, kein Netz),
/// `superseded` (überholte Anmeldung oder Umschwenk, kein Wort), `unavailable` (keine nutzbaren Feeds oder keine
/// lokale Adresse bei der Automatik), `failed` (echter Fehler, mit Wort, wo es eines gibt).
public enum EPGRunResult: Sendable, Equatable {
    /// Neuer Stand sichtbar; `truncated`, wenn auf die Sendungsgrenze gekürzt wurde (nur externe Quellen).
    case updated(count: Int, truncated: Bool)
    case failed(EPGProgrammeFailureWord?)
    case nothingToWrite
    case superseded
    case unavailable
}

/// Wie ein Durchlauf gestartet wurde. Die Automatik gehorcht Fälligkeit, Netzklasse und Sperre; der Handstart
/// umgeht nur Sperre und Netzregel (K5), nie Tabelle, Wirksamkeit oder Auftragsprüfung.
enum EPGRefreshMode: Sendable, Equatable {
    case automatic(network: NetworkState)
    case manual

    var isAutomatic: Bool { if case .automatic = self { true } else { false } }
}

/// Wie eine externe Quelle auf diesem Gerät an ihre Adresse kommt.
enum EPGAddressAvailability: Sendable, Equatable {
    case local
    case missing
    /// Der Schlüsselbund war beim Planen nicht lesbar (K-10): wie „fehlt“, aber ohne Wort.
    case unreadable
}

/// **Die Lage, aus der geplant wird** — nur Werte, gelesen über einen frischen Kontext.
struct EPGRefreshFacts: Sendable, Equatable {
    struct Provider: Sendable, Equatable {
        let playlist: UUID
        /// Was die Tabelle (§4.4) dem Import dieser Playlist erlaubt.
        var importWrite: EPGStorePolicy.ImportWrite
        var intervalHours: Int?
        var lastRefreshAt: Date?
        var lastAttemptAt: Date?
    }

    struct External: Sendable, Equatable {
        let entryID: UUID
        var intervalHours: Int?
        var lastRefreshAt: Date?
        var lastAttemptAt: Date?
        var hasOwnMarker: Bool
        var address: EPGAddressAvailability
        /// E ist die übernommene Quelle der **aktiven** Playlist.
        var replacesActivePlaylist: Bool
    }

    /// `nil`: keine aktive Playlist, oder ihre Tabelle ließ sich nicht lesen (das Ziel entfällt).
    var provider: Provider?
    /// Nur wirksame externe Quellen, in Listenreihenfolge. Unabhängig vom Anbieter (C24).
    var externals: [External]
}

/// **Der Plan** (K4, K5, K7): rein, ohne Speicher und ohne Uhr — die Fälligkeit ist eine Funktion der Werte.
enum EPGRefreshPlanner {
    /// Die Ziele in der Reihenfolge, in der sie laufen sollen:
    /// 1. die externe Quelle, die die aktive Playlist ersetzt und noch keinen eigenen Marker hat (C11),
    /// 2. der Anbieter der aktiven Playlist,
    /// 3. die übrigen wirksamen externen Quellen.
    ///
    /// **Automatik:** nur in ungedrosseltem Netz; Anbieter nur, wenn die Tabelle einen Import erlaubt; extern nur
    /// mit lokaler Adresse; jeweils nur Fälliges (Intervall, Versuchssperre). **Handstart:** jedes wirksame Ziel,
    /// ob fällig oder nicht — die Auftragsprüfung entscheidet an der Schreibstelle.
    static func plan(_ facts: EPGRefreshFacts, mode: EPGRefreshMode, now: Date) -> [EPGRefreshTarget] {
        if case .automatic(let network) = mode, !EPGRefreshPolicy.mayDownload(on: network) { return [] }
        let automatic = mode.isAutomatic
        let externals = facts.externals.filter { external in
            guard automatic else { return true }
            return external.address == .local && EPGRefreshPolicy.isDue(
                lastRefreshAt: external.lastRefreshAt, lastAttemptAt: external.lastAttemptAt,
                intervalHours: external.intervalHours, now: now
            )
        }
        var providerTargets: [EPGRefreshTarget] = []
        if let provider = facts.provider {
            let isDue = !automatic || (provider.importWrite != .nothing && EPGRefreshPolicy.isDue(
                lastRefreshAt: provider.lastRefreshAt, lastAttemptAt: provider.lastAttemptAt,
                intervalHours: provider.intervalHours, now: now
            ))
            if isDue { providerTargets = [.provider(playlist: provider.playlist)] }
        }
        let replacement = externals.filter { $0.replacesActivePlaylist && !$0.hasOwnMarker }
        let others = externals.filter { !($0.replacesActivePlaylist && !$0.hasOwnMarker) }
        return replacement.map { .external(entryID: $0.entryID) } + providerTargets
            + others.map { .external(entryID: $0.entryID) }
    }
}
