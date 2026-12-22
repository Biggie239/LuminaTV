import Foundation

/// Was die Film-Detailseite über das lokal gespeicherte TMDB-Szenenbild eines Titels weiß.
/// Die Lesung ist asynchron; ohne ausdrücklichen Zustand wäre „noch nicht
/// gelesen" von „kein Treffer" nicht zu unterscheiden, und der Hero zeigte im ersten Bild das
/// Anbieterbild, das er nach der Lesung wieder tauschte.
///
/// - `unread`: Die Lesung läuft noch. Der Hero gibt **kein** Anbieterbild frei (neutrale Fläche).
/// - `hit`: Das gespeicherte Bild steht.
/// - `miss`: Bestätigt kein Treffer. Das Anbieterbild ist das Erstbild; ein späteres
///   Bild aus der Anreicherung ersetzt es wie bisher.
///
/// Der Zustand gehört einem Titel (`owner`): Eine wiederverwendete Seite zeigt nie das Bild des
/// vorherigen Titels, ein erneutes Laden **desselben** Titels verwirft einen Treffer aber nicht
/// vor der neuen Lesung.
public struct KnownBackdropState: Equatable, Sendable {
    public enum Reading: Equatable, Sendable {
        case unread
        case hit(String)
        case miss
    }

    public let owner: String?
    public let reading: Reading
    /// B-889: Das lokal gespeicherte Anbieter-Querbild des Titels (Cache, kein Netz), falls bekannt.
    public let providerBackdrop: String?

    public static let unread = KnownBackdropState(owner: nil, reading: .unread)

    public init(owner: String?, reading: Reading, providerBackdrop: String? = nil) {
        self.owner = owner
        self.reading = reading
        self.providerBackdrop = providerBackdrop
    }

    /// Beim Start eines Ladelaufs: derselbe Titel behält seinen Stand, ein anderer beginnt ungelesen.
    public func beginningLoad(for owner: String) -> KnownBackdropState {
        self.owner == owner ? self : KnownBackdropState(owner: owner, reading: .unread)
    }

    /// Ergebnis der lokalen Lesung: eine brauchbare Adresse ist ein Treffer, sonst bestätigt kein Treffer.
    public func finishingRead(
        url: String?, providerBackdrop: String? = nil, for owner: String
    ) -> KnownBackdropState {
        KnownBackdropState(
            owner: owner,
            reading: DisplayArtworkPriority.usable(url).map(Reading.hit) ?? .miss,
            providerBackdrop: DisplayArtworkPriority.usable(providerBackdrop)
        )
    }

    /// Das Bild der Hero-Fläche. Ein bereits geladenes Szenenbild der Anreicherung gewinnt immer;
    /// danach entscheidet die lokale Lesung. Tote Anbieteradressen fallen aus (B-753).
    ///
    /// **Bei ausgeschalteter Anreicherung (B-824) gibt es nichts zu lesen:** Das Anbieterbild steht
    /// sofort, ohne Wartezustand — und ein früher gelesener Treffer (TMDB) wird nicht mehr gezeigt.
    ///
    /// **B-889, Anbieter-Szene:** Das erste brauchbare, nicht als tot gemeldete Querbild des
    /// Anbieters aus `providerBackdrop` (Metadaten) und dem gespeicherten Stand (nur beim passenden
    /// Titel). Mit Anreicherung gewinnt ein TMDB-Treffer, die Anbieter-Szene füllt die Lücke;
    /// ohne Anreicherung zählt nur die Anbieter-Szene. `awaitsProviderRead` hält die Fläche bei
    /// ausgeschalteter Anreicherung neutral, solange die lokale Lesung des Anbieterbildes läuft.
    public func heroImage(
        for owner: String,
        enrichmentEnabled: Bool,
        metadataBackdrop: String?,
        providerOrPoster: String?,
        providerBackdrop: String? = nil,
        awaitsProviderRead: Bool = false,
        isUnavailable: (String) -> Bool
    ) -> String? {
        if let backdrop = DisplayArtworkPriority.usable(metadataBackdrop), !isUnavailable(backdrop) {
            return backdrop
        }
        let ownsState = self.owner == owner
        let providerScene = [providerBackdrop, ownsState ? self.providerBackdrop : nil]
            .lazy
            .compactMap { DisplayArtworkPriority.usable($0) }
            .first { !isUnavailable($0) }
        guard enrichmentEnabled else {
            let isRead = ownsState && reading != .unread
            if !isRead, awaitsProviderRead, providerScene == nil { return nil }
            return DisplayArtworkPriority.wideStageImage(
                backdrop: DisplayArtworkPriority.sceneBackdrop(
                    enrichmentEnabled: false, enrichmentBackdrop: nil, providerBackdrop: providerScene
                ),
                providerOrPoster: providerOrPoster,
                isUnavailable: isUnavailable
            )
        }
        guard ownsState else { return nil }
        switch reading {
        case .unread:
            return nil
        case .hit(let hitURL):
            // Ein als tot gemeldeter Treffer fällt weg; das Anbieter-Querbild füllt die Lücke.
            let url = DisplayArtworkPriority.usable(hitURL).flatMap { isUnavailable($0) ? nil : $0 }
            return DisplayArtworkPriority.wideStageImage(
                backdrop: DisplayArtworkPriority.sceneBackdrop(
                    enrichmentEnabled: true, enrichmentBackdrop: url, providerBackdrop: providerScene
                ),
                providerOrPoster: providerOrPoster,
                isUnavailable: isUnavailable
            )
        case .miss:
            return DisplayArtworkPriority.wideStageImage(
                backdrop: DisplayArtworkPriority.sceneBackdrop(
                    enrichmentEnabled: true, enrichmentBackdrop: nil, providerBackdrop: providerScene
                ),
                providerOrPoster: providerOrPoster,
                isUnavailable: isUnavailable
            )
        }
    }
}
