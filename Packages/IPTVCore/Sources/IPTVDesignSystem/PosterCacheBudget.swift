import CoreGraphics
import Foundation

/// **Wie viel Bildspeicher es gibt und wie viel davon das Vorladen beanspruchen darf** (B-786).
///
/// `PosterImageCache` selbst bleibt `internal` — die App soll ihn nicht bedienen, sondern nur
/// wissen, gegen welches Budget sie plant. Beide Zahlen liegen deshalb hier und nicht im Cache:
/// Sonst müsste der Cache öffentlich werden, nur damit eine Startseite ihre Vorlade-Liste
/// zuschneiden kann.
public enum PosterCacheBudget {
    /// Gesamtdeckel des dekodierten Bildspeichers.
    ///
    /// Von 64 auf 128 MB angehoben (B-786), weil die Startseite bis zu zehn Poster-Reihen tragen
    /// kann, und mit B-898 R2 auf **192 MB**: Plakate in Reihen werden auf dem iPhone rund ein
    /// Drittel größer (139 × 209 statt 104 × 156 bei 393 pt, Plan 4.3 und 9; auf dem iPhone mit
    /// 440 pt Breite 158 × 238). Sechs Poster-Reihen zu je 20 Plakaten kosten dort dekodiert
    /// 155 MB statt zuvor 67 MB; mit der Bühnen-Reserve passen sie in 192 MB. `NSCache` behandelt
    /// den Wert als Obergrenze, nicht als Reservierung — unter Speicherdruck räumt das System
    /// selbsttätig ab.
    public static let totalBytes = 192 * 1024 * 1024

    /// Was die Startseiten-Bühne im selben Speicher braucht und deshalb reserviert bleibt.
    ///
    /// Die Bühnenbilder gehen durch **dieselbe** Pipeline wie die Plakate
    /// (`publishPreparedHomeIfComplete` reicht sie an `SourceSwitchPreparation.images`), landen
    /// also im selben Cache — dort aber **ohne** Budget. Ein Backdrop ist bildschirmbreit; seine
    /// Größe deckelt in der Praxis die Quelle (TMDB liefert rund 1280 px lange Kante), macht also
    /// grob 3,7 MB je Bild und bei sechs Bühnenbildern rund 22 MB. Aufgerundet auf 24 MB.
    ///
    /// Ohne diese Reserve würde ein volles Vorladen die Bühne verdrängen — ausgerechnet das
    /// Bild, das man beim Öffnen als Erstes sieht.
    public static let stageReserveBytes = 24 * 1024 * 1024

    /// Was das Reihen-Vorladen höchstens belegen darf.
    ///
    /// **Warum überhaupt ein Deckel und nicht der ganze Speicher.** Passt die Vorlade-Menge nicht
    /// hinein, verdrängen die zuletzt geholten Bilder die zuerst geholten. Ein ungedeckeltes
    /// Vorladen über zehn Reihen räumte also genau die oberen Reihen und die Bühne wieder aus, die
    /// der Nutzer als Erstes sieht. Es wäre nicht bloß verschwenderisch, sondern **schädlich**.
    ///
    /// **Die Regel ist „alles außer der Bühnen-Reserve"** und nicht mehr ein frei gewählter
    /// Prozentsatz. Ein Anteil, der aus **einer** Kartengröße
    /// hergeleitet ist, trägt keine Zusage über alle Geometrien: Die App verwendet drei
    /// verschiedene Kartenmaße, und der Prozentsatz stimmte nur für das kleinste.
    ///
    /// **Was in 168 MB tatsächlich passt** (B-898 R2, Plakate in Reihen nach `GridMetrics`, 20
    /// Plakate je Reihe; sechs Reihen sind der Stand ohne Mehrfachauswahl, zehn der Vollausbau mit
    /// drei Kategorien je Art):
    ///
    /// | Geometrie | Plakat | je Reihe | 6 Reihen | 10 Reihen |
    /// | --- | --- | --- | --- | --- |
    /// | iPhone 393 pt @3x | 139,6 × 209,4 | 20,1 MB | 121 MB ✔ | 201 MB ✘ (8 passen) |
    /// | iPhone 440 pt @3x | 158,4 × 237,6 | 25,9 MB | 155 MB ✔ | 259 MB ✘ (6 passen) |
    /// | iPad 820 pt @2x | 160,9 × 241,3 | 11,9 MB | 71 MB ✔ | 119 MB ✔ |
    /// | iPad 1376 pt @2x | 192,0 × 288,0 | 16,9 MB | 101 MB ✔ | 169 MB ✘ (9 passen) |
    /// | Apple TV 1920 pt @1x | 208,0 × 312,0 | 5,0 MB | 30 MB ✔ | 50 MB ✔ |
    ///
    /// **Auf allen heute erreichbaren Geometrien passt der Stand ohne Mehrfachauswahl
    /// vollständig hinein** — das B-775-Versprechen bleibt dort also unangetastet, und der Deckel
    /// greift erst, wenn jemand wirklich mehrere Kategorien wählt. Mit dem alten Budget von 104 MB
    /// hätten auf dem iPhone mit 440 pt nur vier der sechs Reihen hineingepasst — deshalb die
    /// Anhebung des Gesamtspeichers.
    ///
    /// **Vorsorge, kein heutiger Fall:** Das breite Layout bei **dreifacher** Skalierung gäbe es
    /// nur auf einem großen iPhone im Querformat. Diese Kombination ist auf der Startseite
    /// derzeit **nicht erreichbar**: `AppOrientationLock` hält das iPhone außerhalb des Players im
    /// Hochformat, und im Hochformat ist die Breitenklasse immer kompakt. Kein iPad rendert mit
    /// dreifacher Skalierung. Der zugehörige Test bleibt trotzdem stehen — er sichert den Fall
    /// für den Tag ab, an dem das Querformat auch außerhalb des Players freigegeben wird.
    /// **Der Katalog-Kopf (B-782) liegt bewusst AUSSERHALB dieser Reserve — und das ist eine
    /// Rechnung, keine Nachlässigkeit.**
    ///
    /// Der Kopf über den Kategorienlisten zeigt Hochkant-Plakate, keine Szenenbilder. Ein
    /// iPhone-Kopfplakat (140 × 210 pt @3x) kostet dekodiert rund 1,06 MB, sechs Plätze also rund
    /// 6,4 MB — beide Köpfe (Filme und Serien) zusammen rund 12,7 MB. Mit Szenenbildern wären es
    /// rund 44 MB gewesen; genau deshalb trägt der Kopf die Kosten problemlos mit.
    ///
    /// **Die Reserve anzuheben wäre falsch, nicht nur unnötig.** Sie steuert ausschließlich den
    /// Zuschnitt des Reihen-Vorladens. Der Kopf lädt aber gar nicht vor: Nur sein erstes Plakat wird
    /// vorgewärmt (~1 MB), die übrigen dekodieren beim Rotieren und sind ganz normal verdrängbar.
    /// Eine Anhebung um 13 MB risse zudem den bestehenden Vorsorge-Test — 104 − 13 = 91 MB, während
    /// fünf breite Reihen @3x 94 MB brauchen. Der Kopf bekommt deshalb keinen Produktionscode am
    /// Budget, sondern nur die Obergrenzen-Zusage in `PosterCacheBudgetTests`.
    public static let railPreheatBytes = totalBytes - stageReserveBytes

