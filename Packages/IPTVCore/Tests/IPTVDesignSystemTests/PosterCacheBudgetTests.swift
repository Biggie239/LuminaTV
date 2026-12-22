import CoreGraphics
import Foundation
import Testing
@testable import IPTVDesignSystem

/// B-786: Das Budget, gegen das die Startseite ihr Vorladen zuschneidet.
@Suite struct PosterCacheBudgetTests {
    private let posterSize = CGSize(width: 104, height: 156)

    @Test("Der Cache nutzt genau das hier festgelegte Budget")
    func cacheUsesTheSharedBudget() {
        #expect(PosterCacheBudget.totalBytes == 192 * 1024 * 1024)
    }

    @Test("Das Vorladen bekommt alles ausser der Buehnen-Reserve")
    func preheatGetsEverythingExceptTheStageReserve() {
        #expect(PosterCacheBudget.railPreheatBytes
            == PosterCacheBudget.totalBytes - PosterCacheBudget.stageReserveBytes)
        #expect(PosterCacheBudget.stageReserveBytes > 0)
    }

    /// Die Bühnenbilder gehen durch dieselbe Pipeline und landen im selben Speicher, aber ohne
    /// eigenes Budget. Sechs Backdrops à rund 3,7 MB müssen in die Reserve passen — sonst
    /// verdrängt das Vorladen ausgerechnet das Bild, das man beim Öffnen als Erstes sieht.
    @Test("Sechs Buehnenbilder passen in die Reserve")
    func sixStageBackdropsFitIntoTheReserve() {
        // TMDB deckelt Backdrops praktisch auf rund 1280 px lange Kante.
        let proBackdrop = 1_280 * 720 * 4

        #expect(proBackdrop * 6 < PosterCacheBudget.stageReserveBytes)
    }

    // MARK: - Die echten Kartenmaße (B-898 R2)
    //
    // Die Plakate in Reihen folgen `GridMetrics` (Plan 4.3) und sind auf dem iPhone rund ein
    // Drittel größer als zuvor. Gerechnet wird mit denselben Maßen, die die Startseite zeichnet,
    // nicht mit Kopien — ein Budget, das nur für ein Maß gilt, trägt keine Zusage.

    private func rails(windowWidth: CGFloat, scale: CGFloat, count: Int, isTV: Bool = false) -> Int {
        let size = GridMetrics(windowWidth: windowWidth, isTV: isTV).posterRailCardSize
        return PosterCacheBudget.decodedBytes(pointSize: size, displayScale: scale) * 20 * count
    }

    @Test("Die Startseite passt auf dem kleinsten und dem größten iPhone vollständig ins Budget")
    func todaysHomeScreenFitsOnEveryIPhone() {
        for width: CGFloat in [375, 393, 402, 430, 440] {
            #expect(rails(windowWidth: width, scale: 3, count: 6) < PosterCacheBudget.railPreheatBytes,
                    "iPhone \(width) pt")
        }
    }

    @Test("Die heutige Startseite passt auf dem iPad vollstaendig ins Budget")
    func todaysHomeScreenFitsOnIPad() {
        // Das iPad rechnet mit ZWEIFACHER Skalierung.
        for width: CGFloat in [626, 744, 820, 1024, 1180, 1376] {
            #expect(rails(windowWidth: width, scale: 2, count: 6) < PosterCacheBudget.railPreheatBytes,
                    "iPad \(width) pt")
        }
    }

    @Test("Die heutige Startseite passt auf der Apple TV vollstaendig ins Budget")
    func todaysHomeScreenFitsOnTV() {
        #expect(rails(windowWidth: 1920, scale: 1, count: 6, isTV: true) < PosterCacheBudget.railPreheatBytes)
    }

    /// Das alte Budget von 104 MB hätte auf dem iPhone mit 440 pt nur vier der sechs Reihen
    /// getragen — der Grund für die Anhebung auf 192 MB. Dieser Test hält die Rechnung fest.
    @Test("Mit dem alten Budget von 104 MB passten auf dem grössten iPhone nur vier von sechs Reihen")
    func oldBudgetWouldNotHaveCarriedTheLargestPhone() {
        let alt = 104 * 1024 * 1024
        #expect(rails(windowWidth: 440, scale: 3, count: 6) > alt)
        #expect(rails(windowWidth: 440, scale: 3, count: 4) < alt)
    }

    /// **Vorsorge für eine heute NICHT erreichbare Geometrie**.
    ///
    /// Eine breite Reihe (iPad-Plakat, 6½ Karten) bei dreifacher Skalierung gäbe es nur auf einem
    /// großen iPhone im Querformat. Die Startseite kann diesen Zustand derzeit nicht zeigen:
    /// `AppOrientationLock` hält das iPhone außerhalb des Players im Hochformat, und im Hochformat
    /// ist die Breitenklasse immer kompakt; kein iPad rendert mit dreifacher Skalierung. Der Test
    /// ist deshalb **keine** Beschreibung einer aktuellen Einschränkung, sondern eine Absicherung
    /// für den Tag, an dem das Querformat auch außerhalb des Players freigegeben wird — dann fällt
    /// hier sofort auf, wie viele Reihen noch ins Budget passen.
    @Test("Vorsorge: breites Layout bei dreifacher Skalierung traegt weniger als sechs Reihen")
    func wideLayoutAtTripleScaleExceedsTheBudgetAtSixRails() {
        // iPhone 17 Pro Max quer: rund 956 pt Breite, Klasse L (4½ Karten).
        #expect(rails(windowWidth: 956, scale: 3, count: 1) < PosterCacheBudget.railPreheatBytes)
        #expect(rails(windowWidth: 956, scale: 3, count: 6) > PosterCacheBudget.railPreheatBytes)
    }

    /// Auf der Apple TV passt sogar der Vollausbau mit zehn Reihen — der Beleg dafür, dass ein
    /// Byte-Budget die Plattformen richtig unterscheidet, während eine feste Reihenzahl es nicht
    /// könnte.
    @Test("Auf der Apple TV passt auch der Vollausbau")
    func fullyExpandedHomeScreenStillFitsOnTV() {
        #expect(rails(windowWidth: 1920, scale: 1, count: 10, isTV: true) < PosterCacheBudget.railPreheatBytes)
    }

    /// Die Kernzusage von B-786 PR 2: Wer keine Mehrfachauswahl trifft, merkt nichts. Sechs volle
    /// Poster-Reihen auf iPhone-Maß sind der heutige Höchststand und müssen komplett ins
    /// Vorlade-Budget passen — sonst hätte der neue Deckel still das B-775-Versprechen gebrochen.
    @Test("Die heutige Startseite passt vollständig ins Vorlade-Budget")
    func todaysHomeScreenFitsIntoThePreheatBudget() {
        let heutigerHoechststand = rails(windowWidth: 393, scale: 3, count: 6)

        #expect(heutigerHoechststand < PosterCacheBudget.railPreheatBytes)
    }

    /// Zehn Reihen — der Vollausbau mit drei Kategorien je Art — passen bewusst NICHT mehr ganz.
    /// Genau dafür gibt es den Deckel; wäre auch das noch drin, wäre die ganze Mechanik unnötig.
    @Test("Der Vollausbau passt bewusst nicht mehr vollständig hinein")
    func fullyExpandedHomeScreenDeliberatelyExceedsTheBudget() {
        let vollausbau = rails(windowWidth: 393, scale: 3, count: 10)

        #expect(vollausbau > PosterCacheBudget.railPreheatBytes)
    }

    /// Auf tvOS liegen Plakate in einfacher Auflösung — dasselbe Budget trägt dort deutlich mehr
    /// Reihen. Das ist der Grund, in Bytes statt in Reihen zu deckeln.
    @Test("Dasselbe Budget traegt bei einfacher Skalierung mehr Reihen")
    func lowerScaleFitsMoreRailsIntoTheSameBudget() {
        let dreifach = PosterCacheBudget.decodedBytes(pointSize: posterSize, displayScale: 3)
        let einfach = PosterCacheBudget.decodedBytes(pointSize: posterSize, displayScale: 1)

        // Die Skalierung geht quadratisch in die Fläche ein: dreifach ist exakt das Neunfache.
        // Dasselbe Budget trägt bei einfacher Skalierung also neunmal so viele Reihen.
        #expect(einfach * 9 == dreifach)
    }

    /// **Die Obergrenzen-Zusage des Katalog-Kopfes** (B-782, Plan Abschnitt 8). Zwei Köpfe (Filme
    /// und Serien) mit je sechs Hochkant-Plakaten auf iPhone-Maß müssen deutlich unter 16 MB
    /// bleiben — ein Achtel des Gesamtspeichers. Reißt dieser Test, ist der Kopf gewachsen (mehr
    /// Plätze, größeres Plakat, Szenenbild statt Plakat), und dann ist die Aussage
    /// „`stageReserveBytes` bleibt unangetastet" neu zu prüfen, statt sie stillschweigend
    /// weiterzutragen.
    @Test("Zwei Katalog-Koepfe bleiben weit unter einem Achtel des Bildspeichers")
    func twoCatalogHeadsStayWellBelowAnEighthOfTheCache() {
        let kopfPlakat = PosterCacheBudget.decodedBytes(
            pointSize: CGSize(width: 140, height: 210), displayScale: 3
        )
        let zweiKoepfe = kopfPlakat * 6 * 2

        #expect(zweiKoepfe < 16 * 1024 * 1024)
        // Und die Gegenprobe zur Plan-Begründung: Mit Szenenbildern (1280 × 720) wäre genau
        // dieselbe Aufstellung ein Vielfaches und hätte die Bühnen-Reserve angefasst.
        #expect(1_280 * 720 * 4 * 6 * 2 > PosterCacheBudget.stageReserveBytes)
    }

    /// Die Reserve bleibt bei 24 MB. Der Kopf ist ausdrücklich NICHT eingerechnet (Doku am Feld);
    /// wer die Zahl anfasst, muss zuerst den Vorsorge-Test darüber ansehen.
    @Test("Die Buehnen-Reserve bleibt vom Katalog-Kopf unberuehrt")
    func stageReserveIsUntouchedByTheCatalogHead() {
        #expect(PosterCacheBudget.stageReserveBytes == 24 * 1024 * 1024)
    }

    @Test("Unsinnige Masse ergeben keine negativen Kosten")
    func degenerateSizesCostNothing() {
        #expect(PosterCacheBudget.decodedBytes(
            pointSize: CGSize(width: -10, height: 100), displayScale: 3
        ) == 0)
        #expect(PosterCacheBudget.decodedBytes(
            pointSize: CGSize(width: CGFloat.infinity, height: 100), displayScale: 3
        ) == 0)
    }

    /// Eine Skalierung unter 1 darf die Kosten nicht kleinrechnen — der Cache legt niemals
    /// weniger als die Punktgröße ab.
    @Test("Skalierung unter 1 wird auf 1 angehoben")
    func scaleBelowOneIsClampedUp() {
        #expect(PosterCacheBudget.decodedBytes(pointSize: posterSize, displayScale: 0.5)
            == PosterCacheBudget.decodedBytes(pointSize: posterSize, displayScale: 1))
    }
}

