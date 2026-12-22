import Foundation
import IPTVEPG

/// Wie weit der Import bereits beendete Sendungen aufhebt (B-878 Schritt B1, Nutzerentscheid
/// 2026-11-14).
///
/// Bis B-788 wurden alle Sendungen gespeichert, seit B-788 nur noch laufende und kommende — der
/// Produktpfad las ausschließlich Now/Next. Das EPG-Raster (B-878) zeigt 12 Stunden zurück; ohne
/// diese Grenze wäre sein Vergangenheitsteil direkt nach jedem Import leer. Der Nutzer hat die
/// Mehrkosten (grob ein Drittel mehr Zeilen je Import, für alle Quellen) bewusst in Kauf genommen.
public enum EPGRetention {
    /// So weit reicht die Vergangenheit, die der Import behält.
    /// Dieselbe Zahl wie die Rückschau des Rasterfensters — **eine Quelle** (`IPTVEPG` darf
    /// `IPTVSync` nicht importieren, also trägt das EPG-Modul den Wert).
    public static let pastWindow: TimeInterval = EPGGridLayout.pastSpan

    /// Die Grenze für einen Import, der zum Zeitpunkt `now` beginnt: Sendungen, die davor
    /// geendet haben, entfallen vor dem Schreiben.
    public static func cutoff(now: Date) -> Date {
        now.addingTimeInterval(-pastWindow)
    }
}
