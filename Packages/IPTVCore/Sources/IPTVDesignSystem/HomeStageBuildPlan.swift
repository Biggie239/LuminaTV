import CoreGraphics
import Foundation
import SwiftUI

/// **Der Aufbauplan der Start-Bühne** (B-898 R3b, Plan 3.4): welche Titel auf die Bühne kommen, ob für sie
/// Szenenbilder geladen werden und ob die Folien die Anbieterbeschreibung tragen — getrennt davon,
/// *wie* die Bühne gerade gezeichnet wird.
///
/// **Der Grund:** Drehen ändert die Fensterform und damit den gezeichneten Aufbau. Unter „Automatisch“
/// darf das weder die Titelauswahl noch die Datenarbeit neu starten, sonst würde jedes Drehen
/// `rebuildRails` auslösen (Joins, Reihen, Netz). Der Plan steht deshalb in der Aufbau-Kennung der
/// Startseite; der gezeichnete Aufbau (`HomeStageMetrics.Arrangement`) nicht.
///
/// | Wahl | gezeichneter Aufbau | Titelregel | lädt Szenenbilder | trägt Beschreibung |
/// |---|---|---|---|---|
/// | Automatisch | jeder | Szenenbild | ja | nein |
/// | Szenenbild | `scene` | Szenenbild | ja | nein |
/// | Plakat | `poster` | Plakat | nein | nein |
/// | Plakat | `split` | Plakat | nein | nein |
/// | Plakat | `scene` (schmal, quer) | Szenenbild | ja | nein |
/// | Apple TV, Plakat | jeder | Plakat | nein | ja |
/// | Apple TV, Szenenbild | jeder | Szenenbild | ja | ja |
public struct HomeStageBuildPlan: Equatable, Sendable {
    /// Nach welcher Regel die Bühnentitel gewählt werden.
    public enum TitleRule: Equatable, Sendable {
        /// Titel mit vorhandenem Szenenbild (Anbieter-Querbild oder TMDB), ohne Größenprüfung.
        case scene
        /// Titel mit scharfem Plakat (Mindestbreite 400 px, B-882), mit gedeckeltem Netz für die Größen.
        case poster
    }

    public let titleRule: TitleRule
    /// Werden für die Bühnentitel Szenenbilder nachgeladen?
    public let loadsBackdrops: Bool
    /// Tragen die Folien die Beschreibung aus der Playlist?
    public let carriesProviderPlot: Bool

    public init(titleRule: TitleRule, loadsBackdrops: Bool, carriesProviderPlot: Bool) {
        self.titleRule = titleRule
        self.loadsBackdrops = loadsBackdrops
        self.carriesProviderPlot = carriesProviderPlot
    }

    /// `true`, wenn die Bühne nach der Plakat-Regel gebaut wird (früher `usesPosterStage`).
    public var usesPosterTitleRule: Bool { titleRule == .poster }

    /// iPhone und iPad: aus der Wahl und dem gezeichneten Aufbau. Unter „Automatisch“ ist der Plan für
    /// jeden Aufbau derselbe — das ist die Invariante, die das Drehen ohne Neuaufbau trägt. Die Beschreibung
    /// steht hier nie auf der Bühne, nur auf der Detailseite (B-974, Nutzerentscheid 2026-12-16).
    public static func make(
        choice: ArtworkPresentationChoice, arrangement: HomeStageMetrics.Arrangement
    ) -> HomeStageBuildPlan {
        switch (choice, arrangement) {
        case (.automatic, _), (_, .scene):
            HomeStageBuildPlan(titleRule: .scene, loadsBackdrops: true, carriesProviderPlot: false)
        case (_, .poster), (_, .split):
            HomeStageBuildPlan(titleRule: .poster, loadsBackdrops: false, carriesProviderPlot: false)
        }
    }

    /// **Die ganze Kette in einem Aufruf** (iPhone und iPad): Rohwert und Kontext des Fensters → Wahl, Stil,
    /// gezeichneter Aufbau → Plan. Die Startseite ruft genau das; wer die Aufbau-Kennung prüft, kann es ohne
    /// Oberfläche nachrechnen.
    public static func resolve(
        raw: String, context: ArtworkPresentation.Context, windowWidth: CGFloat
    ) -> HomeStageBuildPlan {
        let arrangement = HomeStageMetrics.arrangement(
            style: ArtworkPresentation.style(raw: raw, context: context),
            windowWidth: windowWidth, windowShape: context.windowShape,
            isPlainPhone: context.isPlainPhone
        )
        return make(choice: ArtworkPresentation.choice(raw: raw, context: context), arrangement: arrangement)
    }

    /// Apple TV: hängt nur an der Wahl, nie an der Fensterform. **Beide Darstellungen tragen die
    /// Beschreibung** (B-898 R4): Szenenbild und Plakat zeigen denselben Textblock.
    public static func tv(style: ArtworkPresentationStyle) -> HomeStageBuildPlan {
        switch PosterStageDecision.tvStageVariant(style: style) {
        case .backdropCaption:
            HomeStageBuildPlan(titleRule: .scene, loadsBackdrops: true, carriesProviderPlot: true)
        case .programmheftSplit:
            HomeStageBuildPlan(titleRule: .poster, loadsBackdrops: false, carriesProviderPlot: true)
        }
    }
}
