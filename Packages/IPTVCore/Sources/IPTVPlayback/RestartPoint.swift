import Foundation

/// **Die Ansatzstelle eines Neuansatzes — eine reine Funktion** (B-930 D2-3b, Plan Abschnitt 6, G8).
/// Beide Anlässe (Stillstand, Lauf-Ende) rufen sie auf; sie liest ausschließlich aus einem
/// **unveränderlichen Abbild des alten Laufs** (`Snapshot`), das die Engine vor dem Verwerfen von
/// Sprung und Uhr aufnimmt.
///
/// - **MP4/MKV mit eigener Länge:** Sekunden — über `:start-time` und den offenen Sprung.
/// - **TS ohne eigene Länge:** Anteil, als `position` nach dem ersten Roh-`Playing`. Es gibt dort kein
///   Sekundenziel: `Anteil × Anbieter-Laufzeit` erreicht weder `pendingSeekTarget` noch die Ersatzuhr
///   (U4) — `displaySeconds` ist nie gesetzt.
/// - **Sonst:** Start ohne Sprung.
///
/// Eingang ist der bestätigte Stand, oder das Ziel eines **offenen** Sprungs (`pending`). Reihenfolge
/// ohne eigene Länge: offener Sprung → Zeit / Soll-Laufzeit → gelesene Position → kein Sprung. Ein
/// unbestätigter Sprung liefert kein Ziel (G2).
public enum RestartPoint {
    /// Der Sprung, den der alte Lauf offen hatte.
    public struct OpenSeek: Sendable, Equatable {
        public var location: RunLocation
        public init(location: RunLocation) { self.location = location }
    }

    public struct Snapshot: Sendable, Equatable {
        public var confirmedSeconds: TimeInterval?
        public var confirmedFraction: Double?
        public var openSeek: OpenSeek?
        /// Die eigene Länge von VLC in Sekunden, falls > 0 (MP4/MKV).
        public var ownLength: TimeInterval?
        /// Soll-Laufzeit, falls bekannt — dient nur der Umrechnung Sekunden → Anteil bei TS.
        public var expectedDuration: TimeInterval?

        public init(
            confirmedSeconds: TimeInterval? = nil, confirmedFraction: Double? = nil, openSeek: OpenSeek? = nil,
            ownLength: TimeInterval? = nil, expectedDuration: TimeInterval? = nil
        ) {
            self.confirmedSeconds = confirmedSeconds
            self.confirmedFraction = confirmedFraction
            self.openSeek = openSeek
            self.ownLength = ownLength
            self.expectedDuration = expectedDuration
        }
    }

    public enum Jump: Sendable, Equatable {
        /// `:start-time` plus offener Sprung, mit eigener VLC-Länge.
        case seconds(TimeInterval)
        /// `position` nach dem ersten Roh-`Playing`.
        case fraction(Double)
        case none
    }

    public struct Plan: Sendable, Equatable {
        public var jump: Jump
        /// Sekunden für Anzeige, `pendingSeek.target` und Ersatzuhr. **Nur** mit eigener Länge.
        public var displaySeconds: TimeInterval?
    }

    public static func plan(from snapshot: Snapshot) -> Plan {
        let ownLength = valid(snapshot.ownLength)
        if ownLength != nil, let seconds = seconds(from: snapshot) {
            return Plan(jump: .seconds(seconds), displaySeconds: seconds)
        }
        if let fraction = fraction(from: snapshot, ownLength: ownLength) {
            return Plan(jump: .fraction(min(max(fraction, 0), 1)), displaySeconds: nil)
        }
        return Plan(jump: .none, displaySeconds: nil)
    }

    private static func seconds(from snapshot: Snapshot) -> TimeInterval? {
        if let open = snapshot.openSeek, case .seconds(let target) = open.location, target.isFinite, target >= 0 {
            return target
        }
        return snapshot.confirmedSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    private static func fraction(from snapshot: Snapshot, ownLength: TimeInterval?) -> Double? {
        if let open = snapshot.openSeek {
            switch open.location {
            case .fraction(let value) where value.isFinite && value >= 0: return value
            case .seconds(let target) where target.isFinite && target >= 0:
                if let expected = valid(snapshot.expectedDuration) { return target / expected }
            default: break
            }
        }
        // V1.4: bei Soll-Laufzeit zuerst die glaubwürdige Zeit (von `CrediblePlaybackClock` gefiltert),
        // erst dann die rohe `position`, die nach `:start-time` und Nachpuffern springen kann (M3, D0b).
        // Dieselbe Reihenfolge gilt für Ende-Urteil und Stillstand.
        if let seconds = snapshot.confirmedSeconds, seconds.isFinite, seconds >= 0, let expected = valid(snapshot.expectedDuration) {
            return seconds / expected
        }
        if let value = snapshot.confirmedFraction, value.isFinite, value >= 0 { return value }
        return nil
    }

    private static func valid(_ value: TimeInterval?) -> TimeInterval? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }
}
