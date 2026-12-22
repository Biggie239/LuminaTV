import Foundation

/// Die aufgelösten Bildadressen einer Sitzung — **gedeckelt, damit sie nicht unbegrenzt wächst**
/// (B-660).
///
/// **Generisch über den Schlüssel**, damit die Speicher der App `EnrichmentDisplayKey` statt
/// `String` verwenden und ihre Schlüssel nicht mit Platten-Schlüsseln verwechseln können.
///
/// **Warum es diesen Typ gibt.** Bis B-660 lebte dieser Zwischenspeicher als nacktes Dictionary in
/// `RailArtworkStore`, und der wurde je Bildschirm neu angelegt. Er war damit von selbst klein und
/// von selbst kurzlebig. Beides ändert sich mit dem app-weiten Speicher: Ein Katalog mit 50.000
/// Titeln könnte über eine lange Sitzung jeden davon hineinschreiben.
///
/// **Verdrängt wird in Einfügereihenfolge, nicht nach letztem Zugriff.** Ein echtes LRU müsste beim
/// LESEN buchführen — und gelesen wird aus SwiftUI heraus, mitten im Aufbau der Ansicht. Eine
/// Mutation an dieser Stelle ist genau das, was `@Observable` in eine Endlosschleife aus
/// Invalidierung und Neuaufbau treibt. Die Einfügereihenfolge kostet diese Genauigkeit und kommt
/// dafür ohne Schreibzugriff beim Lesen aus.
///
/// **Der Deckel ist ein Sicherheitsnetz, kein Betriebsmittel.** Ein Eintrag sind zwei kurze
/// Zeichenketten; zehntausend davon liegen im niedrigen einstelligen Megabyte-Bereich. Wer ihn
/// erreicht, hat in einer Sitzung mehr Titel gesehen, als eine Sitzung plausibel hergibt — dann ist
/// das Verdrängen der richtige Ausgang und nicht das Wachsen.
public struct ArtworkURLCache<Key: Hashable & Sendable>: Sendable {

    /// Zehntausend Einträge. Bewusst weit über dem, was eine Sitzung erreicht, und weit unter dem,
    /// was Speicher kostet: Der Deckel soll nie im Alltag greifen, sondern nur verhindern, dass ein
    /// Dauerlauf durch einen 50.000-Titel-Katalog unbegrenzt anwächst.
    ///
    /// Berechnet statt gespeichert: Swift kennt keine gespeicherten statischen Eigenschaften in
    /// generischen Typen.
    public static var defaultCapacity: Int { 10_000 }

    private let capacity: Int
    private var values: [Key: String] = [:]
    /// Die Einfügereihenfolge — der älteste noch gültige Eintrag steht bei `head`.
    private var insertionOrder: [Key] = []
    /// **Ein Lesezeiger statt `removeFirst()`**: Ab dem Deckel verdrängt
    /// jede weitere Ablage genau einen Eintrag, und `removeFirst()` schöbe dabei jedes Mal
    /// zehntausend Zeichenketten um eine Stelle. Das passiert auf dem Haupt-Thread, während die
    /// Bilder eintreffen — beim Weiterblättern in einem großen Katalog wäre daraus ein Ruckeln
    /// geworden. Der Zeiger macht das Verdrängen billig; aufgeräumt wird gebündelt.
    private var head = 0

    public init(capacity: Int? = nil) {
        // Ein Deckel unter eins ergäbe einen Speicher, der nichts behält, aber so tut. Lieber eine
        // klare Untergrenze als ein stiller Sonderfall.
        self.capacity = max(1, capacity ?? Self.defaultCapacity)
    }

    public var count: Int { values.count }

    public subscript(key: Key) -> String? {
        values[key]
    }

    /// Legt einen Wert ab. **Ein erneutes Ablegen desselben Schlüssels rückt ihn nicht nach
    /// hinten** — sonst wäre die Reihenfolge doch wieder eine Zugriffsreihenfolge, nur eine
    /// unvollständige, und dieselbe Karte könnte sich durch wiederholtes Rendern dauerhaft
    /// festsetzen.
    public mutating func insert(_ value: String, forKey key: Key) {
        if values.updateValue(value, forKey: key) == nil {
            insertionOrder.append(key)
        }
        evictIfNeeded()
    }

    private mutating func evictIfNeeded() {
        while values.count > capacity, head < insertionOrder.count {
            let oldest = insertionOrder[head]
            head += 1
            values.removeValue(forKey: oldest)
        }
        // Gebündelt aufräumen statt bei jeder Verdrängung: Erst wenn der abgearbeitete Teil so
        // groß ist wie der Deckel, wird er in einem Rutsch weggeschnitten. Über viele Ablagen
        // gemittelt bleiben damit sowohl Verdrängen als auch Aufräumen billig.
        if head >= capacity {
            insertionOrder.removeFirst(head)
            head = 0
        }
    }
}