/// B-898 R2: Formatfüllende Karten kosten mehr als ihre Fläche.
@Suite struct PosterFillBudgetTests {
    /// Die Rechnung: 491 × 276 pt bei 2,4:1-Quelle braucht rund 662 × 276 Pixel.
    @Test("Gefüllt wird die Höhe der Fläche erreicht: 2,4:1 in 491 × 276 ergibt rund 662 × 276")
    func ultraWideFillIsWiderThanTheTarget() {
        let bytes = PosterCacheBudget.fillDecodedBytes(
            pointSize: CGSize(width: 491, height: 276), displayScale: 1, sourceAspect: 2.4
        )
        #expect(bytes == 663 * 276 * 4)
        let nurFlaeche = PosterCacheBudget.decodedBytes(pointSize: CGSize(width: 491, height: 276), displayScale: 1)
        #expect(bytes > nurFlaeche)
    }

    @Test("Eine Quelle schmaler als die Fläche füllt die Breite, nicht die Höhe")
    func narrowSourceFillsTheWidth() {
        let bytes = PosterCacheBudget.fillDecodedBytes(
            pointSize: CGSize(width: 400, height: 200), displayScale: 1, sourceAspect: 1.5
        )
        // 400 breit, 400 / 1,5 = 267 hoch
        #expect(bytes == 400 * 267 * 4)
    }

