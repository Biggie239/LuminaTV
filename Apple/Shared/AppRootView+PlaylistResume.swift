import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync

/// Der Entscheider lebt genau einmal je Prozess — nicht je Fenster.
///
/// Auf dem iPad HÄTTE jedes Fenster seinen eigenen `ImportFlowController`, dessen
/// Doppelstart-Schutz nur innerhalb eines Fensters griffe. **Vorsorglich, nicht heute
/// erreichbar:** Mehrfenster ist bewusst aus und bleibt aus (`Design.md:21`) — ohne ein zweites
/// Fenster gibt es nur eine Instanz, die die Wiederaufnahme anstoßen könnte. Die prozessweite
/// Instanz bleibt trotzdem die richtige Platzierung, nicht als Schutz gegen ein zweites Fenster,
/// sondern weil die Wiederaufnahme unabhängig vom Lebenszyklus einer einzelnen `AppRootView` ist.
@MainActor
enum PlaylistImportResume {
    static let decider = PlaylistResumeDecider()
}

extension AppRootView {

    /// **Nimmt einen Import wieder auf, dessen Playlist bereits fertig geladen ist** (B-744, PR 3).
    ///
    /// Der Fall: Der Nutzer startet einen Import und beendet die App; das System lädt die Playlist
    /// im Hintergrund zu Ende und legt sie ab. Beim nächsten Öffnen wäre die bezahlte Übertragung
    /// sonst umsonst gewesen — sie läge bis zum Verfall herum, und der nächste Anlauf lüde alles
    /// erneut.
    ///
    /// **Der Preis ist bewusst angenommen** (Nutzerentscheid 2026-08-27, Option A): Beim Öffnen
    /// erscheint ein Import-Vollbild, das niemand in diesem Moment angestoßen hat.
    ///
    /// **Kein neuer Download, aber auch keine blinde Zusage:** Der Import fragt die Ablage über den
    /// Abdruck. Zeigt die Quelle inzwischen woandershin, lädt er regulär — die Ablage ist ein
    /// Zwischenlager.
    ///
    /// **Diese Methode darf beliebig oft folgenlos laufen** und wird deshalb an die Quellenliste
    /// gebunden aufgerufen: Beim ersten Rendern ist die Abfrage womöglich noch leer, und ein
    /// Aufruf, der nichts findet, kostet nichts. Erst ein echtes Ergebnis
    /// beansprucht die Einmal-Klinke.
    ///
    /// Der Reset-Fall braucht hier keine eigene Prüfung: `ImportFlowController.start` lehnt während
    /// eines Zurücksetzens ohnehin ab (`recordResetRefusal`), und dieser Baum existiert erst nach
    /// der Reset-Freigabe.
    func resumeStagedPlaylistImportIfNeeded() {
        #if os(iOS)
        let jetzt = Date()
        let ablage = PlaylistTransferService.shared.ablage

        // **Niemals gegen eine leere Liste räumen.** `allSources` ist eine Abfrage; wäre sie noch
        // nicht gefüllt, löschte ein Abgleich gegen die leere Menge jede abgelegte Playlist, auch
        // die gültige. Mit gefüllter Liste ist ein fehlender Eintrag dagegen eine echte Löschung:
        // Eine abgelegte Datei entsteht nur, wenn diese Quelle hier lokal bekannt war.
        let lebende = allSources.map(\.id)
        guard !lebende.isEmpty else { return }
        ablage.sweep(keeping: Set(lebende), now: jetzt)

        guard let fortzusetzen = PlaylistImportResume.decider.sourcesToResume(
            livingSourceIDs: lebende,
            stagedSourceIDs: ablage.stagedSourceIDs(now: jetzt)
        ) else { return }

        let quellen = allSources
            .filter { fortzusetzen.contains($0.id) }
            .map(SourceSnapshot.init(copying:))
        guard let erste = quellen.first else { return }

        // Eine einzelne Quelle bewusst über den Einzelweg: Der Warteschlangen-Weg blendet die
        // Kopfzeile „Quelle 1 von 1" ein, und die wäre hier schlicht Unsinn.
        if quellen.count == 1 {
            importFlowController.start(source: erste, container: modelContext.container)
        } else {
            importFlowController.start(sources: quellen, container: modelContext.container)
        }
        #endif
    }
}
