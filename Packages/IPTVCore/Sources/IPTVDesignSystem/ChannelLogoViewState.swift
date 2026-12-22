import Foundation
import IPTVModels

/// **Was eine Logo-Ansicht zeigt, und wer es ändern darf** (B-904 PR 2, Plan §3 Sichtregeln 3–5).
///
/// Reiner Wert, damit die Regeln ohne SwiftUI prüfbar sind. Die Schreibberechtigung (ist der Lauf
/// noch der aktuelle, ist er abgebrochen?) prüft die Ansicht über `ChannelLogoRuns` unmittelbar
/// davor; hier steht, **was** geschrieben werden darf:
/// - Angezeigt wird nur, was zur aktuellen Identität (Adresse und Schlüssel) gehört.
/// - **Ein sichtbares Icon bleibt bis zum nächsten Erscheinen.** Ein späterer Lauf derselben
///   Identität (etwa nach einer Größenänderung) setzt nicht auf das Anbieterlogo zurück.
/// - **Höchstens ein Aufwärtswechsel** je Identität und Erscheinen: vom Anbieterlogo zum Icon.
struct ChannelLogoViewState {
    struct Identity: Equatable {
        let url: URL?
        let epgIcon: EPGIconKey?
    }

    struct Shown {
        let identity: Identity
        let logo: ChannelLogoStore.Logo
        let origin: ChannelLogoStore.LogoOrigin
    }

    private(set) var current: Shown?
    private var failed: Identity?
    private var upgraded: Identity?

    func shown(for identity: Identity) -> Shown? {
        guard let current, current.identity == identity else { return nil }
        return current
    }

    func hasFailed(_ identity: Identity) -> Bool { failed == identity }

    /// Ergebnis eines Laufs. `false`, wenn es verworfen wurde.
    @discardableResult
    mutating func show(_ logo: ChannelLogoStore.Logo, origin: ChannelLogoStore.LogoOrigin, for identity: Identity) -> Bool {
        if let current, current.identity == identity {
            switch (current.origin, origin) {
            case (.icon, .provider):
                return false
            case (.provider, .icon):
                guard upgraded != identity else { return false }
                upgraded = identity
            default:
                break
            }
        }
        current = Shown(identity: identity, logo: logo, origin: origin)
        failed = nil
        return true
    }

    /// Der eine Aufwärtswechsel in der stehenden Kachel.
    @discardableResult
    mutating func upgrade(to logo: ChannelLogoStore.Logo, for identity: Identity) -> Bool {
        guard let current, current.identity == identity, current.origin == .provider,
              upgraded != identity
        else { return false }
        upgraded = identity
        self.current = Shown(identity: identity, logo: logo, origin: .icon)
        return true
    }

    mutating func fail(for identity: Identity) {
        failed = identity
    }
}

/// Laufnummern der Logo-Ansicht. Eine Klasse, damit das Hochzählen keinen Neuaufbau auslöst.
@MainActor
final class ChannelLogoRuns {
    private var latest: UInt64 = 0

    func begin() -> UInt64 {
        latest &+= 1
        return latest
    }

    func isCurrent(_ run: UInt64) -> Bool { run == latest }
}
