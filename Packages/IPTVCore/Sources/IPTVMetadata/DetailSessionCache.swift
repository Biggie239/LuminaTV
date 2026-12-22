import Foundation

/// Identität eines Detail-Standes (B-709). Der TMDB-Fingerabdruck gehört dazu, weil die
/// Detailseiten ihren Ladelauf ohnehin an ihm ausrichten — ein umgelegter Schalter oder ein
/// geänderter API-Key darf keinen Stand aus der Zeit davor zeigen.
public struct DetailSessionKey: Hashable, Sendable {
    public let sourceID: UUID
    /// Projektweite Titel-Identität (Stream-Kennung bzw. Serienschlüssel).
    public let itemID: String
    public let policyFingerprint: String

    public init(sourceID: UUID, itemID: String, policyFingerprint: String) {
        self.sourceID = sourceID
        self.itemID = itemID
        self.policyFingerprint = policyFingerprint
    }
}

/// **Was eine Detailseite behalten darf — und wie lange** (B-709).
///
/// Teuer ist bei jedem Öffnen nicht das Lesen aus der lokalen Datenbank (B-711 hat dafür 0 ms
/// gemessen), sondern der Panel-Aufruf beim Anbieter. Dieser Speicher hält dessen Ergebnis für
/// die Dauer der Sitzung fest.
///
/// **Die Gültigkeitsgrenze ist die Quelle selbst** (Nutzerentscheid 2026-08-13): Wechselt die
/// aktive Quelle, fällt der Bestand; wird der Katalog aktualisiert, steigt eine app-weite Zahl
/// pro Quelle. Der Import-Zeitstempel gehört nicht hierher — er kommt erst danach und ohne
/// Garantie. Ein App-Neustart beginnt ohnehin leer.
///
/// **Gedeckelt, nicht unbegrenzt:** Wer durch hundert Titel blättert, soll nicht hundert
/// Anbieter-Antworten im Speicher halten. Ist der Deckel erreicht, fällt der älteste Eintrag.
public struct DetailSessionCache<Payload: Sendable>: Sendable {
    /// Höchstzahl gehaltener Stände. Mindestens einer — ein Deckel von null wäre ein Speicher,
    /// der nie etwas liefert, und damit eine stille Abschaltung.
    public let capacity: Int

    private var entries: [DetailSessionKey: Payload] = [:]
    /// Einfügereihenfolge, ältester zuerst — trägt die Räumung, ohne eine zweite Wahrheit über
    /// den Bestand zu führen (`entries` bleibt maßgeblich).
    private var insertionOrder: [DetailSessionKey] = []

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { entries.count }

    public func value(for key: DetailSessionKey) -> Payload? {
        entries[key]
    }

    public mutating func store(_ payload: Payload, for key: DetailSessionKey) {
        if entries.updateValue(payload, forKey: key) == nil {
            insertionOrder.append(key)
        }
        evictOldestIfNeeded()
    }

    public mutating func removeAll() {
        entries.removeAll()
        insertionOrder.removeAll()
    }

    /// Verwirft den Bestand EINER Quelle. Aufrufer ist die app-weite Katalogzahl.
    public mutating func remove(sourceID: UUID) {
        for key in insertionOrder where key.sourceID == sourceID {
            entries[key] = nil
        }
        insertionOrder.removeAll { $0.sourceID == sourceID }
    }

    private mutating func evictOldestIfNeeded() {
        while insertionOrder.count > capacity {
            let oldest = insertionOrder.removeFirst()
            entries[oldest] = nil
        }
    }
}
