import CoreGraphics
import Foundation
import Testing
// B-782 PR 2: fehlte seit PR #483, in dem `PosterCacheBudget` hier hinzukam. Ein `@testable
// import` des App-Ziels reicht dafür nicht — Swift reicht importierte Module nicht weiter, und
// das Budget lebt im Design-System. Aufgefallen ist es erst jetzt, weil die gehosteten Tests
// bewusst NICHT am Skript der Paket-Tests hängen, sondern an einem eigenen: Das ganze Bündel
// hat seither nicht kompiliert.
import IPTVDesignSystem
@testable import IPTVPlayer_iOS

/// B-775: Die Aufstellung der vorzuladenden Plakate. Hosted, weil sie im App-Ziel lebt.
///
/// Geprüft wird genau das, was die Startseite selbst nicht mehr prüfen kann, ohne aufgebaut zu
/// werden: Reihenfolge, Dubletten und die Trennung nach Kartengröße.
@Suite struct HomeRailPreheatPlanHostedTests {
    private let posterSize = CGSize(width: 104, height: 156)
    private let landscapeSize = CGSize(width: 320, height: 180)

    private func rail(_ size: CGSize, _ urls: [String?]) -> HomeRailPreheatPlan.Rail {
        HomeRailPreheatPlan.Rail(cardSize: size, posterURLStrings: urls)
    }

    /// Die Reihenfolge auf dem Bildschirm ist die Reihenfolge des Vorladens — die erste Reihe
    /// zuerst, in ihr die erste Karte zuerst. Karten ohne Plakat fallen geräuschlos weg.
    @Test func keepsDisplayOrderAndDropsCardsWithoutPoster() {
        let requests = HomeRailPreheatPlan.requests(
            rails: [
                rail(posterSize, ["https://example.test/a.jpg", nil, "https://example.test/b.jpg"]),
                rail(posterSize, ["https://example.test/c.jpg"]),
            ],
            displayScale: 3
        )

        #expect(requests.map(\.url.absoluteString) == [
            "https://example.test/a.jpg",
            "https://example.test/b.jpg",
            "https://example.test/c.jpg",
        ])
    }

    /// Der Normalfall einer Startseite: Derselbe Film steht in Weiterschauen UND in einer
    /// Entdecken-Reihe. Ohne diese Prüfung belegte er zwei der sechs Plätze mit derselben Arbeit.
    @Test func plansEachAddressOnlyOncePerCardSize() {
        let requests = HomeRailPreheatPlan.requests(
            rails: [
                rail(posterSize, ["https://example.test/a.jpg"]),
                rail(posterSize, ["https://example.test/a.jpg", "https://example.test/b.jpg"]),
            ],
            displayScale: 3
        )

        #expect(requests.count == 2)
        #expect(requests.map(\.url.absoluteString) == [
            "https://example.test/a.jpg",
            "https://example.test/b.jpg",
        ])
    }

    /// Dieselbe Adresse in zwei Kartenmaßen ergibt zwei verschieden große Bilder — der
    /// Bildspeicher unterscheidet sie genau daran, also darf die Aufstellung sie nicht
    /// zusammenwerfen. Auf tvOS ist das real: Weiterschauen trägt Querformat-Karten.
    @Test func keepsTheSameAddressPerDistinctCardSize() {
        let requests = HomeRailPreheatPlan.requests(
            rails: [
                rail(landscapeSize, ["https://example.test/a.jpg"]),
                rail(posterSize, ["https://example.test/a.jpg"]),
            ],
            displayScale: 3
        )

        #expect(requests.count == 2)
        #expect(requests.map(\.targetSize) == [landscapeSize, posterSize])
    }

    /// Eine unbrauchbare Adresse ist kein Auftrag — sonst stünde ein Platz für nichts belegt.
    @Test func skipsAddressesThatAreNotURLs() {
        let requests = HomeRailPreheatPlan.requests(
            rails: [rail(posterSize, ["", "https://example.test/a.jpg"])],
            displayScale: 3
        )

        #expect(requests.map(\.url.absoluteString) == ["https://example.test/a.jpg"])
    }
}

/// B-786: Das Vorladen bekommt ein Byte-Budget. Der Deckel greift an der Reihengrenze — eine
/// halb vorgeladene Reihe wäre der schlechteste Fall.
@Suite struct HomeRailPreheatBudgetHostedTests {
    private let posterSize = CGSize(width: 104, height: 156)
    private let landscapeSize = CGSize(width: 320, height: 180)

    private func rail(_ size: CGSize, _ urls: [String?]) -> HomeRailPreheatPlan.Rail {
        HomeRailPreheatPlan.Rail(cardSize: size, posterURLStrings: urls)
    }

    private func posterRail(_ prefix: String, count: Int) -> HomeRailPreheatPlan.Rail {
        rail(posterSize, (0..<count).map { "https://example.test/\(prefix)-\($0).jpg" })
    }

    /// Ein Plakat auf iPhone-Maß: 104×156 pt bei dreifacher Skalierung sind 312×468 px à 4 Byte.
    private var posterBytes: Int {
        PosterCacheBudget.decodedBytes(pointSize: posterSize, displayScale: 3)
    }

    @Test func cutsAtRailBoundaryRatherThanMidRail() {
        // Budget für genau zwei Reihen à 20 Karten — die dritte muss KOMPLETT wegfallen.
        let requests = HomeRailPreheatPlan.requests(
            rails: [
                posterRail("a", count: 20), posterRail("b", count: 20), posterRail("c", count: 20),
            ],
            displayScale: 3,
            budgetBytes: posterBytes * 45
        )

        #expect(requests.count == 40)
        #expect(requests.allSatisfy { !$0.url.absoluteString.contains("/c-") })
    }

