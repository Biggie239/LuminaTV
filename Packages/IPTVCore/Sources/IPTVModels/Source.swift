import Foundation
import SwiftData

public enum SourceKind: String, Codable, Sendable, CaseIterable {
    case m3uURL, xtream, stalker
}

@Model
public final class Source {
    public var id: UUID = UUID()
    public var kind: SourceKind = SourceKind.m3uURL
    public var displayName: String = ""
    public var credentialRef: UUID?        // Verweis auf Keychain — nie das Secret selbst
    public var createdAt: Date = Date()
    /// DEPRECATED (B-440, PR #66): Profil-Scoping ist durch die aktive Quelle abgelöst — dieses Feld
    /// wird nicht mehr gelesen/geschrieben (immer `nil`). Es BLEIBT nur, damit das CloudKit-synced
    /// Schema gegenüber Bestands-Stores unverändert bleibt (nicht-additives Entfernen könnte den
    /// App-Start brechen, wie `lastRefreshedAt`).
    public var profileID: UUID?
    /// Zeitpunkt des letzten erfolgreichen Imports — HISTORISCH/UNGENUTZT seit B-409:
    /// der Kanal-Cache ist geräte-lokal (Regel 3), dieses Feld war aber
    /// CloudKit-synced — Gerät B zeigte „gerade eben", obwohl SEIN lokaler Cache leer/alt war.
    /// Die Anzeige liest seitdem `CachedSourceMeta` (geräte-lokal, `ChannelCacheRepository
    /// .lastRefreshed(sourceID:)`) statt dieses Felds. Bleibt am Modell stehen, weil CloudKit nur
    /// additive Schema-Änderungen erlaubt (Regel 5) — ein Entfernen ist nicht sicher rückgängig
    /// zu machen und würde Bestandsdaten auf synced Geräten riskieren.
    public var lastRefreshedAt: Date?
    /// B-733: Es EXISTIERT eine eigene XMLTV-Adresse für diese Quelle (Wert liegt nur in der
    /// Keychain). Trägt nie eine Adresse und nie Zugangsdaten — nur die Tatsache samt Zeitpunkt.
    /// Additiv mit Default `nil`, kein `@Attribute(.unique)`.
    public var epgOverrideSetAt: Date?
    /// Geordnete „Filme entdecken"-Auswahl als versioniertes, atomar synchronisiertes Paket.
    /// `nil` bedeutet: Dieser Source-Datensatz stammt noch aus einem Stand vor dem iCloud-Abgleich
    /// der Auswahl. Die eigentlichen Titel werden im Sync-Modul codiert; hier liegen nur Daten.
    public var discoverVODSelectionData: Data?
    /// Wie `discoverVODSelectionData`, getrennt für „Serien entdecken". Zwei Felder verhindern,
    /// dass eine Änderung der Filmwahl gleichzeitig die unabhängig geänderte Serienwahl ersetzt.
    public var discoverSeriesSelectionData: Data?

    public init(kind: SourceKind, displayName: String, credentialRef: UUID? = nil) {
        self.kind = kind
        self.displayName = displayName
        self.credentialRef = credentialRef
        self.createdAt = Date()
    }
}
