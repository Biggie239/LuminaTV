import Foundation

/// **Zahl pro Quelle, für die ganze App** (B-709).
///
/// Der Katalog-Zeitstempel wird bewusst erst nach dem Import und ohne Garantie geschrieben.
/// Ob ein gehaltener Detail-Stand noch gilt, darf deshalb nicht an ihm hängen. Diese Zahl
/// steigt, sobald ein Import den Katalog verändert haben kann — fertig, abgebrochen oder
/// fehlgeschlagen. Alle Fenster lesen dieselbe Instanz.
@MainActor
public final class DetailCatalogGeneration {
    public static let shared = DetailCatalogGeneration()

    private var values: [UUID: Int] = [:]

    public init() {}

    public func current(for sourceID: UUID) -> Int {
        values[sourceID, default: 0]
    }

    public func bump(sourceID: UUID) {
        values[sourceID, default: 0] += 1
    }
}