    /// Näherungsweiser dekodierter Speicherbedarf eines Bildes in Anzeigegröße.
    ///
    /// Dieselbe Rechnung wie im Cache (4 Byte je Pixel, RGBA) — hier auf Punktmaß plus
    /// Display-Skalierung statt auf fertige Pixelmaße, weil das Vorladen plant, bevor es ein Bild
    /// gesehen hat.
    public static func decodedBytes(
        pointSize: CGSize,
        displayScale: CGFloat
    ) -> Int {
        let scale = max(1, displayScale)
        let width = max(0, pointSize.width) * scale
        let height = max(0, pointSize.height) * scale
        guard width.isFinite, height.isFinite else { return 0 }
        return Int(width.rounded(.up)) * Int(height.rounded(.up)) * 4
    }
}

extension PosterCacheBudget {
    /// Breitestes Seitenverhältnis eines Szenenbildes, mit dem die Budgetrechnung für
    /// formatfüllende Karten rechnet (Kinoformat 2,39:1, aufgerundet).
    public static let widestSceneAspect: CGFloat = 2.4 // raster-ausnahme: Seitenverhältnis einer Bildquelle, kein Layoutmaß

    /// Dekodierter Speicherbedarf eines **formatfüllend** geladenen Bildes (B-823).
    ///
    /// Beim Füllen müssen beide Achsen der Zielfläche die Gerätepixel erreichen; ein breites Bild
    /// wird deshalb auf die Höhe der Fläche skaliert und ist dann **breiter** als sie (491 × 276 pt
    /// bei 2,4:1: 662 × 276 statt 491 × 276). Ohne bekannte Quellgröße rechnet das Vorladen mit
    /// `sourceAspect` (Vorgabe: das breiteste Szenenbild) — vorsichtig in die ungefährliche Richtung.
    public static func fillDecodedBytes(
        pointSize: CGSize,
        displayScale: CGFloat,
        sourceAspect: CGFloat = widestSceneAspect
    ) -> Int {
        let scale = max(1, displayScale)
        let width = max(0, pointSize.width) * scale
        let height = max(0, pointSize.height) * scale
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return 0 }
        let aspect = max(sourceAspect, 1)
        let decodedWidth = aspect >= width / height ? height * aspect : width
        let decodedHeight = aspect >= width / height ? height : width / aspect
        return Int(decodedWidth.rounded(.up)) * Int(decodedHeight.rounded(.up)) * 4
    }

    /// Wie viele **führende** Reihen einer Aufstellung ins Budget passen (B-786).
    ///
    /// Der Zuschnitt erfolgt an der Reihengrenze: Eine halb vorgeladene Reihe wäre der schlechteste
    /// Fall — sie zeigt beim Schieben mittendrin doch Platzhalter, hat aber schon Budget verbraucht.
    ///
    /// Reihen ohne Kosten (keine Karte trägt ein Plakat) sind gratis und beenden den Zuschnitt
    /// nicht. Eine Live-Reihe darf einer nachfolgenden Poster-Reihe nichts wegnehmen.
    ///
    /// - Note: Solange noch **nichts** zu holen wäre, greift das Budget nicht. Damit wird die
    ///   erste Reihe mit Inhalt immer vollständig geplant, auch wenn sie allein schon zu groß ist —
    ///   bei einem absurd kleinen Budget käme sonst gar kein Vorladen zustande, und keine Plakate
    ///   sind schlechter als zu viele.
    /// - Parameter costs: Kosten je Reihe in Anzeigereihenfolge (`decodedBytes`).
    public static func railCountWithinBudget(costs: [Int], budgetBytes: Int) -> Int {
        var verplant = 0
        var anzahl = 0
        for kosten in costs {
            if verplant > 0, verplant + kosten > budgetBytes { break }
            verplant += max(0, kosten)
            anzahl += 1
        }
        return anzahl
    }
}
