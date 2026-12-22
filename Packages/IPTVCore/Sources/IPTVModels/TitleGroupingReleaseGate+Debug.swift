#if DEBUG
import Foundation
import Observation

/// **Der Debug-Schreib-Öffner** (B-908 P5c, Plan §29.2, §29.15 A1): Ein Entwickler-Build öffnet das Schreiben der
/// fünf Titel-Felder, damit das CloudKit-Schema in der Umgebung **Development** entsteht. Die ganze Datei gibt es nur in
/// Debug-Builds.
///
/// - Schlüssel `debugTitleGroupingWriteGate` in den `UserDefaults`, auch als Startargument
///   (`-debugTitleGroupingWriteGate YES`). **Der Wert wird einmal je Prozess beim ersten Zugriff festgehalten**; danach ändert
///   ihn nur `setDebugWriteOverride` (der eine Laufzeit-Schreibweg, er zählt die Generation). Defaults-Änderungen im
///   laufenden Prozess wirken nicht.
/// - Ein **Ja** wirkt nur mit Umgebungsnachweis (`CloudKitSigningEvidence`): ohne Nachweis `nil`, das Build-Gate gilt.
/// - Ein **Nein** gilt immer (schließen ist sicher).
/// - Der Öffner öffnet **nur das Schreiben** (Nutzerentscheid E2): Das Lese-Tor (`TitleGroupingReadGate`) liest diesen
///   Schlüssel nicht; wer beides will, setzt beide Startargumente.
extension TitleGroupingReleaseGate {
    static let debugWriteKey = "debugTitleGroupingWriteGate"

    /// Prüfnaht des Umgebungsnachweises (nur Tests, `@testable`): `internal`, Produktionscode erreicht sie nicht.
    @TaskLocal static var evidenceOverride: Bool?

    /// Der festgehaltene Wert (`nil` = nicht gesetzt), ohne Nachweis. Nur für Tests und den Schreibweg.
    static var debugWriteRawValue: Bool? { debugWriteState.read().value }

    static var debugWriteGeneration: Int { debugWriteState.read().generation }

    /// Wert, Nachweis und Generation, **eine** Lesung: `nil` bei nicht gesetztem Wert oder fehlendem Nachweis (Ja).
    static var debugWriteSnapshot: (value: Bool?, generation: Int) {
        let state = debugWriteState.read()
        guard state.value == true else { return state }
        return ((evidenceOverride ?? CloudKitSigningEvidence.currentIsDevelopment) ? true : nil, state.generation)
    }

    /// **Der eine Schreibweg** (`nil` = nicht gesetzt); zählt die Generation bei jedem Aufruf und weckt `debugWriteWake`.
    static func setDebugWriteOverride(_ value: Bool?) {
        debugWriteState.write(value)
        debugWriteWake.bump()
    }

    /// **Der Wecker des Schreib-Tors** (B-908 G1b, Plan §30.r.2.2 Regel 12): eine beobachtbare Generation, die `setDebugWriteOverride` erhöht.
    /// Eine SwiftUI-Fläche, die sie im Ladeschlüssel liest, lädt bei einem Wechsel des Öffners **ohne fremden Auslöser** neu. Im
    /// Release-Build gibt es sie nicht: Das Tor ist dort konstant (gleich `buildIsOpen`, Generation 0), es gibt nichts zu wecken.
    public static let debugWriteWake = DebugWriteWake()

    private static let debugWriteState = DebugWriteState()

    private final class DebugWriteState: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool? = {
            guard UserDefaults.standard.object(forKey: TitleGroupingReleaseGate.debugWriteKey) != nil else { return nil }
            return UserDefaults.standard.bool(forKey: TitleGroupingReleaseGate.debugWriteKey)
        }()
        private var generation = 0

        func read() -> (value: Bool?, generation: Int) { lock.withLock { (value, generation) } }

        func write(_ new: Bool?) { lock.withLock { value = new; generation += 1 } }
    }
}

/// Die beobachtbare Generation des Debug-Schreib-Öffners. Von Hand beobachtbar gebaut (`ObservationRegistrar`), damit der Zähler unter einer
/// Sperre liegt: `setDebugWriteOverride` darf von jedem Thread kommen, gelesen wird auf dem Main Actor.
public final class DebugWriteWake: Observable, @unchecked Sendable {
    private let registrar = ObservationRegistrar()
    private let lock = NSLock()
    private var count = 0

    /// Zählt jede Änderung des Öffners; beobachtbar.
    public var generation: Int {
        registrar.access(self, keyPath: \.generation)
        return lock.withLock { count }
    }

    fileprivate func bump() {
        registrar.withMutation(of: self, keyPath: \.generation) { lock.withLock { count += 1 } }
    }
}
#endif
