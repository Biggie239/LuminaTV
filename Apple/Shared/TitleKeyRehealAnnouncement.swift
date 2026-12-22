import Foundation
import IPTVSync

// B-908: **Der Abschluss der Titelkennungs-Reparatur weckt die Favoriten-Flächen und nur sie.** Vor dem Stempel
// liest die Gruppenlesung ungebündelt (`stand == nil`), danach gebündelt; der Stempel ändert keine Favoritenzeile und keine
// Serienverzeichnis-Revision. Ohne Meldung bliebe eine Fläche, die vorher ungebündelt las, **dauerhaft** auf dem ungebündelten Wert.
//
// **Ein Weg, kein Katalog-Commit:** Der Abschluss hebt den `TitleKeyRehealStand` der Quelle. Er steht im Auslöser (`TitleListTrigger`), in
// der Erfassung (`TitleListCapture`) und damit in der Basis jedes Laufs (`TitleFavoriteBasis`) sowie im Schlüssel der vorbereiteten Zahl
// (`PreparedCountKey`) — jeweils nur dort, wo die Favoriten-Flächen ihn anfordern. Jede Fläche vergleicht ihn an der Schreibstelle
// (`TitleFavoriteSettle`) und startet über ihren bestehenden Auslöser den Nachlauf; die gezeigte Zahl bleibt bis zum neuen Ergebnis
// stehen (kein Flackern). Katalog-Generation und Katalogzähler bleiben unberührt (Rücksicht auf Wiedergabe und Downloads).

/// Meldet den Abschluss der Titelkennungs-Reparatur einer Quelle an den Reparaturstand der App.
@MainActor
enum TitleKeyRehealAnnouncement {
    /// Der Beobachter für den Koordinator: springt auf den Hauptakteur und meldet dort. **Die Gültigkeit prüft erst die Schreibstelle**
    /// (`TitleKeyRehealStand.note`), nach dem Sprung — ein Import oder Reset dazwischen macht das Signal wirkungslos.
    static func observer(stand: TitleKeyRehealStand) -> @Sendable (TitleKeyStampSignal) -> Void {
        { signal in
            Task { @MainActor in stand.note(signal) }
        }
    }

    /// Hängt den Beobachter an den gemeinsamen Koordinator (die App einmal beim Aufbau des Baums). Bereits gespeicherte Abschlüsse stellt der
    /// Koordinator bei der Anmeldung nach.
    static func install() async {
        await SeriesDirectoryHealCoordinator.shared.observeTitleKeyStamps(observer(stand: .shared))
    }

    #if DEBUG
    /// Prüfnaht: dieselbe Anmeldung an einem eigenen Koordinator und Stand.
    static func install(on coordinator: SeriesDirectoryHealCoordinator, stand: TitleKeyRehealStand) async {
        await coordinator.observeTitleKeyStamps(observer(stand: stand))
    }
    #endif
}
