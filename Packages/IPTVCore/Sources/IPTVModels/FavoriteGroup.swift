import Foundation
import SwiftData

/// Als Favorit markierte Kategorie (B-834): eine Zeile pro (Quelle, Art, Gruppentitel) —
/// CloudKit-synced (private DB), damit der Stern auf allen Geräten gilt. Spiegelbild von
/// `HiddenGroup` (B-426): BEWUSST ohne `profileID` (eine geteilte Liste für alle Profile) und
/// ohne Datumsspalte (die Reihenfolge ist alphabetisch, nicht chronologisch). Regel 5: kein
/// `@Attribute(.unique)` auf synced Typen — die Schreibseite (`FavoriteGroupRepository`) ist
/// duplikat-tolerant. Alle Felder tragen Defaults (CloudKit verlangt das).
@Model
public final class FavoriteGroup {
    public var id: UUID = UUID()
    public var sourceID: UUID?
    /// Roh-Form von `kind` — `#Predicate` kann keine Enums vergleichen (Muster `HiddenGroup`).
    public var kindRawValue: String = ChannelKind.live.rawValue
    /// `nil` = „Ohne Gruppe"-Sammel-Bucket (auch der ist markierbar).
    public var groupTitle: String?

    public var kind: ChannelKind {
        get { ChannelKind(rawValue: kindRawValue) ?? .live }
        set { kindRawValue = newValue.rawValue }
    }

    public init(sourceID: UUID?, kind: ChannelKind, groupTitle: String?) {
        self.sourceID = sourceID
        self.kindRawValue = kind.rawValue
        self.groupTitle = groupTitle
    }
}
