import Foundation
import Synchronization

/// **Der Nutzerschalter der Titel-Gruppierung** (B-908 P4a, Plan §22.2 L2): gerätelokal in den
/// `UserDefaults`, **ab Werk an**. Leser: `titleVersionDeck`, die Listen und Detailflächen; **geschrieben wird er nur über
/// `setEnabled` und `reset`** (P7-4), denn dort zählt auch die Wechsel-Epoche.
///
/// Er ist der zweite Schalter neben dem Build-Gate (`TitleGroupingReleaseGate`): Gruppiert wird nur,
/// wenn beide offen sind. Wer nichts eingestellt hat, bekommt „an"; das Build-Gate ist seit der Freischaltung
/// (P7-5b) offen, der Nutzerschalter („Einstellungen › Mediathek“) entscheidet damit allein über die Darstellung.
public enum TitleGroupingUserSetting {
    public static let key = "titleGroupingEnabled"
    public static let defaultValue = true

    /// Ein unbelegter oder fremd typisierter Wert heißt „an" (Vorgabe).
    public static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? defaultValue
    }

    // MARK: - Wechsel-Epoche (B-908 P7-4)

    /// Die Wechsel-Epoche der Standard-Defaults: zählt monoton bei jedem **geschriebenen** Wechsel des Wertes, nur im Speicher
    /// (keine Persistenz, kein Schlüssel). Sie zählt an genau einer Stelle, in `write`, unter demselben Mutex wie der Schreibvorgang;
    /// **Lesen hat keine Nebenwirkung**. Wer eine Aktion aufbaut, merkt sich den Wert; wer sie annimmt, vergleicht ihn mit dem von jetzt.
    private static let epoch = Mutex<UInt64>(0)

    public static var generation: UInt64 { epoch.withLock { $0 } }

    /// **Der einzige Schreiber des Schlüssels.** Gleicher Wert zählt nicht. Eigene `UserDefaults` (Tests) haben keine Epoche.
    public static func setEnabled(_ value: Bool, in defaults: UserDefaults = .standard) { write(value, in: defaults) }

    /// Löscht den gespeicherten Wert (zurück zur Vorgabe „an“); zählt, wenn sich der wirksame Wert dadurch ändert.
    public static func reset(in defaults: UserDefaults = .standard) { write(nil, in: defaults) }

    private static func write(_ value: Bool?, in defaults: UserDefaults) {
        guard defaults === UserDefaults.standard else {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            return
        }
        epoch.withLock { generation in
            let before = isEnabled(in: defaults)
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            if isEnabled(in: defaults) != before { generation &+= 1 }
        }
    }
}
