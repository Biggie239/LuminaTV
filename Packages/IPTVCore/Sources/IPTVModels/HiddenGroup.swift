import Foundation
import SwiftData

/// Ausgeblendete Kategorie (B-426): eine Zeile pro (Quelle, Art, Gruppentitel) — CloudKit-synced
/// (private DB), damit „einmal ausblenden" auf allen Geräten gilt (User-Entscheid 2026-07-10).
/// BEWUSST ohne `profileID`: EINE geteilte Liste für alle Profile (Kategorien-Aufräumen ist
/// Katalog-Pflege, kein Profil-Geschmack — User-Entscheid). Regel 5: kein `@Attribute(.unique)`
/// auf synced Typen — die Lese-/Schreibseite (`HiddenGroupRepository`) ist duplikat-tolerant.
@Model
public final class HiddenGroup {
    public var id: UUID = UUID()
    public var sourceID: UUID?
    /// Roh-Form von `kind` — `#Predicate` kann keine Enums vergleichen (Muster `CachedChannel`).
    public var kindRawValue: String = ChannelKind.live.rawValue
    /// `nil` = „Ohne Gruppe"-Sammel-Bucket (auch der ist ausblendbar).
    public var groupTitle: String?
    public var hiddenAt: Date = Date()

    public var kind: ChannelKind {
        get { ChannelKind(rawValue: kindRawValue) ?? .live }
        set { kindRawValue = newValue.rawValue }
    }

    public init(sourceID: UUID?, kind: ChannelKind, groupTitle: String?, hiddenAt: Date = Date()) {
        self.sourceID = sourceID
        self.kindRawValue = kind.rawValue
        self.groupTitle = groupTitle
        self.hiddenAt = hiddenAt
    }
}
