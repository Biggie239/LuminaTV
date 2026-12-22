import SwiftUI
import IPTVSync

/// Gemeinsame iCloud-Texte für iPhone und Apple TV — eine Stelle für Anzeige, Chip und Fußzeile.
///
/// **Chip und Wert nutzen dieselben Wörter** (Nutzerentscheid 2026-08-18). Auf der Apple TV
/// stehen Rail und Pane NEBENEINANDER: Ein Chip „Bereit" neben dem Wert „Angemeldet" beschreibt
/// denselben Zustand mit zwei Vokabeln in einem Blick. Die Pufferstufe darf das, weil ihre
/// Kurzform nie gleichzeitig mit der Langform sichtbar ist — hier ist sie es.
///
/// Warum die Texte überhaupt hier zusammenliegen: Als die Kurzform getrennt in der Rail wohnte,
/// griff sie versehentlich zu `"Später"` — einem Schlüssel, der im Projekt schon die
/// Abbrechen-Beschriftung zweier Dialoge ist und englisch „Later" heißt. Die
/// Lokalisierungsprüfung kann so etwas nicht sehen, weil der Schlüssel ja existiert.
enum CloudKitAccountStatusText {
    static func label(for status: CloudKitAccountAvailability) -> LocalizedStringKey {
        switch status {
        case .available: "Angemeldet"
        case .noAccount: "Nicht angemeldet"
        case .restricted: "Eingeschränkt"
        case .temporarilyUnavailable: "Vorübergehend nicht verfügbar"
        case .unknown: "Unbekannt"
        }
    }

    /// Welcher Satz gilt — als prüfbarer Wert, getrennt vom Wortlaut.
    ///
    /// Die Auswahl ist der Produktvertrag: „Aus" schlägt den Kontostand, und der Aus-Satz nennt
    /// die am Gerät gemessene Grenze. Genau das lässt sich prüfen; der **Wortlaut** dagegen nicht
    /// belastbar — `LocalizedStringKey` ist nicht vergleichbar, und ein Reflexions-Vergleich
    /// (`String(describing:)`) prüfte interne Struktur statt Anzeige und täuschte eine Prüfung nur vor.
    enum FooterCase: Equatable {
        /// Der Schalter steht auf aus. Gilt unabhängig vom Kontostand.
        case syncDisabled
        /// Abgleich an und Konto bereit.
        case syncing
        /// Abgleich an, aber das Konto lässt gerade keinen Abgleich zu.
        case notSyncing
    }

    /// `syncEnabled` ist der **wirksame** Modus dieses Prozesses (B-729), nicht der gewünschte.
    /// Er hat Vorrang vor dem Kontostand: Bei ausgeschaltetem Abgleich wäre „wird über iCloud
    /// abgeglichen" neben einem angemeldeten Konto schlicht falsch.
    ///
    /// Zwischen den beiden Konto-Fällen entscheidet allein `allowsICloudSync` (dort getestet):
    /// „nicht bereit" heißt „kein Abgleich" und niemals „kein Konto".
    static func footerCase(
        for status: CloudKitAccountAvailability,
        syncEnabled: Bool
    ) -> FooterCase {
        guard syncEnabled else { return .syncDisabled }
        return status.allowsICloudSync ? .syncing : .notSyncing
    }

    /// Die EINZIGE Stelle dieser drei Sätze. Zwei davon standen zusätzlich als Konstanten im
    /// Sync-Modul; die Kopie dort war unbenutzt und nur durch einen Kommentar gebunden.
    /// Sie müssen hier als Literale stehen bleiben — die Lokalisierungsprüfung findet
    /// nur geschriebene Literale, ein zur Laufzeit gebauter Schlüssel fiele aus der Prüfung.
    ///
    /// Der Aus-Satz nennt beide Grenzen des Schalters, und die zweite ist am Gerät gemessen
    /// (Plan 11.3, 2026-08-19): Er löscht nichts — und was während der Aus-Phase entsteht,
    /// wird beim Wiedereinschalten NICHT nachgereicht. Ein Satz, der das verschwiege, verspräche
    /// eine Nachlieferung, die es nicht gibt.
    static func footer(
        for status: CloudKitAccountAvailability,
        syncEnabled: Bool
    ) -> LocalizedStringKey {
        switch footerCase(for: status, syncEnabled: syncEnabled) {
        case .syncDisabled:
            LocalizedStringKey(
                """
                Der iCloud-Abgleich ist auf diesem Gerät ausgeschaltet. Was du jetzt änderst, \
                bleibt auf diesem Gerät — auch nach dem Wiedereinschalten. Die vorhandene Kopie \
                in iCloud bleibt bestehen.
                """
            )
        case .syncing:
            "Quellen, Favoriten und Wiedergabefortschritt werden über iCloud abgeglichen."
        case .notSyncing:
            "Diese Daten werden gerade nicht über iCloud abgeglichen und bleiben auf diesem Gerät."
        }
    }
}
