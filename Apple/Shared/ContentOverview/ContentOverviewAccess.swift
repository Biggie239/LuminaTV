import Foundation
import IPTVSync

/// **Wie die Seite „Inhalt“ unter dem Jugendschutz-Stand auftritt** (B-906 PR D, Plan 5.2 und 5.4).
/// Reine Werte ohne Darstellung, damit Gerät und Test dieselbe Regel lesen.
///
/// Die Seite hält **keinen eigenen Sperrzustand**: Sie fragt das Modell (`ParentalControlModel`) und
/// leitet daraus ab, ob Schlösser gezeigt werden, was ein Tipp darauf tut und ob überhaupt Zeilen
/// erscheinen dürfen. Die Zeilen selbst filtert der Paketspeicher (`ContentOverviewStore`) nach der
/// Lese-Epoche; hier steht nur die Oberflächenseite.
enum ContentOverviewAccess: Equatable {
    /// Der Speicher des Jugendschutzes wird noch gelesen: nichts öffnet sich.
    case loading
    /// Der Schlüsselbund antwortet nicht: neutrale Fläche, „Erneut versuchen“.
    case unavailable
    /// PIN gesetzt, Sitzung gesperrt, Sperrliste unlesbar (Sperrstand „alles gesperrt“): neutrale Fläche.
    case lockedUnreadable
    /// Die Liste darf erscheinen; der Modus sagt, was die Schlösser tun.
    case content(LockMode)

    enum LockMode: Equatable {
        /// Der Build bietet keinen Jugendschutz: Es gibt kein Schloss.
        case notOffered
        /// Keine PIN: Das Schloss ist sichtbar und führt zu „PIN einrichten“ (Entscheid E4).
        case noPIN
        /// PIN gesetzt, Sitzung gesperrt: Das Schloss ist offen sichtbar, ein Tipp öffnet die PIN-Eingabe.
        case pinRequired
        /// Sitzung offen: Schlösser schalten.
        case open
        /// Sitzung offen, aber die Sperrliste ist unlesbar: Das Auge geht, die Schlösser sind aus.
        case openListUnreadable

        /// Ob das Schloss je Zeile gezeigt wird.
        var showsLocks: Bool { self != .notOffered }
        /// Ob Zeilen ihren Sperrzustand tragen dürfen (nur in offener Sitzung kennt die Liste ihn).
        var revealsLockState: Bool { self == .open || self == .openListUnreadable }
    }

    static func resolve(
        isOffered: Bool, isLoaded: Bool, session: ParentalSession, listHealth: ParentalLockListHealth
    ) -> ContentOverviewAccess {
        guard isOffered else { return .content(.notOffered) }
        guard isLoaded else { return .loading }
        switch session {
        case .unavailable: return .unavailable
        case .noPIN: return .content(.noPIN)
        case .locked: return listHealth == .ok ? .content(.pinRequired) : .lockedUnreadable
        case .unlocked: return .content(listHealth == .ok ? .open : .openListUnreadable)
        }
    }

    @MainActor
    static func resolve(model: ParentalControlModel) -> ContentOverviewAccess {
        resolve(
            isOffered: model.isOffered, isLoaded: model.isLoaded, session: model.session,
            listHealth: model.lockListHealth
        )
    }

    /// Ob unter diesem Zugang Zeilen gelesen werden dürfen. „Alles gesperrt“, nicht geladen und
    /// nicht lesbar lesen nichts.
    var allowsListing: Bool {
        if case .content = self { return true }
        return false
    }

    /// Ob die Zeile „Sperren anzeigen und bearbeiten“ bzw. „Wieder sperren“ steht: nur mit PIN und
    /// nur, wenn die PIN-Eingabe oder das Wieder-Sperren etwas bewirken kann.
    var showsSessionRow: Bool {
        switch self {
        case .content(.pinRequired), .content(.open), .content(.openListUnreadable), .lockedUnreadable: true
        case .loading, .unavailable, .content(.notOffered), .content(.noPIN): false
        }
    }

    /// Die offene Sitzung: Nur dann zeigt die Seite „Gesperrte Sender“ und veraltete Sperren.
    var isSessionOpen: Bool {
        switch self {
        case .content(.open), .content(.openListUnreadable): true
        default: false
        }
    }
}

/// Was ein Tipp auf das Schloss einer Zeile bewirkt (Plan 5.2: „Schloss vor der PIN: sichtbar und
/// offen; Antippen öffnet die PIN-Eingabe … die Sperre selbst setzt ein zweiter Tipp“).
enum ContentOverviewLockTap: Equatable {
    case none
    /// Die PIN-Eingabe öffnen. Ein Auftrag überlebt sie nicht: Danach lädt die Liste neu, gesperrt wird erst
    /// durch den nächsten Tipp.
    case presentPIN(ParentalPINMode)
    /// Eine PIN einrichten (braucht einen Gerätecode; die Seite prüft das).
    case setUpPIN
    case close
    case open

    static func resolve(mode: ContentOverviewAccess.LockMode, isLockClosed: Bool) -> ContentOverviewLockTap {
        switch mode {
        case .notOffered, .openListUnreadable: .none
        case .noPIN: .setUpPIN
        case .pinRequired: .presentPIN(.unlock)
        case .open: isLockClosed ? .open : .close
        }
    }
}
