import SwiftUI

/// Texte der Karte „Die App-Daten lassen sich nicht öffnen" (B-886). Eine Stelle für iPhone,
/// iPad und Apple TV, wie `AppResetScopeText`. Alle Schlüssel stehen von Hand in beiden
/// Sprachen in `Localizable.xcstrings` (der Extraktor findet `LocalizedStringKey`-Werte nicht).
/// `@MainActor`: `LocalizedStringKey` ist nicht `Sendable`, alle Aufrufer sind Views.
@MainActor
enum AppResetEmergencyText {
    static let title = LocalizedStringKey("Die App-Daten lassen sich nicht öffnen")

    static let interrupted = LocalizedStringKey(
        "Das Zurücksetzen wurde unterbrochen, und die Datenbank der App startet nicht. Versuche es noch einmal."
    )
    static let unreadable = LocalizedStringKey(
        "Der Fortschritt des Zurücksetzens ist nicht lesbar, und die Datenbank der App startet nicht."
    )
    static let notStarted = LocalizedStringKey(
        "Das Zurücksetzen konnte nicht beginnen, weil die Datenbank der App gerade nicht öffnet. Es wurde nichts gelöscht."
    )
    static let offer = LocalizedStringKey(
        "Bleibt der Fehler, kannst du die Daten dieses Geräts trotzdem löschen. Die App beginnt danach wieder bei der Einrichtung."
    )
    static let restartHint = LocalizedStringKey(
        "Hilft das nicht, starte das Gerät neu. Als letzter Weg bleibt, die App zu löschen und neu zu installieren."
    )

    static let button = LocalizedStringKey("Trotzdem alles löschen")
    static let dialogTitle = LocalizedStringKey("Trotzdem alles löschen?")
    static let confirm = LocalizedStringKey("Alles löschen")
    static let cancel = LocalizedStringKey("Abbrechen")
    static let wiping = LocalizedStringKey("Gerätedaten werden gelöscht…")

    /// Was gelöscht wird. Auf dem Apple TV gibt es keine Downloads.
    static var warningBase: LocalizedStringResource {
        #if os(tvOS)
        """
        Löscht Quellen, Favoriten, Fortschritte, lokale Zugänge und Einstellungen auf diesem Gerät, ohne die \
        Datenbank zu öffnen. Das lässt sich nicht rückgängig machen.
        """
        #else
        """
        Löscht Quellen, Favoriten, Fortschritte, Downloads, lokale Zugänge und Einstellungen auf diesem \
        Gerät, ohne die Datenbank zu öffnen. Das lässt sich nicht rückgängig machen.
        """
        #endif
    }

    static let syncStaysOff = LocalizedStringResource(
        "Der iCloud-Abgleich bleibt auf diesem Gerät ausgeschaltet. Was noch in iCloud liegt, kommt zurück, sobald du ihn wieder einschaltest."
    )
    static let cloudDeletionIncomplete = LocalizedStringResource(
        """
        Die gewünschte Löschung in iCloud kann unvollständig bleiben, auch Quellen von deinen anderen \
        Geräten können so zurückkommen. Andere Geräte werden nicht benachrichtigt.
        """
    )
    static let factoryState = LocalizedStringResource(
        """
        Die App startet wie frisch installiert, der iCloud-Abgleich läuft ab dem nächsten Start wieder. Was noch \
        in iCloud liegt, auch Quellen von anderen Geräten, kann dann zurückkommen.
        """
    )
    static let pinDeleted = LocalizedStringResource(
        "Eine eingerichtete Jugendschutz-PIN samt Sperrliste wird ebenfalls gelöscht."
    )
    static let pinKept = LocalizedStringResource("Eine eingerichtete Jugendschutz-PIN bleibt bestehen.")

    /// Die Warnsätze des Bestätigungsdialogs, in Lesereihenfolge — jeder für sich übersetzt.
    /// `LocalizedStringResource`, weil der Dialog EINEN Text nimmt und die Sätze dafür als
    /// fertige Zeichenketten verbunden werden.
    static func warning(for offer: AppResetStoreUnavailableOffer) -> [LocalizedStringResource] {
        var sätze = [warningBase]
        switch offer.consequence {
        case .syncStaysOff(let cloudDeletionWanted):
            sätze.append(syncStaysOff)
            if cloudDeletionWanted { sätze.append(cloudDeletionIncomplete) }
        case .factoryState:
            sätze.append(factoryState)
        case nil:
            break
        }
        if let policy = offer.policy {
            sätze.append(policy.deletesParentalControl ? pinDeleted : pinKept)
        }
        return sätze
    }

    /// Die Warnsätze als ein übersetzter Absatz.
    static func warningParagraph(for offer: AppResetStoreUnavailableOffer) -> String {
        warning(for: offer).map { String(localized: $0) }.joined(separator: " ")
    }
}
