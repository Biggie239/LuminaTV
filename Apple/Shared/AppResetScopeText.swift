import SwiftUI
import IPTVSync

/// Nicht persistierte Auswahl der Bestätigungsseite (B-803). Jeder neue Besuch beginnt beim
/// rein lokalen, kleinsten Wirkungsbereich.
struct AppResetSettingsChoice: Equatable {
    var deletesCloudData = false
    var wipesOtherDevices = false

    var scope: AppResetScope {
        deletesCloudData
            ? .own(broadcastWipesDeviceState: wipesOtherDevices)
            : .ownLocal
    }
}

/// Gemeinsame Texte für die Reset-Bestätigungsseite auf iOS/iPadOS und Apple TV (B-728, Plan
/// 3.5–3.7). Reine Textableitung ohne View-Abhängigkeit — beide Plattform-Screens lesen von hier,
/// damit Umfang, iCloud- und Offline-Ehrlichkeit an EINER Stelle gepflegt werden.
/// `@MainActor`: `LocalizedStringKey` ist nicht `Sendable`, alle Aufrufer sind ohnehin Views.
@MainActor
enum AppResetScopeText {
    /// Standardumfang in Alltagssprache (B-803): Dieses Gerät wird geleert, Cloud und andere
    /// Geräte bleiben unangetastet.
    static let scope = LocalizedStringKey(
        """
        Löscht Quellen, Favoriten, Weiterschauen-Fortschritte, Downloads, lokale Zugänge und \
        Einstellungen nur auf diesem Gerät. Der iCloud-Abgleich wird hier ausgeschaltet; deine \
        Daten in iCloud, synchronisierte Zugänge und andere Geräte bleiben unverändert.
        """
    )

    static let cloudDeleteToggle = LocalizedStringKey(
        "Synchronisierte Daten in iCloud ebenfalls löschen"
    )

    static let cloudDeleteSubtitle = LocalizedStringKey(
        """
        Löscht synchronisierte Quellen, Favoriten, Weiterschauen-Fortschritte und Zugänge auch \
        in iCloud. Diese Auswahl wirkt auf deine anderen Geräte.
        """
    )

    static let cloudScope = LocalizedStringKey(
        """
        Löscht die lokalen Daten dieses Geräts und zusätzlich die synchronisierten Daten in \
        iCloud. Andere Geräte übernehmen diese Löschung beim nächsten Abgleich.
        """
    )

    /// B-876 PR 5: Folgen des Weges „PIN vergessen?" auf Apple TV (nur lokal, ohne iCloud-Löschung).
    static let forgottenPINConsequences = LocalizedStringKey(
        """
        Auf dem Apple TV lässt sich eine vergessene PIN nicht zurücksetzen. Der einzige Weg ist, \
        dieses Gerät lokal zu löschen. Danach sind die Zugänge, Quellen und Einstellungen auf diesem \
        Apple TV weg, der iCloud-Abgleich ist ausgeschaltet, und die Jugendschutz-PIN samt Sperrliste \
        ist gelöscht. Deine Daten in iCloud und deine anderen Geräte bleiben unverändert.
        """
    )

    /// Pflichtsatz bei ausgeschaltetem/fehlendem iCloud (Nutzerentscheid 3, Plan 3.5).
    static let iCloudDisabledNotice = LocalizedStringKey(
        "iCloud ist auf diesem Gerät nicht aktiv — die Kopie in iCloud bleibt bestehen."
    )

    /// iOS: Offline-Hinweis (Nutzerentscheid 4, Plan 3.6) — die anderen Geräte räumen erst auf,
    /// sobald DIESES Gerät wieder online war.
    static let offlineNoticeIOS = LocalizedStringKey(
        "Dieses Gerät ist gerade offline. Deine anderen Geräte räumen erst auf, sobald dieses Gerät wieder online war."
    )

    /// tvOS: keine Netzerkennung vorhanden (Plan 3.6) — immer wahrer Konditionalsatz statt
    /// vorgetäuschten Wissens über die aktuelle Netzlage.
    static let offlineConditionalTVOS = LocalizedStringKey(
        "Ist dieses Gerät gerade offline, räumen die anderen Geräte erst auf, sobald es wieder online war."
    )

    /// Pflichttext tvOS (Nutzerentscheid 1 / B-517, Plan 3.7): ein Reset von Apple TV erreicht die
    /// im iCloud-Schlüsselbund synchronisierten Zugänge des iPhones nicht.
    static let keychainCaveatTVOS = LocalizedStringKey(
        """
        Ein Zurücksetzen auf diesem Apple TV erreicht die im iCloud-Schlüsselbund gespeicherten \
        Zugänge deines iPhones nicht — sie bleiben dort, bis das iPhone selbst zurückgesetzt wird.
        """
    )

    /// Pflichtsatz beim Aufgeben (Plan §9): behält, was noch da ist, ein späterer Reset räumt
    /// auch das weg.
    static let abandonNotice = LocalizedStringKey(
        """
        Aufgeben behält, was noch da ist — Dateien, Zugänge, Einstellungen. Ein späterer neuer \
        Reset räumt auch das weg.
        """
    )

    /// Die Kennung ist vorübergehend nicht lesbar (Gerät nach Neustart noch gesperrt).
    static let identityUnavailableNotice = LocalizedStringKey(
        "Die Installations-Kennung ist gerade nicht lesbar. Wiederholen, sobald das Gerät entsperrt ist."
    )
}
