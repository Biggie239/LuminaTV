import Foundation
import IPTVModels

/// Welche Teile der Anreicherung erlaubt sind. In der App steht das seit B-796 fest auf
/// „alles an" (`EnrichmentPolicy.standard`) — es gibt keinen Schalter mehr, der etwas beschneidet.
/// Früher `TMDBEnrichmentPolicy`; seit B-822 (PR 6) quellenneutral benannt.
/// Der Typ bleibt trotzdem: Er ist der Einspeisepunkt, über den Tests einzelne Bereiche gezielt
/// abklemmen, ohne dafür an gespeicherten Werten zu drehen.
public struct EnrichmentPolicy: Sendable, Equatable {
    /// Die Vorgabe der App: Anreicherung vollständig an. Früher `TMDBConfiguration.policy`.
    public static let standard = EnrichmentPolicy(enrichmentEnabled: true)

    public let enrichmentEnabled: Bool
    public let artworkEnabled: Bool
    public let informationEnabled: Bool
    public let creditsEnabled: Bool

    public init(
        enrichmentEnabled: Bool,
        artworkEnabled: Bool = true,
        informationEnabled: Bool = true,
        creditsEnabled: Bool = true
    ) {
        self.enrichmentEnabled = enrichmentEnabled
        self.artworkEnabled = artworkEnabled
        self.informationEnabled = informationEnabled
        self.creditsEnabled = creditsEnabled
    }

    public var allowsArtwork: Bool { enrichmentEnabled && artworkEnabled }
    public var allowsInformation: Bool { enrichmentEnabled && informationEnabled }
    public var allowsCredits: Bool { enrichmentEnabled && creditsEnabled }
    public var allowsBasicDetails: Bool { allowsArtwork || allowsInformation }
    public var allowsRichDetails: Bool { allowsInformation || allowsCredits }
    public var allowsNetworkRequests: Bool { allowsArtwork || allowsInformation || allowsCredits }
}