    @Test("Skalierung geht quadratisch ein; unsinnige Maße kosten nichts")
    func scaleAndDegenerate() {
        let eins = PosterCacheBudget.fillDecodedBytes(pointSize: CGSize(width: 100, height: 56), displayScale: 1)
        let drei = PosterCacheBudget.fillDecodedBytes(pointSize: CGSize(width: 100, height: 56), displayScale: 3)
        #expect(drei > eins * 8)
        #expect(PosterCacheBudget.fillDecodedBytes(pointSize: CGSize(width: -5, height: 56), displayScale: 1) == 0)
        #expect(PosterCacheBudget.fillDecodedBytes(pointSize: CGSize(width: 100, height: 0), displayScale: 1) == 0)
    }
}

/// B-786: Der Zuschnitt des Vorladens an der Reihengrenze.
@Suite struct PosterPreheatRailCutTests {
    private func cut(_ costs: [Int], _ budget: Int) -> Int {
        PosterCacheBudget.railCountWithinBudget(costs: costs, budgetBytes: budget)
    }

    @Test("Passt alles, wird nichts abgeschnitten")
    func keepsEverythingWhenItFits() {
        #expect(cut([10, 10, 10], 100) == 3)
    }

    /// Der Kern: Es wird an der Reihengrenze geschnitten, nicht mittendrin. Eine halb vorgeladene
    /// Reihe zeigt beim Schieben doch Platzhalter, hat aber schon Budget verbraucht.
    @Test("Eine Reihe, die nicht mehr ganz passt, faellt ganz weg")
    func cutsWholeRailsOnly() {
        #expect(cut([40, 40, 40], 100) == 2)
    }

