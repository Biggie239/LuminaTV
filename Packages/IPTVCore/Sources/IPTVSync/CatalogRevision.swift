import Foundation
import Synchronization

/// **Die Katalog-Revision je Quelle** (B-908 P7-3a-2): ein monoton steigender Zähler, nur im Speicher
/// (wie `ImportActivityRegistry`), den **jeder** Schreiber des Quell-Cache beim Beginn und beim Ende seines Laufs erhöht,
/// also auch bei Abbruch und Fehler. Er hängt am Katalog-Tor (`SourceWriteGate.shared`) und gilt damit **für jeden Schreiber
/// dieses Tors**: Import-Umschwenk (`replaceChannels`), Serien- und Titelkennungs-Heilung, Kanalgruppen-Heilung und alle
/// weiteren, auch künftige, ohne dass jeder einzeln daran denken muss.
///
/// **Wofür:** Ein Beleg aus dem Katalog (Verzeichnisindex, Katalogzeilen, Anker) gilt nur, solange sich der Katalog nicht
/// geändert hat. Die Generation und der Titelstempel erfassen Änderungen unter **derselben** Generation nicht (die
/// Serien-Heilung schreibt Folgenfelder und Verzeichniszeilen um und setzt nur ihren eigenen Ableitungsstempel). Die
/// Revision schon: Ein Beleg trägt den Wert, unter dem er gelesen wurde, und die Schreibstelle vergleicht ihn frisch.
///
/// **Gerade heißt ruhig, ungerade heißt: Ein Schreiber ist gerade im Tor** (Begin und Ende sind je ein Schritt, das Tor
/// ist je Quelle exklusiv). Ein ungerader Wert liefert nie einen verwendbaren Stand: eine laufende oder halb fertige
/// Heilung darf keinen Beleg ergeben. Die Stempel-Schreiber (Nachstempeln, Abspiel-Stempel) nehmen das Tor nur per
/// Sofortversuch (`SourceWriteGate.withCatalogBracketIfFree`) und zählen **nicht** (sie schreiben Nutzerzeilen, keinen
/// Katalog): Ein Beleg vor der Klammer gilt nur, wenn die Revision vorher gerade war und in der Klammer noch denselben Wert
/// hat; in der Klammer selbst kann niemand zählen, der Vergleich ist dort atomar mit dem Speichern.
final class CatalogRevision: Sendable {
    static let shared = CatalogRevision()

    private let values = Mutex<[UUID: UInt64]>([:])

    func value(sourceID: UUID) -> UInt64 { values.withLock { $0[sourceID] ?? 0 } }

    func bump(sourceID: UUID) { values.withLock { $0[sourceID, default: 0] &+= 1 } }

    /// Ein ruhiger Stand (kein Schreiber im Tor).
    /// Fremde Verdrängung unter dem exklusiven Tabellen-Tor. Die Parität bleibt erhalten.
    func touch(sourceID: UUID) { values.withLock { $0[sourceID, default: 0] &+= 2 } }

    static func isQuiet(_ value: UInt64) -> Bool { value % 2 == 0 }
}
