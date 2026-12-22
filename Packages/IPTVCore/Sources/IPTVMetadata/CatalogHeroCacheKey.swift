import Foundation
import IPTVModels
import IPTVSync

/// **Der dauerhafte Schlüssel des Plakat-Kopfes** — alles, was das Ergebnis ändern kann, in einer
/// Form, die einen Neustart überlebt. Die Datei (`CatalogHeroFileStore`) gilt nur bei exakter
/// Gleichheit.
///
/// **Warum nicht der Schlüssel des Arbeitsspeicher-Memos:** Dort steckt ein `hashValue` der
/// ausgeblendeten Gruppen (prozesslokal zufällig) und ein Sitzungszähler (startet bei 0 und steigt
/// auch bei einem fehlgeschlagenen Import). Beides sagt nach einem Neustart nichts mehr. Hier
/// stehen stattdessen die sortierte Titelliste und die dauerhafte Katalog-Generation.
public struct CatalogHeroCacheKey: Codable, Equatable, Hashable, Sendable {
    /// Wie die „Ohne Gruppe"-Kategorie in `hiddenGroups` steht. Ein Steuerzeichen, damit kein echter
    /// Gruppentitel damit kollidiert.
    public static let noGroupSentinel = "\u{1F}nil"

    public let sourceID: UUID
    public let kind: ChannelKind
    /// Aktive Katalog-Generation der Art (`CatalogDurableState`). `nil` = noch nie umgeschaltet.
    public let catalogGeneration: UUID?
    /// Gespeicherte Ableitungsversion der Serien (`CatalogDurableState`); für Filme fest `0`, damit
    /// eine Serien-Nachpflege den Film-Kopf nicht entwertet.
    public let derivationVersion: Int
    public let trendFetchedAt: Date?
    public let contentLanguage: String
    /// Die für diese (Quelle, Art) ausgeblendeten Gruppentitel — **sortiert und ohne Dubletten**,
    /// die „Ohne Gruppe"-Kategorie als `noGroupSentinel`. Die Reihenfolge, in der das Set sie
    /// liefert, darf das Ergebnis nicht ändern.
    public let hiddenGroups: [String]
    /// Siehe `startGroups(from:)`.
    public let startGroups: String
    public let allowsArtwork: Bool
    public let allowsInformation: Bool
    /// Rest des v5-Dateivertrags (früher der TheTVDB-Token-Zustand). Seit B-902 PR 8 schreibt die App hier
    /// immer `false`; das Feld bleibt im Schlüssel, damit sich das Dateiformat nicht ändert.
    public let hasAPIKey: Bool
    /// B-902 PR 4b: Liegt ein TMDB-Schlüssel vor? Plakate, Texte und Wertung des Kopfes kommen jetzt
    /// von TMDB; ein Kopf, der vor dem Eintreffen des Schlüssels gebaut wurde, trägt noch Anbieterbilder
    /// und ist danach veraltet (hart, nie `trendOnly`). Getrennt vom Altfeld `hasAPIKey`.
    public let hasTMDBKey: Bool
    /// B-876 PR 7a: Abdruck des Sperrstands (`ContentLockSnapshot.cacheFingerprint`) — `nil`, solange
    /// nichts verborgen wird. Der Kopf unter greifender Sperre ist ein anderer Kopf als der offene:
    /// Eine in offener Sitzung gebaute Datei gilt gesperrt als veraltet. **Optional und ohne
    /// Kategorienamen:** Alte Dateien bleiben lesbar (fehlendes Feld = `nil`), und auf der Platte
    /// steht nur der Abdruck.
    public let lockFingerprint: String?
    /// B-908 P6-5-1: `true`, wenn die Neuzugänge dieses Kopfes nach Titel gebündelt wurden (Lese-Tor offen und Nutzerschalter
    /// an); `nil` heißt der heutige Weg. **Optional wie `lockFingerprint`:** Alte Dateien bleiben lesbar (fehlendes Feld =
    /// `nil`) und gleichen bei ausgeschalteter Betriebsart bitgleich, das Dateiformat braucht keine neue Fassung. Die
    /// Tor-Generation steht bewusst nur im Arbeitsspeicher-Schlüssel: Sie ist ein Sitzungszähler und sagt nach einem
    /// Neustart nichts mehr.
    public let titleBundling: Bool?

    public init(
        sourceID: UUID,
        kind: ChannelKind,
        catalogGeneration: UUID?,
        derivationVersion: Int,
        trendFetchedAt: Date?,
        contentLanguage: String,
        hiddenGroups: [String],
        startGroups: String,
        allowsArtwork: Bool,
        allowsInformation: Bool,
        hasAPIKey: Bool,
        hasTMDBKey: Bool = false,
        lockFingerprint: String? = nil,
        titleBundling: Bool? = nil
    ) {
        self.sourceID = sourceID
        self.kind = kind
        self.catalogGeneration = catalogGeneration
        self.derivationVersion = derivationVersion
        self.trendFetchedAt = trendFetchedAt
        self.contentLanguage = contentLanguage
        self.hiddenGroups = Array(Set(hiddenGroups)).sorted()
        self.startGroups = startGroups
        self.allowsArtwork = allowsArtwork
        self.allowsInformation = allowsInformation
        self.hasAPIKey = hasAPIKey
        self.hasTMDBKey = hasTMDBKey
        self.lockFingerprint = lockFingerprint
        self.titleBundling = titleBundling
    }