    /// Sonst käme bei einem absurd kleinen Budget gar kein Vorladen zustande — und keine Plakate
    /// sind schlechter als zu viele.
    @Test("Die erste Reihe mit Inhalt wird immer geplant")
    func alwaysKeepsTheFirstRailWithContent() {
        #expect(cut([1_000], 1) == 1)
        #expect(cut([1_000, 1_000], 1) == 1)
    }

    /// Eine Live-Reihe kostet nichts und darf einer nachfolgenden Poster-Reihe nichts wegnehmen —
    /// sie darf den Zuschnitt aber auch nicht vorzeitig beenden.
    @Test("Kostenlose Reihen verbrauchen kein Budget und stoppen nicht")
    func freeRailsNeitherConsumeNorStop() {
        #expect(cut([0, 0, 40, 40], 100) == 4)
        #expect(cut([0, 100, 1], 100) == 2)
    }

    @Test("Leere Aufstellung ergibt null")
    func emptyInputYieldsZero() {
        #expect(cut([], 100) == 0)
    }

    /// Ein Budget von null darf die erste Reihe trotzdem durchlassen (siehe oben), danach aber
    /// nichts mehr.
    @Test("Budget null laesst genau die erste Reihe durch")
    func zeroBudgetKeepsExactlyTheFirstRail() {
        #expect(cut([5, 5, 5], 0) == 1)
    }

    /// Genau aufgehendes Budget: Die Grenze ist einschließend, sonst verschenkte der Deckel bei
    /// exakter Passung grundlos eine ganze Reihe.
    @Test("Exakt passendes Budget wird voll ausgenutzt")
    func exactFitIsInclusive() {
        #expect(cut([50, 50], 100) == 2)
        #expect(cut([50, 51], 100) == 1)
    }
}
