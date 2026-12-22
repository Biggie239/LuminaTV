import Foundation
import SwiftData

/// Die Art einer Änderungszeile (B-905, Plan §3.1). Die Rohwörter stehen in CloudKit und sind
/// **eingefroren**: Umbenennen oder Wiederverwenden eines Worts ließe ältere App-Versionen die Zeile
/// falsch lesen. Unbekannte Wörter (neuere App-Version) werden beim Lesen übersprungen.
public enum EPGChangeKind: String, Sendable, CaseIterable {
    /// Neue eigene Quelle. Trägt die Ausgangswerte (Name, Adressfassung, Schalter, Intervall, Platz).
    case create
    /// Übernahme einer Playlist-Adresse (Altfeld) als Quelle. Trägt dieselben Ausgangswerte wie `create`
    /// plus die Herkunfts-Playlist in `legacyPlaylistSourceID`.
    case adopt
    case name
    case address
    case enabled
    case interval
    case order
    /// Löschung. Gewinnt immer; keine weitere Zeile hebt sie auf.
    case delete
    /// Anbieter-EPG einer Playlist ein- oder ausschalten (`entryID` = Kennung der Playlist).
    case providerEnabled
    case providerInterval
}

/// **Eine unveränderliche Nutzerhandlung an der Liste der EPG-Quellen** (B-905, Plan §3.1).
///
/// Der einzige synchronisierte Typ des Features, und er wird **nur eingefügt**: Keine Zeile wird je
/// geändert, gelöscht wird sie nur beim Löschen ihrer Playlist (Anbieter-Zeilen) und im Cloud-Reset.
/// Der Zustand der Liste ist eine reine Funktion der Menge aller Zeilen (`EPGSettings.fold`) — wie
/// CloudKit zwei Änderungen derselben Zeile zusammenführt, ist deshalb ohne Belang, es gibt keine.
///
/// **Die Adresse steht nie hier.** Die Zeile trägt nur die Kennung einer Schlüsselbund-Fassung
/// (`addressVersionID`); die Adresse selbst liegt im Schlüsselbund (`EPGAddressStore`). EPG-Daten und
/// Status bleiben ebenfalls lokal (Architekturregel 3).
///
/// CloudKit-Konventionen wie bei den übrigen synchronisierten Typen: Vorgaben auf allen Attributen,
/// kein `@Attribute(.unique)` (Architekturregel 5), additive Einführung ans Ende des Schemas.
@Model
public final class EPGSourceChange {
    /// Eindeutig je Zeile. Doppelt eintreffende Zeilen (gleiche `changeID`) zählen einmal.
    public var changeID: UUID = UUID()
    /// Die Quelle, die die Zeile betrifft; bei Anbieter-Zeilen die Kennung der Playlist.
    public var entryID: UUID = UUID()
    /// Rohwort von `EPGChangeKind`. Als Text, damit unbekannte Arten einer neueren App-Version
    /// überleben und nur übersprungen werden.
    public var kindRaw: String = ""
    /// Zähler je Quelle und Merkmal (Plan §3.2 Punkt 4): Ausgangswerte tragen 0, jede ausdrückliche
    /// Änderung 1 + den höchsten bekannten Zähler dieses Merkmals.
    public var counter: Int = 0
    /// Nur der letzte Entscheider bei Gleichstand des Zählers. Nie die Ordnung allein.
    public var createdAt: Date = Date()
    public var displayName: String?
    public var addressVersionID: UUID?
    public var flag: Bool?
    /// Stunden; 0 heißt „Nur von Hand“.
    public var intervalHours: Int?
    public var sortIndex: Int?
    /// Nur bei `adopt`: die Playlist, deren Altfeld übernommen wurde.
    public var legacyPlaylistSourceID: UUID?

    /// Die Art, sofern dieser Build sie kennt.
    public var kind: EPGChangeKind? { EPGChangeKind(rawValue: kindRaw) }

    public init(
        changeID: UUID = UUID(),
        entryID: UUID,
        kindRaw: String,
        counter: Int,
        createdAt: Date,
        displayName: String? = nil,
        addressVersionID: UUID? = nil,
        flag: Bool? = nil,
        intervalHours: Int? = nil,
        sortIndex: Int? = nil,
        legacyPlaylistSourceID: UUID? = nil
    ) {
        self.changeID = changeID
        self.entryID = entryID
        self.kindRaw = kindRaw
        self.counter = counter
        self.createdAt = createdAt
        self.displayName = displayName
        self.addressVersionID = addressVersionID
        self.flag = flag
        self.intervalHours = intervalHours
        self.sortIndex = sortIndex
        self.legacyPlaylistSourceID = legacyPlaylistSourceID
    }
}
