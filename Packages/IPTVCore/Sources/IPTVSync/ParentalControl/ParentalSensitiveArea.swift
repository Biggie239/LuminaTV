import Foundation

/// **Sensible Bereiche** (B-906 PR A, Plan 3.1): Statt eines Tors an der Wurzel der Einstellungen
/// hat jeder Bereich, der die Jugendschutz-Grenze berührt, sein eigenes Tor.
public enum ParentalSensitiveArea: Sendable, CaseIterable, Hashable {
    /// Die Seite „Jugendschutz" selbst.
    case parentalControlPage
    /// Schlösser in „Inhalt" (Sperren setzen und lösen).
    case contentLocks
    /// Quelle hinzufügen, bearbeiten, löschen und wechseln.
    case sourceManagement
    /// „App zurücksetzen" (löscht auch PIN und Sperrliste).
    case appReset
}

extension ParentalControlModel {
    /// Stand des Tors für einen Bereich (Tabelle in Plan 3.1). **Fail-closed:** Eine unlesbare oder
    /// neuere Sperrliste sperrt jeden Bereich; die beiden Bereiche „Jugendschutz-Seite" und
    /// „Schlösser" hängen nie am Schalter, „Quellen" und „Zurücksetzen" nur, wenn er an ist.
    public func gate(for area: ParentalSensitiveArea) -> ParentalSettingsGate {
        guard isOffered else { return .open }
        guard isLoaded else { return .loading }
        switch session {
        case .noPIN, .unlocked:
            return .open
        case .unavailable:
            return .unavailable
        case .locked:
            guard lockListHealth == .ok else { return .locked }
            switch area {
            case .parentalControlPage, .contentLocks:
                return .locked
            case .sourceManagement, .appReset:
                return lockList.locksSettings ? .locked : .open
            }
        }
    }

    /// Die Berechtigung für einen Bereich — `nil`, solange sein Tor nicht offen ist. Der einzige
    /// Weg zu einer Berechtigung für einen Nutzerauslöser: Trichter und Speicherstellen verlangen
    /// sie als Pflichtparameter (kein Vorgabewert), der Compiler zwingt jeden Aufrufer zur Frage.
    public func authorization(for area: ParentalSensitiveArea) -> ParentalSensitiveAuthorization? {
        gate(for: area) == .open ? ParentalSensitiveAuthorization(kind: .area(area)) : nil
    }
}

/// Frisch ausgewertete Freigabe, die ein Schreibauftrag **nach** dem Warten auf einen Aktor oder ein
/// Tor und unmittelbar vor seiner ersten Änderung noch einmal fragt. Läuft auf dem Hauptakteur.
public typealias SourceWriteProceed = @Sendable @MainActor () -> Bool

extension ParentalControlModel {
    /// Die Freigabe für Quellen-Schreibaufträge als frisch auswertbare Prüfung.
    public var sourceWriteProceed: SourceWriteProceed {
        { [self] in authorization(for: .sourceManagement) != nil }
    }
}

/// Warum ein Weg **ohne Nutzerauslöser** eine Berechtigung bekommt (Plan 3.2, Q13): Folge einer
/// bereits freigegebenen Aktion oder eines Abgleichs, nie ein neues Ziel.
public enum ParentalSystemReason: Sendable, Equatable {
    /// Der Abgleich löst eine gelöschte oder neu eingetroffene aktive Quelle auf.
    case activeSourceReconciliation
    /// Der Abgleich übernimmt die erste Quelle einer leeren Installation als aktiv (auch eine per
    /// iCloud eingetroffene, Q14 — vom User getragenes Restrisiko).
    case firstSourceReconciliation
    /// Ein wegen eines laufenden Imports verschobener Wechsel läuft als bereits freigegebenes Ziel
    /// weiter (9a Punkt 5).
    case deferredSwitchResume
}

/// **Berechtigung für einen sensiblen Bereich.** Entsteht nur über
/// `ParentalControlModel.authorization(for:)`, als ausdrücklich begründetes `.system(_:)` oder über
/// den einen Sondereinstieg `forgottenPINLocalReset`. Eine Berechtigung ist ein Wert aus dem
/// Augenblick der Prüfung; Aufrufer bilden sie **unmittelbar vor** der ersten Änderung und geben sie
/// nicht weiter auf Vorrat.
public struct ParentalSensitiveAuthorization: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case area(ParentalSensitiveArea)
        case system(ParentalSystemReason)
        case forgottenPINLocalReset
    }

    let kind: Kind

    init(kind: Kind) {
        self.kind = kind
    }

    /// Für Wege ganz ohne Nutzerauslöser. Nie für Löschen, Überschreiben oder Umbenennen nach einer
    /// neuen Nutzeraktion.
    public static func system(_ reason: ParentalSystemReason) -> ParentalSensitiveAuthorization {
        ParentalSensitiveAuthorization(kind: .system(reason))
    }

    /// Der Sondereinstieg „PIN vergessen?" auf Apple TV (B-876, Entscheid 4): gilt **nur** für
    /// `.appReset` und nur für ein rein lokales Löschen. Erzeugen darf ihn nur der tvOS-Weg
    /// `.forgottenPINReset`; `AppResetController.startFromSettings` erzwingt die lokale Grenze an
    /// der Schreibstelle selbst.
    public static var forgottenPINLocalReset: ParentalSensitiveAuthorization {
        ParentalSensitiveAuthorization(kind: .forgottenPINLocalReset)
    }

    /// Ob dieses Token für den Bereich gilt. Eine Bereichs-Berechtigung gilt nur für ihren eigenen
    /// Bereich; `.system` gilt für die Trichter, an denen es vorgesehen ist; der Sondereinstieg
    /// gilt nur für das Zurücksetzen.
    public func permits(_ area: ParentalSensitiveArea) -> Bool {
        switch kind {
        case .area(let own): own == area
        case .system: area == .sourceManagement
        case .forgottenPINLocalReset: area == .appReset
        }
    }

    /// Ob es der Sondereinstieg „PIN vergessen?" ist (Pflicht: nur lokal löschen).
    public var isForgottenPINLocalReset: Bool { kind == .forgottenPINLocalReset }

    /// Wirft `ParentalSensitiveRefusal`, wenn das Token den Bereich nicht trägt.
    public func require(_ area: ParentalSensitiveArea) throws {
        guard permits(area) else { throw ParentalSensitiveRefusal(area: area) }
    }

    /// Wie `require`, aber nur für eine **Nutzeraktion** an einem offenen Tor: `.system` und der
    /// Sondereinstieg zählen nicht. Für Löschen, Überschreiben und Umbenennen.
    public func requireUserAction(_ area: ParentalSensitiveArea) throws {
        guard case .area(let own) = kind, own == area else { throw ParentalSensitiveRefusal(area: area) }
    }
}

/// Eine Änderung wurde verweigert, weil das Tor ihres Bereichs nicht offen ist.
public struct ParentalSensitiveRefusal: Error, Sendable, Equatable {
    public let area: ParentalSensitiveArea

    public init(area: ParentalSensitiveArea) {
        self.area = area
    }
}
