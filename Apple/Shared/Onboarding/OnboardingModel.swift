import SwiftUI
import IPTVDesignSystem

/// Gemeinsame Daten- und Zustandsgrundlage des Onboardings (Design-Handoff „Canvas-4", Turns 12/13).
/// Die drei Wertversprechen (Filme, Serien, Live-Sport) sind auf beiden Plattformen identisch — nur
/// die Präsentation unterscheidet sich: Apple TV zeigt ein cinematisches Storyboard
/// (`OnboardingStoryboardView`), das iPhone drei durchwischbare Seiten (`OnboardingPagesView`).
/// Dieses Modul hält deshalb nur die geteilten Texte, den Akzent-Ton je Szene und das
/// Erststart-Flag; die Illustrationen selbst leben in den plattformspezifischen Views.

/// Farbton der „Eyebrow"-Zeile (Kicker über der Headline). Seit B-898 R10a-8 (Nutzerentscheid N5)
/// tragen beide Töne Text sekundär: Amber gehört allein dem Knopf, der rote Sport-Kicker ist
/// entfallen. Die Fälle bleiben, weil die Szenendaten sie benennen und die Texte unberührt bleiben.
enum OnboardingEyebrowTint {
    case amber
    case live

    func color(for scheme: ColorScheme) -> Color {
        DesignTokens.secondaryText(for: scheme)
    }
}

/// Eine Onboarding-Szene. `titleLead`/`titleAccent` sind die zwei Headline-Zeilen (die zweite in
/// Akzentfarbe, wie im Handoff). Subtitel unterscheiden sich bewusst leicht zwischen TV (länger) und
/// iPhone (kompakter) — beide Fassungen stehen hier, die jeweilige View wählt die passende.
struct OnboardingScene: Identifiable {
    let id: Int
    let eyebrow: LocalizedStringKey
    let eyebrowTint: OnboardingEyebrowTint
    let titleLead: LocalizedStringKey
    let titleAccent: LocalizedStringKey
    let subtitleTV: LocalizedStringKey
    let subtitlePhone: LocalizedStringKey
    /// Beschriftung des Primär-CTA dieser Szene — auf der letzten Szene „Los geht's", sonst „Weiter".
    let primaryButtonTitle: LocalizedStringKey

    var isFinal: Bool { id == OnboardingScene.all.count - 1 }

    // Berechnet statt gespeichert: eine gespeicherte `static let` von `[OnboardingScene]` gilt unter
    // Swift-6-Strict-Concurrency als potenziell geteilter, veränderlicher Zustand (`LocalizedStringKey`
    // ist nicht `Sendable`). Als berechnete Property gibt es keinen geteilten Speicher — die drei
    // Szenen sind Konstantdaten, der Neuaufbau ist vernachlässigbar.
    static var all: [OnboardingScene] {[
        OnboardingScene(
            id: 0,
            // B-888 (Nutzerentscheid 2026-11-14): Der Kicker nennt alle drei Angebote, die Seite
            // verspricht; „Großes Kino." bleibt als Bild.
            eyebrow: "FILME · SERIEN · LIVE",
            eyebrowTint: .amber,
            titleLead: "Großes Kino.",
            titleAccent: "Bei dir zuhause.",
            // B-881 / DES-0014: nur, was ab Werk jede Quelle liefert (Anreicherung ist optional).
            subtitleTV: "Deine ganze Sammlung auf einer Bühne — Filme, Serien und Live-TV aus deinen eigenen Quellen.",
            subtitlePhone: "Deine ganze Sammlung auf einer Bühne — Filme, Serien und Live-TV aus deinen eigenen Quellen.",
            primaryButtonTitle: "Weiter"
        ),
        OnboardingScene(
            id: 1,
            eyebrow: "FÜR BINGE-WATCHER",
            eyebrowTint: .amber,
            titleLead: "Nur noch",
            titleAccent: "eine Folge.",
            // B-604 (Produktentscheid 2026-07-30): „bevor der Abspann endet" versprach eine
            // Abspann-Erkennung, die es bei IPTV-Streams nicht geben kann (keine Kapitel-/
            // Abspann-Metadaten). Der Satz sagt jetzt exakt das, was die Funktion tut.
            subtitleTV: "Weiterschauen merkt sich alles: Staffel, Folge, Sekunde. Die nächste Folge startet automatisch — ganz ohne Zutun.",
            subtitlePhone: "Weiterschauen merkt sich Staffel, Folge und Sekunde — die nächste Folge startet automatisch.",
            primaryButtonTitle: "Weiter"
        ),
        OnboardingScene(
            id: 2,
            eyebrow: "FÜR SPORT-FANS",
            eyebrowTint: .live,
            titleLead: "Live. Lauter.",
            titleAccent: "Mittendrin.",
            // B-888: EPG nur, wenn die Quelle eines liefert (nicht jede M3U hat einen Programmführer).
            subtitleTV: LocalizedStringKey(
                "Deine Sender mit Favoriten — und mit EPG, wenn deine Quelle eines liefert. Bei unterstützten Live-Sendern aus einer Gruppe "
                    + "wechseln Links und Rechts den Sender, solange die Bedienung ausgeblendet ist."
            ),
            subtitlePhone: LocalizedStringKey(
                "Deine Sender mit Favoriten — und mit EPG, wenn deine Quelle eines liefert. Bei unterstützten Live-Sendern aus einer Gruppe "
                    + "wechselst du per Wisch nach links oder rechts."
            ),
            primaryButtonTitle: "Los geht's"
        )
    ]}
}

/// Erststart-Gate. Bewusst gerätelokal (`@AppStorage`, nicht über CloudKit synchronisiert): das
/// Onboarding ist eine einmalige Einführung pro Gerät/Installation — dieselbe Logik wie beim
/// Erscheinungsbild (`AppearanceMode`) und der TMDB-Anreicherung. `AppEntryView` liest das Flag,
/// zeigt das Onboarding nach dem Splash und setzt es beim Abschließen/Überspringen.
enum OnboardingGate {
    static let completedKey = "hasCompletedOnboarding"
}
