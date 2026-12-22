import Foundation
import SwiftData

/// **Die zuletzt gewählte Fassung eines Titels** (B-908 P3, Plan 5.2, Nutzerentscheid E3): eine
/// Zeile je (Quelle, Art, Titel-Kennung), die sich merkt, welche Fassung auf **diesem Gerät** zuletzt
/// bewusst gewählt oder gestartet wurde.
///
/// **Rein lokal, nie über CloudKit** (Regel 3, E3): Apple TV und iPhone bevorzugen sinnvoll
/// verschiedene Qualitäten, ein Abgleich über iCloud wäre falsch. Die Zeile folgt der Quelle
/// (`ChannelCacheRepository.removeAll`) und dem App-Reset (Katalog-Partition).
///
/// **Der Anker einer Fassung** (§19 K5): Filme und Xtream-Serien tragen die Stream-Kennung
/// (`anchorStreamID`). Eine M3U-Serie hat keine Stream-Kennung, sondern die Identität
/// (Quelle, Gruppe, Serienschlüssel) wie `FavoriteChannel`: Dort ist `anchorStreamID` leer und
/// `anchorSeriesKey`/`anchorGroupTitle` tragen die Fassung. Ein leerer Gruppentitel ist derselbe
/// Eimer wie `nil` (Faltregel der Favoriten).
///
/// **Kein `@Attribute(.unique)`.** Die Eindeutigkeit je (Quelle, Art, Kennung) hält der
/// Schreibweg (`TitleVersionChoiceStore`); letzter Schreiber gewinnt bewusst.
@Model
public final class TitleVersionChoice {
    #Index<TitleVersionChoice>([\.sourceID, \.kindRawValue, \.titleKey])

    public var sourceID: UUID = UUID()
    /// Raw-String statt Enum wegen der `#Predicate`-Enum-Limitation (Muster `CachedChannel`).
    public var kindRawValue: String = ChannelKind.vod.rawValue
    public var titleKey: String = ""
    /// Stream-Kennung der gewählten Fassung; leer bei einer M3U-Serie.
    public var anchorStreamID: String = ""
    /// Nur M3U-Serien: Serienschlüssel und Gruppe der gewählten Fassung.
    public var anchorSeriesKey: String?
    public var anchorGroupTitle: String?
    public var chosenAt: Date = Date()

    public var kind: ChannelKind {
        get { ChannelKind(rawValue: kindRawValue) ?? .vod }
        set { kindRawValue = newValue.rawValue }
    }

    public init(
        sourceID: UUID = UUID(), kind: ChannelKind = .vod, titleKey: String = "",
        anchorStreamID: String = "", anchorSeriesKey: String? = nil, anchorGroupTitle: String? = nil,
        chosenAt: Date = Date()
    ) {
        self.sourceID = sourceID
        self.kindRawValue = kind.rawValue
        self.titleKey = titleKey
        self.anchorStreamID = anchorStreamID
        self.anchorSeriesKey = anchorSeriesKey
        self.anchorGroupTitle = anchorGroupTitle
        self.chosenAt = chosenAt
    }
}