    /// Die erste Reihe wird immer geplant — sonst käme bei einem absurd kleinen Budget gar kein
    /// Vorladen zustande, und keine Plakate sind schlechter als zu viele.
    @Test func alwaysPlansTheFirstRailEvenWhenItAloneExceedsTheBudget() {
        let requests = HomeRailPreheatPlan.requests(
            rails: [posterRail("a", count: 20), posterRail("b", count: 20)],
            displayScale: 3,
            budgetBytes: 1
        )

        #expect(requests.count == 20)
        #expect(requests.allSatisfy { $0.url.absoluteString.contains("/a-") })
    }

    /// Karten ohne Plakat kosten nichts. Eine Live-Reihe darf deshalb keiner nachfolgenden
    /// Poster-Reihe das Budget wegnehmen.
    @Test func railsWithoutPostersDoNotConsumeBudget() {
        let requests = HomeRailPreheatPlan.requests(
            rails: [
                rail(posterSize, [nil, nil, nil]),
                posterRail("b", count: 20),
            ],
            displayScale: 3,
            budgetBytes: posterBytes * 20
        )

        #expect(requests.count == 20)
    }

    /// Das Budget rechnet in Bytes, nicht in Reihen: Größere Karten verbrauchen es schneller.
    /// Genau daran stellt es sich zwischen iPhone (@3x) und Apple TV (@1x) von allein richtig ein.
    @Test func largerCardsExhaustTheBudgetFaster() {
        let budget = posterBytes * 25

        let schmal = HomeRailPreheatPlan.requests(
            rails: [posterRail("a", count: 20), posterRail("b", count: 20)],
            displayScale: 3, budgetBytes: budget
        )
        let breit = HomeRailPreheatPlan.requests(
            rails: [
                rail(landscapeSize, (0..<20).map { "https://example.test/a-\($0).jpg" }),
                rail(landscapeSize, (0..<20).map { "https://example.test/b-\($0).jpg" }),
            ],
            displayScale: 3, budgetBytes: budget
        )

        // Beide Male passt nur die erste Reihe — aber die breite hätte schon allein mehr
        // gebraucht, was der Deckel dank „erste Reihe immer" trotzdem durchlässt.
        #expect(schmal.count == 20)
        #expect(breit.count == 20)
        #expect(
            HomeRailPreheatPlan.Rail(
                cardSize: landscapeSize,
                posterURLStrings: (0..<20).map { "https://example.test/a-\($0).jpg" }
            ).decodedBytes(displayScale: 3) > posterBytes * 20
        )
    }

    /// Die Werkseinstellung — Bühne, Weiterschauen, Favoriten, zwei Trend- und zwei
    /// Entdecken-Reihen — muss vollständig ins echte Budget passen. Sonst hätte B-786 still das
    /// B-775-Versprechen für Nutzer gebrochen, die gar keine Mehrfachauswahl treffen.
    @Test func todaysDefaultHomeScreenStillFitsEntirely() {
        let rails = (0..<6).map { posterRail("r\($0)", count: 20) }

        let requests = HomeRailPreheatPlan.requests(rails: rails, displayScale: 3)

        #expect(requests.count == 120)
    }

    // MARK: - Formatfüllende Karten

    private let tvLandscape = CGSize(width: 491, height: 276)

    /// Adresse, Zielgröße und Modus sind **ein** Ladeauftrag: Das Vorwärmen einer gefüllten
    /// Querkarte trägt den Modus bis in den Auftrag, den der Bildlader ausführt.
    @Test func fillModeTravelsFromThePlanIntoTheRequest() {
        let requests = HomeRailPreheatPlan.requests(
            rails: [HomeRailPreheatPlan.Rail(images: [
                .init(urlString: "https://example.test/scene.jpg", size: tvLandscape, fillsTarget: true),
                .init(urlString: "https://example.test/poster.jpg", size: CGSize(width: 184, height: 276)),
            ])],
            displayScale: 1
        )

        #expect(requests.map(\.fillsTarget) == [true, false])
        #expect(requests.first?.targetSize == tvLandscape)
    }

    /// Dieselbe Adresse gefüllt und eingepasst sind zwei Aufträge, nicht einer.
    @Test func sameAddressInBothModesStaysTwoRequests() {
        let requests = HomeRailPreheatPlan.requests(
            rails: [HomeRailPreheatPlan.Rail(images: [
                .init(urlString: "https://example.test/a.jpg", size: tvLandscape, fillsTarget: true),
                .init(urlString: "https://example.test/a.jpg", size: tvLandscape),
            ])],
            displayScale: 1
        )

        #expect(requests.count == 2)
        let normalized = SourceSwitchPreparation.normalizedImages(Set(requests))
        #expect(normalized.count == 2)
    }

    /// Die Budgetrechnung zählt für ein gefülltes Bild die Kosten der Fläche samt Überstand
    /// (2,4:1 in 491 × 276: rund 662 × 276 Pixel), nicht nur die Karte.
    @Test func budgetCountsTheFilledCostOfAWideScene() {
        let fill = HomeRailPreheatPlan.Rail(images: [
            .init(urlString: "https://example.test/scene.jpg", size: tvLandscape, fillsTarget: true),
        ])
        let fit = HomeRailPreheatPlan.Rail(images: [
            .init(urlString: "https://example.test/scene.jpg", size: tvLandscape),
        ])

        #expect(fill.decodedBytes(displayScale: 1) == 663 * 276 * 4)
        #expect(fill.decodedBytes(displayScale: 1) > fit.decodedBytes(displayScale: 1))
    }
}
