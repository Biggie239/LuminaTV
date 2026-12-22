import Foundation
import IPTVTopShelf
import TVServices

/// Die Bühne des tvOS-Home-Screens — B-747 PR 3.
///
/// **Dieser Prozess entscheidet nichts.** Er liest die Datei, die die App in den geteilten
/// Bereich gelegt hat, und füllt sie in `TVServices`-Objekte um. Keine Datenbank, kein Netz,
/// keine Auswahl. Das ist kein Sparen an der falschen Stelle, sondern die Anforderung: Das
/// System fragt hier und blockiert dabei den Bildschirm des Nutzers — wer erst rechnet, ist zu
/// spät. Und es hält die Auswahllogik an genau einer Stelle statt an zweien, die auseinanderlaufen.
///
/// **Jeder Ausfall endet in `nil`** (Invariante N3): keine Datei, unlesbar, unbekannte Fassung,
/// ein Eintrag verletzt I1/I2′, keine einzige Bilddatei mehr da — dann zeigt das System das
/// statische Bühnenbild. Repariert wird hier nichts; schreiben darf dieser Prozess ohnehin nicht.
///
/// **Bilder sind lokale Dateien (B-868):** Die App legt sie neu kodiert im geteilten Bereich ab;
/// dieser Prozess prüft nur ihre Existenz und reicht `file://`-Adressen an tvOS weiter. Kein Netz,
/// keine Anbieteradresse, kein Schreibzugriff (im tvOS-Simulator belegt, Plan Annahme A1).
final class TopShelfContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        completionHandler(Self.makeContent())
    }

    /// Getrennt vom Überschreiben, damit die Umfüllung ohne den SDK-Einstiegspunkt lesbar bleibt.
    static func makeContent() -> TVTopShelfContent? {
        // Der Gruppen-Container wird einmal geholt und für Datei, Existenzprüfung und Bild-URLs
        // wiederverwendet.
        guard let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: TopShelfStage.appGroupID
              ),
              let datei = TopShelfStageReader.read(from: TopShelfStage.fileURL(inContainer: container))
        else { return nil }
        // Prozentkodierte Pfade verneinen Verzeichnisse mit Leerzeichen (B-652).
        let abschnitte = TopShelfStagePresentation.sections(from: datei) { bild in
            FileManager.default.fileExists(
                atPath: TopShelfStage.imageURL(inContainer: container, file: bild)
                    .path(percentEncoded: false)
            )
        }
        guard !abschnitte.isEmpty else { return nil }
        return TVTopShelfSectionedContent(
            sections: abschnitte.map { abschnitt in
                let sammlung = TVTopShelfItemCollection(
                    items: abschnitt.entries.map { item(from: $0, container: container) }
                )
                sammlung.title = title(for: abschnitt.section)
                return sammlung
            }
        )
    }

    /// Die Abschnittsüberschriften stehen bewusst in derselben Tabelle wie die der App: Auf der
    /// Bühne und auf der Startseite muss dasselbe Wort stehen. Die Tabelle liegt als Ressource
    /// auch in diesem Bundle — ein eigener Prozess liest die des Hauptprogramms nicht.
    private static func title(for section: TopShelfStageEntry.Section) -> String {
        switch section {
        case .continueWatching: String(localized: "Weiterschauen")
        case .discover: String(localized: "Entdecken")
        }
    }

    private static func item(from entry: TopShelfStageEntry, container: URL) -> TVTopShelfSectionedItem {
        let kachel = TVTopShelfSectionedItem(identifier: entry.link.streamID)
        kachel.title = entry.title
        // Plakat, nicht Breitbild: Die Bilder sind Poster bzw. Anbieter-Cover (Nutzerentscheid
        // 2026-11-10, Kachelform Weiterschauen: Poster 2:3 wie bisher). Wie das am Fernseher
        // wirkt, entscheidet die Geräteabnahme.
        kachel.imageShape = .poster
        let bild = TopShelfStage.imageURL(inContainer: container, file: entry.imageFile)
        kachel.setImageURL(bild, for: .screenScale1x)
        kachel.setImageURL(bild, for: .screenScale2x)
        // Fortschrittsbalken nur, wo es einen gibt.
        if let fortschritt = entry.progress {
            kachel.playbackProgress = fortschritt
        }
        // **Kein `playAction`** (Nutzerentscheid 2026-08-31): Ein Klick führt auf die
        // Detailseite, nie direkt in die Wiedergabe.
        kachel.displayAction = entry.link.url.map { TVTopShelfAction(url: $0) }
        // **Kein `expirationDate` (B-759).** Hier stand eine Frist von 14 Tagen, damit ein
        // monatelang ungenutztes Gerät keine steinalten Kacheln zeigt. Das Ziel bleibt richtig,
        // das Feld war das falsche Werkzeug: tvOS behandelt es nicht als stille Haltbarkeit,
        // sondern schreibt die Restzeit sichtbar unter das Poster — es ist für Leihinhalte
        // gedacht, die wirklich ablaufen. Am Gerät stand deshalb unter jedem Titel „noch 14 Tage",
        // eine Frist, die weder das Produkt noch der Anbieter kennt.
        // Dieselbe Wirkung ohne die Ansage: `TopShelfStageReader` verwirft eine zu alte Datei.
        return kachel
    }
}