    /// Die `hiddenGroups` aus den ausgeblendeten Gruppen der App — **nur die Schlüssel dieser Quelle
    /// und Art**: Ein Ausblenden anderswo darf den Kopf hier nicht neu bauen lassen. Die
    /// „Ohne Gruppe"-Kategorie steht als `noGroupSentinel`.
    public static func hiddenGroups(
        in keys: Set<HiddenGroupKey>, sourceID: UUID, kind: ChannelKind
    ) -> [String] {
        keys
            .filter { $0.sourceID == sourceID && $0.kind == kind }
            .map { $0.groupTitle ?? noGroupSentinel }
    }

    /// Die Start-Kategorien als stabile Zeichenkette. `nil` („kein Kategoriefilter") und eine
    /// leere Liste („keine Start-Kategorie, der Neuzugangs-Zufluss bleibt leer") bleiben
    /// unterscheidbar; ein leerer Titel zählt wie „Ohne Gruppe".
    public static func startGroups(from titles: [String?]?) -> String {
        guard let titles else { return "\u{0}" }
        return titles
            .map { $0.flatMap { $0.isEmpty ? nil : $0 } ?? "\u{0}nil" }
            .joined(separator: "\u{1F}")
    }
}

/// Wie weit ein gespeicherter Kopf vom aktuellen Stand abweicht.
public enum CatalogHeroStaleness: Sendable, Equatable {
    /// Der Schlüssel ist exakt gleich.
    case fresh
    /// Nur die Trendliste ist eine andere (`trendFetchedAt`): Die gespeicherten Plätze zeigen auf
    /// denselben Katalog, dieselbe Ausblendung und dieselbe Sprache.
    case trendOnly
    /// B-980: Nur Katalogstand, ausgeblendete oder Start-Kategorien weichen ab (mit oder ohne
    /// Trendliste). Die Plätze sind zeigbar, **nachdem** jeder gegen den aktuellen Katalog geprüft
    /// ist (`CatalogHeroStoredCheck`) — nie ungeprüft.
    case verifiable
    /// Jede andere Abweichung, darunter immer der Sperrstand.
    case hard
}

extension CatalogHeroCacheKey {
    /// Stuft einen gespeicherten Schlüssel gegen den aktuellen ein. **Eine Negativliste:** Beide
    /// Schlüssel werden ohne die jeweils tolerierten Felder verglichen; jedes später ergänzte Feld
    /// fließt damit automatisch in den Vergleich ein und ergibt `hard`.
    /// (`withoutTrend` setzt den Schlüssel über den vollständigen Initializer neu zusammen — ein
    /// neues Feld bricht dort den Bau, bis es hier bedacht ist.)
    public static func staleness(
        stored: CatalogHeroCacheKey, current: CatalogHeroCacheKey
    ) -> CatalogHeroStaleness {
        if stored == current { return .fresh }
        if stored.withoutTrend == current.withoutTrend { return .trendOnly }
        return stored.withoutCatalogState == current.withoutCatalogState ? .verifiable : .hard
    }

    /// Ohne alles, was die Prüfung gegen den aktuellen Katalog abdeckt.
    private var withoutCatalogState: CatalogHeroCacheKey {
        CatalogHeroCacheKey(
            sourceID: sourceID, kind: kind, catalogGeneration: nil,
            derivationVersion: derivationVersion, trendFetchedAt: nil,
            contentLanguage: contentLanguage, hiddenGroups: [], startGroups: "",
            allowsArtwork: allowsArtwork, allowsInformation: allowsInformation, hasAPIKey: hasAPIKey,
            hasTMDBKey: hasTMDBKey, lockFingerprint: lockFingerprint, titleBundling: titleBundling
        )
    }

    private var withoutTrend: CatalogHeroCacheKey {
        CatalogHeroCacheKey(
            sourceID: sourceID, kind: kind, catalogGeneration: catalogGeneration,
            derivationVersion: derivationVersion, trendFetchedAt: nil,
            contentLanguage: contentLanguage, hiddenGroups: hiddenGroups, startGroups: startGroups,
            allowsArtwork: allowsArtwork, allowsInformation: allowsInformation, hasAPIKey: hasAPIKey,
            hasTMDBKey: hasTMDBKey, lockFingerprint: lockFingerprint, titleBundling: titleBundling
        )
    }
}
