import Foundation

/// Ein gesichtetes Signal, losgelöst von SwiftData (B-743).
///
/// Die Entscheidung ist eine reine Funktion über Werten. Der Monitor holt die Zeilen, wandelt
/// sie hier hinein und bekommt eine Antwort, die ohne Container, Uhr oder Dateisystem prüfbar ist.
public struct ResetSignalSighting: Sendable, Equatable {
    public let number: Int
    public let wipesDeviceState: Bool
    public let createdAt: Date

    public init(number: Int, wipesDeviceState: Bool, createdAt: Date) {
        self.number = number
        self.wipesDeviceState = wipesDeviceState
        self.createdAt = createdAt
    }
}

/// Was dieses Gerät mit den gesichteten Signalen tun soll.
public enum ResetSignalDecision: Sendable, Equatable {
    /// Nichts zu tun. Entweder gibt es keine neuen Signale, oder der eigene Marker hat Vorrang.
    case nichts
    /// Cursor hochziehen, **ohne** auszuführen.
    ///
    /// Zwei Fälle: Das Gerät ist frisch (kein Cursor), oder alle neuen Signale sind älter als
    /// seine Basislinie. Beide Male ist der Reset an diesem Gerät vorbeigegangen.
    case adoptieren(number: Int)
    /// Genau **ein** Lauf mit der stärksten Wirkung, danach Cursor auf die höchste Nummer.
    case ausfuehren(scope: AppResetScope)
}

public enum ResetSignalDecider: Sendable {
    /// Die Tafel aus §6 des Plans als eine Funktion.
    ///
    /// **Reihenfolge der Regeln ist Absicht:**
    /// 1. Ein eigener Marker hat immer Vorrang. Ein laufender, steckengebliebener oder
    ///    aufgegebener eigener Lauf wird zuerst zu Ende gebracht; erst danach schaut das Gerät
    ///    nach fremden Nachrichten. Sonst überschrieben sich zwei Läufe im selben Marker.
    /// 2. Kein Cursor heißt **frisches Gerät** (Entscheid 9). Es adoptiert und führt nichts aus.
    ///    Das ist zugleich der konstruktive Ausweg aus dem gefährlichsten Fehlermodus des
    ///    Entwurfs: Ein verlorener Cursor führt zu „tut nichts", nicht zu „setzt sich ewig
    ///    zurück".
    /// 3. Signale mit Nummer kleiner-gleich dem Cursor sind erledigt.
    /// 4. Signale, die **älter als die Basislinie** sind, werden adoptiert, nie ausgeführt —
    ///    der Wettlauf, bei dem ein altes Signal erst nach dem Onboarding importiert wird.
    /// 5. Unter mehreren auszuführenden Signalen gilt **„voll gewinnt"**: Die stärkste Wirkung
    ///    ist Obermenge jeder schwächeren, also genügt ein Lauf.
    /// 6. Der Cursor springt auf die **höchste** gesichtete Nummer — auch über adoptierte
    ///    hinweg. Die übersprungenen gelten als mitabgehandelt.
    public static func decide(
        cursor: ResetSignalCursor?,
        signals: [ResetSignalSighting],
        ownMarkerIsBusy: Bool
    ) -> ResetSignalDecision {
        // Regel 1
        if ownMarkerIsBusy { return .nichts }

        // Regel 2
        guard let cursor else {
            guard let hoechste = signals.map(\.number).max() else { return .nichts }
            return .adoptieren(number: hoechste)
        }

        // Regel 3
        let neue = signals.filter { $0.number > cursor.executedNumber }
        guard let hoechste = neue.map(\.number).max() else { return .nichts }

        // Regel 4
        let auszufuehren = neue.filter { $0.createdAt >= cursor.baselineDate }
        guard !auszufuehren.isEmpty else { return .adoptieren(number: hoechste) }

        // Regeln 5 und 6
        let voll = auszufuehren.contains { $0.wipesDeviceState }
        return .ausfuehren(scope: voll ? .remoteFull(number: hoechste) : .remoteCleanup(number: hoechste))
    }

    /// Die Nummer, die ein auslösendes Gerät für seine Nachricht vergibt.
    ///
    /// `max(sichtbare Signale, eigener Cursor) + 1`. Kein zentraler Zähler und keine
    /// Eindeutigkeit (Architekturregel 5 verbietet `@Attribute(.unique)` auf synchronisierten
    /// Typen). **Kollisionen sind zulässig und analysiert:** Setzen zwei Geräte gleichzeitig
    /// zurück, vergeben beide dieselbe Nummer. Jedes hat danach diesen Cursor und ignoriert das
    /// fremde Signal — korrekt, denn beide sind ohnehin frisch. Ein Drittgerät sieht zwei Zeilen
    /// derselben Nummer und führt nach „voll gewinnt" genau einen Lauf aus.
    public static func nextNumber(cursor: ResetSignalCursor?, signals: [ResetSignalSighting]) -> Int {
        let hoechsteSichtbar = signals.map(\.number).max() ?? 0
        let cursorStand = cursor?.executedNumber ?? 0
        return max(hoechsteSichtbar, cursorStand) + 1
    }
}
