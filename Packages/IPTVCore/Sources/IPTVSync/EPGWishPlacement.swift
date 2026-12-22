import Foundation

/// Die Stufe eines Laufs im Koordinator (B-905 PR 6c, Plan §24.17 K, §24.18 AK-2). Sie ersetzt die geschätzte Adressfassung:
/// Ein Wunsch schließt sich einem Lauf nach dessen **tatsächlichem** Zustand an.
enum EPGJobStage: Equatable, Sendable {
    /// Eingereiht, noch nicht gestartet: Der Lauf liest Fassung und Adresse erst beim Start.
    case waiting
    /// Gestartet. Ob er schon angemeldet ist, sagt sein Auftragskasten (`EPGAdmittedOrderBox`).
    case running
    /// Ein Abbruch ist angeordnet („Abbrechen“, Rückzug, Abgleich, Hintergrund, Reset): Der Lauf nimmt nichts mehr auf. Er
    /// steht bis zu seinem Ende im Koordinator; `revoke` ist wiederholbar.
    case revoked
}

/// Die geltende Adressfassung eines Ziels zum Zeitpunkt eines Wunschs.
enum EPGCurrentVersion: Equatable, Sendable {
    /// Der Anbieter hat keine Adressfassung.
    case notVersioned
    /// Gelesen; `nil`: eine Quelle ohne Fassung (Altbestand).
    case readable(UUID?)
    /// Nicht lesbar: nie ein Beleg für Gleichheit.
    case unreadable
}

/// Wohin ein Wunsch bei einem vorhandenen Lauf gehört.
enum EPGWishPlacement: Equatable, Sendable {
    /// Der Lauf trägt den Wunsch.
    case join
    /// Der Lauf trägt den Wunsch **vorläufig**: Er läuft, hat sich aber noch nicht angemeldet; sein Auftrag kann eine ältere
    /// Fassung tragen als die geltende (die Fassung wird vor der Veröffentlichung gelesen, §24.18 AK-3). Entschieden wird bei
    /// der Veröffentlichung gegen die tatsächliche Fassung, sonst am Ende des Laufs.
    case joinPending
    /// Der Wunsch wartet auf das Ende des Laufs und trifft dann einen frischen.
    case followUp
}

extension EPGRefreshCoordinator {
    /// **Die eine Anschlussregel** (reine Funktion, §24.17 K):
    ///
    /// | Stufe | angemeldet | geltende Fassung | Ergebnis |
    /// |---|---|---|---|
    /// | `waiting` | — | — | `join` |
    /// | `running` | nein | Anbieter | `join` |
    /// | `running` | nein | lesbar oder nicht lesbar | `joinPending` |
    /// | `running` | ja (X) | Anbieter | `join` |
    /// | `running` | ja (X) | lesbar = X | `join` |
    /// | `running` | ja (X) | lesbar ≠ X | `followUp` |
    /// | `running` | ja (X) | nicht lesbar | `followUp` |
    /// | `revoked` | — | — | `followUp` |
    ///
    /// **Lokale Änderung (§25 T4, B-3):** Auf Apple TV bleibt die Fassung beim lokalen Überschreiben gleich. Jeder lokale Schreibweg
    /// meldet vor dem Schreiben (`noteLocalAddressChange`, Zähler `notes` des Ziels). Ein angemeldeter Lauf, dessen Anmeldung vor
    /// einer Meldung lag (`notesAtAdmission < notes`), hat die alte Adresse gelesen: Ein Wunsch wird Folgeauftrag, gleich welche
    /// Fassung gilt. Ein Lauf, der sich nach der Meldung anmeldete, ein nicht angemeldeter und ein wartender Lauf lesen die neue
    /// Adresse und bleiben beitretbar. Ohne Meldung (iPhone, iPad) gilt die Tabelle unverändert.
    static func placement(
        stage: EPGJobStage, admitted: EPGAdmittedOrderBox.Order?, current: EPGCurrentVersion, notes: Int = 0
    ) -> EPGWishPlacement {
        switch stage {
        case .waiting: return .join
        case .revoked: return .followUp
        case .running:
            guard let admitted else { return current == .notVersioned ? .join : .joinPending }
            if notes > admitted.notesAtAdmission { return .followUp }
            switch current {
            case .notVersioned: return .join
            case .readable(let version): return version == admitted.addressVersionID ? .join : .followUp
            case .unreadable: return .followUp
            }
        }
    }
}
