import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// B-898 R2: Welches Bild die Querkarte zeigt — Szenenbild füllt, Plakat steht
/// eingepasst (nie beschnitten), zuletzt die Titelfläche; Vorwärmen und Zeichnen lesen dieselbe Regel.
@Suite("Leinwand — Querkarten-Bildregel (LandscapeCardImagePlan)")
struct LandscapeCardImagePlanTests {
    private func item(poster: String? = nil, backdrop: String? = nil, provider: String? = nil) -> CatalogItem {
        CatalogItem(
            title: "T", year: "2026", genre: "Drama", kind: .film, gradientTop: .gray, gradientBottom: .black,
            posterURLString: poster, backdropURLString: backdrop, providerBackdropURLString: provider
        )
    }

    @Test("Querbild und Plakat: erst das Szenenbild (füllen), dann das Plakat (einpassen)")
    func sceneThenPoster() {
        let candidates = LandscapeCardImagePlan.candidates(for: item(poster: "https://x/p.jpg", backdrop: "https://x/b.jpg"))
        #expect(candidates == [
            .init(urlString: "https://x/b.jpg", mode: .fill),
            .init(urlString: "https://x/p.jpg", mode: .fit)
        ])
    }

    @Test("Nur Plakat: eingepasst, nie gefüllt — ein Hochkantplakat wird nicht beschnitten")
    func posterOnlyIsFitted() {
        let first = LandscapeCardImagePlan.first(for: item(poster: "https://x/p.jpg"))
        #expect(first == .init(urlString: "https://x/p.jpg", mode: .fit))
        #expect(first?.fillsTarget == false)
    }

    @Test("Szenenbild endgültig fehlgeschlagen: das Plakat rückt nach, nicht die Titelfläche")
    func failedSceneFallsBackToPoster() {
        let value = item(poster: "https://x/p.jpg", backdrop: "https://x/b.jpg")
        let first = LandscapeCardImagePlan.first(for: value, isUnavailable: { $0 == "https://x/b.jpg" })
        #expect(first == .init(urlString: "https://x/p.jpg", mode: .fit))
    }

    @Test("Anbieter-Querbild rückt vor dem Plakat nach (B-889-Rückfall)")
    func providerBackdropBeforePoster() {
        let value = item(poster: "https://x/p.jpg", backdrop: "https://x/b.jpg", provider: "https://x/q.jpg")
        let first = LandscapeCardImagePlan.first(for: value, isUnavailable: { $0 == "https://x/b.jpg" })
        #expect(first == .init(urlString: "https://x/q.jpg", mode: .fill))
    }

    @Test("Alles gescheitert oder kein Bild: Titelfläche (kein Kandidat)")
    func noCandidate() {
        #expect(LandscapeCardImagePlan.first(for: item()) == nil)
        let value = item(poster: "https://x/p.jpg", backdrop: "https://x/b.jpg")
        #expect(LandscapeCardImagePlan.first(for: value, isUnavailable: { _ in true }) == nil)
        #expect(LandscapeCardImagePlan.first(for: item(poster: "  ", backdrop: "")) == nil)
    }

    @Test("Dieselbe Adresse als Szenenbild und Anbieter-Querbild zählt einmal")
    func duplicateSceneAddress() {
        let value = item(backdrop: "https://x/b.jpg", provider: "https://x/b.jpg")
        #expect(LandscapeCardImagePlan.candidates(for: value).count == 1)
    }

    @Test("Zielgröße: Karte beim Füllen, 2:3-Plakatfläche in Kartenhöhe beim Einpassen")
    func targetSizes() {
        let fill = LandscapeCardImagePlan.Candidate(urlString: "a", mode: .fill)
        let fit = LandscapeCardImagePlan.Candidate(urlString: "a", mode: .fit)
        #expect(fill.targetSize(cardWidth: 491, cardHeight: 276) == CGSize(width: 491, height: 276))
        #expect(fit.targetSize(cardWidth: 491, cardHeight: 276) == CGSize(width: 184, height: 276))
    }

    @Test("Nur ein endgültiger Bildfehler schließt die Adresse aus, ein vorübergehender nicht")
    func onlyDefinitiveFailureExcludes() {
        #expect(LandscapeCardImagePlan.excludes(after: .definitive))
        #expect(!LandscapeCardImagePlan.excludes(after: .transient))
    }
}
