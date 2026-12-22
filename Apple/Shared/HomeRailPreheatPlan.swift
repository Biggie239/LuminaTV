import CoreGraphics
import Foundation
import IPTVDesignSystem

/// **Welche Plakat-Adressen die Startseite im Voraus holt** (B-775, Runde 2).
///
/// Nach der ersten Runde kannte die Startseite die *Adresse* jedes Plakats rechtzeitig — sie hatte
/// aber nur für die sichtbaren Karten auch dessen **Bytes**. Die Reihen sind auf iOS ein
/// `LazyHStack`: Eine Karte, die niemand sieht, existiert dort gar nicht, und was nicht existiert,
/// lädt auch kein Bild. Genau daher der Eindruck, die Plakate kämen „beim Schieben": Erst die
/// Bewegung erzeugte die Karte, und erst die Karte holte ihr Bild.
///
/// Die Aufstellung ist bewusst eine reine Funktion über Werte statt über Karten: So lässt sie sich
/// prüfen, ohne eine halbe Startseite samt Datenbankzeilen aufzubauen.
enum HomeRailPreheatPlan {
    /// Ein Bild einer Karte: Adresse, Anzeigegröße und Modus sind **ein** Ladeauftrag — dieselbe
    /// Bestellung wie beim Zeichnen der Karte (B-823). Die Größe entscheidet über
    /// die Auflösung, unter der der Bildspeicher den Treffer ablegt und wiederfindet.
    struct RailImage {
        /// `nil` steht für eine Karte ohne Bild (Live-Kanal, Anbieter-Cover, Anreicherung aus).
        let urlString: String?
        let size: CGSize
        /// Formatfüllend laden: dekodiert wird die Fläche samt Überstand, nicht nur die Kante.
        var fillsTarget = false
    }

    /// Eine Reihe, reduziert auf das, was fürs Vorladen zählt.
    struct Rail {
        let images: [RailImage]

        init(images: [RailImage]) {
            self.images = images
        }

        /// Alle Karten gleich groß und eingepasst (die Plakat-Reihen).
        init(cardSize: CGSize, posterURLStrings: [String?]) {
            images = posterURLStrings.map { RailImage(urlString: $0, size: cardSize) }
        }

        /// Was diese Reihe im Bildspeicher belegen würde (B-786).
        ///
        /// Karten ohne Bild zählen nicht — eine Reihe aus lauter Live-Kanälen kostet nichts und
        /// darf deshalb auch kein Budget verbrauchen. Ein formatfüllendes Bild kostet mehr als seine
        /// Fläche, wenn die Quelle breiter ist (`PosterCacheBudget.fillDecodedBytes`).
        ///
        /// **Bewusst ohne Dubletten-Abzug.** Steht derselbe Film schon in einer früheren Reihe
        /// derselben Kartengröße, belegt er den Platz kein zweites Mal — diese Rechnung zählt ihn
        /// trotzdem. Das macht das Budget etwas vorsichtiger als nötig, und zwar in die
        /// ungefährliche Richtung.
        func decodedBytes(displayScale: CGFloat) -> Int {
            images.reduce(into: 0) { summe, bild in
                guard let adresse = bild.urlString, URL(string: adresse) != nil else { return }
                summe += bild.fillsTarget
                    ? PosterCacheBudget.fillDecodedBytes(pointSize: bild.size, displayScale: displayScale)
                    : PosterCacheBudget.decodedBytes(pointSize: bild.size, displayScale: displayScale)
            }
        }
    }

    /// Die Aufträge in Anzeigereihenfolge — **jede Adresse in jeder Größe genau einmal**, und nur
    /// so viele Reihen, wie in `budgetBytes` passen.
    ///
    /// Dubletten sind auf der Startseite der Normalfall und keine Randerscheinung: Derselbe Film
    /// steht häufig zugleich in Weiterschauen, in den Favoriten und in einer Entdecken-Reihe. Ohne
    /// diese Prüfung belegte er mehrere der sechs Plätze des Bildladers mit derselben Arbeit.
    ///
    /// Dieselbe Adresse in **verschiedenen** Kartenmaßen bleibt dagegen ein eigener Auftrag: Daraus
    /// entstehen verschieden große Bilder, und genau daran unterscheidet der Bildspeicher seine
    /// Treffer. Auf tvOS trägt die Weiterschauen-Reihe Querformat-Karten — dort ist der Fall real.
    ///
    /// **Das Budget (B-786).** Bis hierher galt „alle Reihen ganz" — bei rund 45 Plakaten je
    /// Startseite war das einmalig wenige Megabyte (Nutzerentscheid 2026-09-03). Mit mehreren
    /// wählbaren Kategorien können daraus zehn Reihen und rund 200 Plakate werden, und dann kippt
    /// die Rechnung: Was nicht mehr in den Bildspeicher passt, verdrängt dort das zuerst Geholte —
    /// also ausgerechnet die oberen Reihen und die Bühne, die man als Erstes sieht. Ein
    /// ungedeckeltes Vorladen wäre dann nicht bloß verschwenderisch, sondern **schädlich**.
    ///
    /// Gedeckelt wird deshalb in **Bytes, nicht in Reihen**: Kartenmaße unterscheiden sich je
    /// Plattform und Reihe (tvOS-Weiterschauen ist Querformat), und ein Byte-Budget stellt sich
    /// dadurch von allein richtig ein. Der Zuschnitt erfolgt **an der Reihengrenze** — eine halb
    /// vorgeladene Reihe wäre der schlechteste Fall: Sie zeigt beim Schieben mittendrin doch
    /// Platzhalter, hat aber schon Budget verbraucht.
    ///
    /// - Note: Die **erste** Reihe wird immer vollständig geplant, auch wenn sie das Budget allein
    ///   überschreitet. Andernfalls käme bei einem absurd kleinen Budget gar kein Vorladen
    ///   zustande — und keine Plakate sind schlechter als zu viele.
    static func requests(
        rails: [Rail],
        displayScale: CGFloat,
        budgetBytes: Int = PosterCacheBudget.railPreheatBytes
    ) -> [SourceSwitchArtworkRequest] {
        // Die Zuschnitt-Entscheidung selbst liegt als reine Funktion im Paket
        // (`PosterCacheBudget.railCountWithinBudget`) — dort deckt sie der normale Paket-Testlauf
        // ab, während dieses App-Ziel nur von den gehosteten Tests erreicht wird.
        let anzahl = PosterCacheBudget.railCountWithinBudget(
            costs: rails.map { $0.decodedBytes(displayScale: displayScale) },
            budgetBytes: budgetBytes
        )
        var requests: [SourceSwitchArtworkRequest] = []
        var bereitsGeplant: Set<SourceSwitchArtworkRequest> = []
        for rail in rails.prefix(anzahl) {
            for bild in rail.images {
                guard let adresse = bild.urlString, let url = URL(string: adresse) else { continue }
                let request = SourceSwitchArtworkRequest(
                    url: url, targetSize: bild.size, displayScale: displayScale,
                    fillsTarget: bild.fillsTarget
                )
                guard bereitsGeplant.insert(request).inserted else { continue }
                requests.append(request)
            }
        }
        return requests
    }
}
