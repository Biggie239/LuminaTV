import Foundation
import os
import IPTVModels

/// Der gerätelokale Schalter „iCloud-Abgleich" und der Modus, mit dem dieser Prozess
/// tatsächlich läuft (B-729).
///
/// **Zwei Werte, und sie dürfen auseinanderlaufen.** Der *gewünschte* Wert steht in den
/// Einstellungen und ändert sich, sobald der Nutzer den Schalter umlegt. Der *aktive* Modus
/// ist der, mit dem der `synced`-Store dieses Prozesses geöffnet wurde; er ändert sich bis
/// zum nächsten Start nicht mehr. Genau aus diesem Unterschied entsteht der ehrliche Hinweis
/// „wirkt beim nächsten Start" — und die Frage, ob ein Reset seine Löschungen noch exportiert.
///
/// **Warum der aktive Modus eingefroren wird, statt bei Bedarf nachgelesen zu werden.**
/// `ModelContainerBootstrap` koalesziert nur *gleichzeitige* Aufrufer; nach Abschluss ist der
/// Slot wieder frei (`ModelContainerBootstrap.clearInFlight`). Ein späterer `load()` baut also
/// einen neuen Container — das passiert real beim Bestätigen der Download-Migrationsmeldung,
/// beim Reset und beim Neuaufbau des Baums danach. Läse jeder Aufbau die Einstellung frisch,
/// gäbe es nach einem Umschalten mitten in der Sitzung zwei Container mit verschiedener
/// `cloudKitDatabase` auf derselben Store-Datei. Der Latch schließt das aus: Der erste Zugriff
/// entscheidet, jeder weitere erbt. Genauer gilt das **je Instanz** — prozessweit nur deshalb,
/// weil es produktiv genau eine gibt; `init` ist dafür intern.
///
/// Der normale Einstellungsschalter ändert den aktiven Modus bewusst nicht zur Laufzeit. Die
/// einzige kontrollierte Ausnahme ist B-803: Der lokale Reset hat vorher alle Container-Besitzer
/// angehalten und gelöscht; sein anschließender Neuaufbau darf den Latch deshalb auf lokal setzen.
/// Außerhalb dieses Reset-Übergangs gilt weiterhin der Nutzerentscheid vom 2026-08-17: Wirkung
/// beim nächsten Start.
public final class CloudKitSyncPreference: @unchecked Sendable {
    /// Die Instanz der App. Tests bauen eigene mit eigenen `UserDefaults`, damit der Latch
    /// nicht zwischen Testfällen hängen bleibt.
    public static let shared = CloudKitSyncPreference(defaults: .standard)

    /// Gespeichert wird die **Abweichung** von der Werkseinstellung, nicht der Zustand selbst:
    /// „Schlüssel fehlt" heißt damit ohne Sonderfall „Abgleich an". Das deckt die
    /// Neuinstallation und die vom Reset gelöschte Domain (Schritt 6) mit derselben Regel ab.
    public static let syncDisabledKey = "icloud.syncDisabled"

    /// `UserDefaults` ist nicht `Sendable`; die Instanz hält genau eine und wird bewusst
    /// übergeben — wie `PersistentDomainReset`.
    public let defaults: UserDefaults

    private let activeMode = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    /// Intern, damit produktiv nur `shared` existiert. Eine zweite Instanz hätte einen eigenen
    /// eingefrorenen Modus und könnte genau die Zwei-Container-Divergenz erzeugen, die der
    /// Entwurf ausschließt — die Sichtbarkeit macht die Invariante durchsetzbar statt behauptet.
    /// Tests bauen eigene Instanzen über `@testable import`.
    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Der gewünschte Zustand — das, was der Schalter zeigt.
    public var isSyncEnabled: Bool {
        !defaults.bool(forKey: Self.syncDisabledKey)
    }

    /// Setzt den gewünschten Zustand. Wirkt erst beim nächsten Prozessstart.
    ///
    /// Geht über `ResetGate`, weil der Schlüssel in der Domain liegt, die der Reset in
    /// Schritt 6 löscht: Ein Schreibvorgang danach wäre genau der Nachzügler, den das
    /// Nachfegen nicht mehr kennt. Bei engagierter Sperre wird still verworfen — der
    /// Einstellungsbaum ist währenddessen ohnehin nicht erreichbar (`AppEntryView`), es gibt
    /// also niemanden, dem eine Ablehnung etwas sagen würde.
    public func setSyncEnabled(_ enabled: Bool) {
        ResetGate.writeUnlessResetting(!enabled, forKey: Self.syncDisabledKey, defaults: defaults)
    }

    /// B-803: Reset-interner Übergang. Anders als der normale Schalter muss er unter der
    /// gehaltenen Reset-Sperre schreiben dürfen und setzt den nächsten Container noch in
    /// derselben Sitzung verbindlich auf den lokalen Modus.
    public func disableForLocalReset() {
        defaults.set(true, forKey: Self.syncDisabledKey)
        activeMode.withLock { $0 = false }
    }

    /// B-886: Nach dem Notlöschen mit Werkszustand-Policy läuft der Rest **dieser** Sitzung lokal,
    /// ohne den gewünschten Zustand zu ändern — der Schlüssel bleibt, wie er ist (nach dem
    /// Notlöschen fehlt er, also „an"), und der nächste Start gleicht wieder ab. Grund: Der
    /// gescheiterte Ladeversuch lief womöglich mit CloudKit-Spiegel; ob ein zweiter Spiegel im
    /// selben Prozess danach sauber startet, ist nicht belegt. Ein lokaler
    /// Container hat keinen Spiegel und damit kein solches Risiko. Zulässig nur unter der
    /// Bootstrap-Belegung, die beweist, dass im Prozess nie ein Container lebte.
    public func useLocalModeForThisSession() {
        activeMode.withLock { $0 = false }
    }

    /// Der Modus dieses Prozesses. Der erste Aufruf friert den gewünschten Wert ein, jeder
    /// weitere gibt denselben zurück — auch dann, wenn der Nutzer inzwischen umgeschaltet hat.
    ///
    /// **Der Lesezugriff hat also einen Seiteneffekt**, und das ist die Absicht: Ohne ihn
    /// gäbe es keinen Zeitpunkt, an dem der Modus feststeht, und jeder Leser hätte seine
    /// eigene Wahrheit. Wer ihn zuerst auslöst, ist gleichgültig — in der App ist es der
    /// Container-Aufbau, weil er vor jeder Oberfläche läuft.
    public func activeSyncEnabled() -> Bool {
        activeMode.withLock { gespeichert in
            if let gespeichert { return gespeichert }
            let modus = !defaults.bool(forKey: Self.syncDisabledKey)
            gespeichert = modus
            return modus
        }
    }
}
