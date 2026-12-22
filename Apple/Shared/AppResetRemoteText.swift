import SwiftUI

/// Texte rund um das Zurücksetzen von einem anderen Gerät aus (B-743).
///
/// Eine Pflegestelle für beide Plattformen — dasselbe Muster wie `AppResetScopeText` beim eigenen
/// Reset. **Kein Gerätename** (Entscheid 2 der Grill-Session): Die Nachricht trägt keinen mit,
/// und ein erfundener wäre schlimmer als keiner.
///
/// `@MainActor`, weil `LocalizedStringKey` nicht `Sendable` ist; alle Aufrufer sind Views.
@MainActor
enum AppResetRemoteText {
    /// Erklärkarte beim Empfänger. Sie erklärt, warum die Quellen weg sind — die App tut es
    /// ohnehin gleich, die Karte macht es nur verständlich.
    static let notice = LocalizedStringKey(
        """
        Diese App wurde auf einem deiner anderen Geräte zurückgesetzt. Dieses Gerät wird jetzt \
        entsprechend aufgeräumt.
        """
    )

    /// Vorsatz auf der Fehlerkarte eines ferngesteuerten Laufs.
    ///
    /// Ohne ihn stünde beim Nutzer eine Fehlermeldung über einen Vorgang, den er auf DIESEM Gerät
    /// nie ausgelöst hat.
    static let failurePreamble = LocalizedStringKey(
        """
        Dieses Gerät wird nach dem Zurücksetzen auf einem anderen Gerät aufgeräumt. Dabei ist ein \
        Fehler aufgetreten.
        """
    )

    /// Was „Aufgeben" bei einem ferngesteuerten Lauf bedeutet — etwas anderes als beim eigenen
    /// Reset: nicht „unvollständig gelöscht", sondern „kommt nicht wieder".
    static let abandonExplanation = LocalizedStringKey(
        """
        Aufgeben beendet den Vorgang endgültig. Was noch da ist — etwa Downloads und gespeicherte \
        Zugänge — bleibt erhalten; die App startet neu bei der Einrichtung.
        """
    )

    /// Schalter auf der Bestätigungsseite des Auslösers. Er erscheint erst nach der ausdrücklichen
    /// Cloud-Auswahl, beginnt aus und merkt sich nichts (B-803).
    static let broadcastToggle = LocalizedStringKey("Andere Geräte vollständig zurücksetzen")

    static let broadcastToggleSubtitle = LocalizedStringKey(
        """
        Löscht dort auch Downloads und setzt die Geräteeinstellungen zurück. Ohne diese Option \
        werden deine anderen Geräte aufgeräumt und starten neu — Downloads bleiben.
        """
    )

    /// Der Halbsatz zur Grenze (Entscheid 6). Er steht bewusst dabei: Ein Gerät ohne
    /// iCloud-Abgleich bekommt die Nachricht nie, und das soll niemand erst am Gerät merken.
    static let syncBoundary = LocalizedStringKey("Geräte ohne iCloud-Abgleich bleiben unberührt.")
}
